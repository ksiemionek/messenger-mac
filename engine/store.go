package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"time"

	"go.mau.fi/util/dbutil"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"
)

// Store is our own local "homeserver": rooms, members, events and media metadata.
type Store struct {
	db *dbutil.Database
}

const schema = `
CREATE TABLE IF NOT EXISTS lm_room (
	room_id       TEXT PRIMARY KEY,
	name          TEXT NOT NULL DEFAULT '',
	avatar        TEXT NOT NULL DEFAULT '',
	topic         TEXT NOT NULL DEFAULT '',
	is_dm         INTEGER NOT NULL DEFAULT 0,
	created_ts    INTEGER NOT NULL DEFAULT 0,
	my_read_ts    INTEGER NOT NULL DEFAULT 0,
	marked_unread INTEGER NOT NULL DEFAULT 0,
	muted_until   INTEGER NOT NULL DEFAULT 0,
	tags          TEXT NOT NULL DEFAULT '[]',
	archived      INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS lm_member (
	room_id     TEXT NOT NULL,
	user_id     TEXT NOT NULL,
	membership  TEXT NOT NULL DEFAULT 'join',
	displayname TEXT NOT NULL DEFAULT '',
	avatar      TEXT NOT NULL DEFAULT '',
	PRIMARY KEY (room_id, user_id)
);
CREATE TABLE IF NOT EXISTS lm_profile (
	user_id     TEXT PRIMARY KEY,
	displayname TEXT NOT NULL DEFAULT '',
	avatar      TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS lm_event (
	seq        INTEGER PRIMARY KEY AUTOINCREMENT,
	event_id   TEXT NOT NULL UNIQUE,
	room_id    TEXT NOT NULL,
	sender     TEXT NOT NULL,
	type       TEXT NOT NULL,
	state_key  TEXT,
	content    TEXT NOT NULL,
	ts         INTEGER NOT NULL,
	rel_type   TEXT NOT NULL DEFAULT '',
	rel_target TEXT NOT NULL DEFAULT '',
	redacted   INTEGER NOT NULL DEFAULT 0,
	status     TEXT NOT NULL DEFAULT 'sent',
	status_msg TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS lm_event_room_ts ON lm_event(room_id, ts);
CREATE INDEX IF NOT EXISTS lm_event_rel ON lm_event(rel_target);
CREATE TABLE IF NOT EXISTS lm_receipt (
	room_id  TEXT NOT NULL,
	user_id  TEXT NOT NULL,
	event_id TEXT NOT NULL,
	ts       INTEGER NOT NULL,
	PRIMARY KEY (room_id, user_id)
);
CREATE TABLE IF NOT EXISTS lm_media (
	media_id TEXT PRIMARY KEY,
	path     TEXT NOT NULL,
	mime     TEXT NOT NULL DEFAULT '',
	name     TEXT NOT NULL DEFAULT '',
	size     INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS lm_kv (
	key   TEXT PRIMARY KEY,
	value TEXT NOT NULL
);
`

func (s *Store) Init(ctx context.Context) error {
	_, err := s.db.Exec(ctx, schema)
	return err
}

func (s *Store) KVGet(ctx context.Context, key string) string {
	var v string
	_ = s.db.QueryRow(ctx, "SELECT value FROM lm_kv WHERE key=$1", key).Scan(&v)
	return v
}

func (s *Store) KVSet(ctx context.Context, key, value string) {
	_, _ = s.db.Exec(ctx, "INSERT INTO lm_kv (key, value) VALUES ($1, $2) ON CONFLICT (key) DO UPDATE SET value=excluded.value", key, value)
}

// ---------- rooms ----------

func (s *Store) CreateRoom(ctx context.Context, roomID id.RoomID, name, topic string, isDM bool, ts int64) error {
	_, err := s.db.Exec(ctx, `
		INSERT INTO lm_room (room_id, name, topic, is_dm, created_ts) VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT (room_id) DO UPDATE SET name=CASE WHEN excluded.name<>'' THEN excluded.name ELSE lm_room.name END,
			archived=0`,
		roomID, name, topic, isDM, ts)
	return err
}

func (s *Store) DeleteRoom(ctx context.Context, roomID id.RoomID) error {
	return s.db.DoTxn(ctx, nil, func(ctx context.Context) error {
		for _, q := range []string{
			"DELETE FROM lm_room WHERE room_id=$1",
			"DELETE FROM lm_member WHERE room_id=$1",
			"DELETE FROM lm_event WHERE room_id=$1",
			"DELETE FROM lm_receipt WHERE room_id=$1",
		} {
			if _, err := s.db.Exec(ctx, q, roomID); err != nil {
				return err
			}
		}
		return nil
	})
}

func (s *Store) RoomExists(ctx context.Context, roomID id.RoomID) bool {
	var x int
	err := s.db.QueryRow(ctx, "SELECT 1 FROM lm_room WHERE room_id=$1", roomID).Scan(&x)
	return err == nil
}

func (s *Store) SetRoomField(ctx context.Context, roomID id.RoomID, field string, value any) error {
	// field is always a compile-time constant from our own code
	_, err := s.db.Exec(ctx, "UPDATE lm_room SET "+field+"=$2 WHERE room_id=$1", roomID, value)
	return err
}

func (s *Store) SetMyRead(ctx context.Context, roomID id.RoomID, ts int64) error {
	_, err := s.db.Exec(ctx, "UPDATE lm_room SET my_read_ts=MAX(my_read_ts, $2), marked_unread=0 WHERE room_id=$1", roomID, ts)
	return err
}

// ---------- members & profiles ----------

func (s *Store) SetMember(ctx context.Context, roomID id.RoomID, userID id.UserID, m *event.MemberEventContent) error {
	membership := string(m.Membership)
	if membership == "" {
		membership = "join"
	}
	name, avatar := m.Displayname, string(m.AvatarURL)
	if name == "" || avatar == "" {
		pn, pa := s.GetProfile(ctx, userID)
		if name == "" {
			name = pn
		}
		if avatar == "" {
			avatar = pa
		}
	}
	_, err := s.db.Exec(ctx, `
		INSERT INTO lm_member (room_id, user_id, membership, displayname, avatar) VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT (room_id, user_id) DO UPDATE SET membership=excluded.membership,
			displayname=excluded.displayname, avatar=excluded.avatar`,
		roomID, userID, membership, name, avatar)
	return err
}

func (s *Store) EnsureMember(ctx context.Context, roomID id.RoomID, userID id.UserID, membership string) error {
	name, avatar := s.GetProfile(ctx, userID)
	_, err := s.db.Exec(ctx, `
		INSERT INTO lm_member (room_id, user_id, membership, displayname, avatar) VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT (room_id, user_id) DO UPDATE SET membership=excluded.membership`,
		roomID, userID, membership, name, avatar)
	return err
}

func (s *Store) GetMembers(ctx context.Context, roomID id.RoomID) (map[id.UserID]*event.MemberEventContent, error) {
	rows, err := s.db.Query(ctx, "SELECT user_id, membership, displayname, avatar FROM lm_member WHERE room_id=$1", roomID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make(map[id.UserID]*event.MemberEventContent)
	for rows.Next() {
		var uid, membership, name, avatar string
		if err = rows.Scan(&uid, &membership, &name, &avatar); err != nil {
			return nil, err
		}
		out[id.UserID(uid)] = &event.MemberEventContent{
			Membership:  event.Membership(membership),
			Displayname: name,
			AvatarURL:   id.ContentURIString(avatar),
		}
	}
	return out, rows.Err()
}

func (s *Store) SetProfile(ctx context.Context, userID id.UserID, name *string, avatar *string) error {
	_, err := s.db.Exec(ctx, "INSERT INTO lm_profile (user_id) VALUES ($1) ON CONFLICT DO NOTHING", userID)
	if err != nil {
		return err
	}
	if name != nil {
		_, err = s.db.Exec(ctx, "UPDATE lm_profile SET displayname=$2 WHERE user_id=$1", userID, *name)
		if err == nil {
			_, err = s.db.Exec(ctx, "UPDATE lm_member SET displayname=$2 WHERE user_id=$1", userID, *name)
		}
	}
	if avatar != nil && err == nil {
		_, err = s.db.Exec(ctx, "UPDATE lm_profile SET avatar=$2 WHERE user_id=$1", userID, *avatar)
		if err == nil {
			_, err = s.db.Exec(ctx, "UPDATE lm_member SET avatar=$2 WHERE user_id=$1", userID, *avatar)
		}
	}
	return err
}

func (s *Store) GetProfile(ctx context.Context, userID id.UserID) (name, avatar string) {
	_ = s.db.QueryRow(ctx, "SELECT displayname, avatar FROM lm_profile WHERE user_id=$1", userID).Scan(&name, &avatar)
	return
}

// ---------- events ----------
