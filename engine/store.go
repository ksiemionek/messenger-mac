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
-- how many times view-once photos were opened
CREATE TABLE IF NOT EXISTS lm_viewed (
	message_id TEXT PRIMARY KEY,
	views      INTEGER NOT NULL DEFAULT 0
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
-- the chat list looks up the newest reaction in each room
CREATE INDEX IF NOT EXISTS lm_event_reaction ON lm_event(room_id, ts) WHERE type='m.reaction';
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
CREATE TABLE IF NOT EXISTS lm_power (
	room_id TEXT PRIMARY KEY,
	content TEXT NOT NULL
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
			"DELETE FROM lm_power WHERE room_id=$1",
		} {
			if _, err := s.db.Exec(ctx, q, roomID); err != nil {
				return err
			}
		}
		return nil
	})
}

// MessageCount counts the messages and stickers kept for a room.
func (s *Store) MessageCount(ctx context.Context, roomID id.RoomID) int {
	var n int
	_ = s.db.QueryRow(ctx, "SELECT COUNT(*) FROM lm_event WHERE room_id=$1 AND type IN ('m.room.message','m.sticker')", roomID).Scan(&n)
	return n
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

type StoredEvent struct {
	Seq       int64
	EventID   id.EventID
	RoomID    id.RoomID
	Sender    id.UserID
	Type      string
	StateKey  *string
	Content   json.RawMessage
	TS        int64
	RelType   string
	RelTarget id.EventID
	Redacted  bool
	Status    string
	StatusMsg string
}

func relationOf(evtType event.Type, raw json.RawMessage) (relType string, target id.EventID) {
	var c struct {
		RelatesTo *struct {
			RelType   string     `json:"rel_type"`
			EventID   id.EventID `json:"event_id"`
			InReplyTo *struct {
				EventID id.EventID `json:"event_id"`
			} `json:"m.in_reply_to"`
		} `json:"m.relates_to"`
		Redacts id.EventID `json:"redacts"`
	}
	_ = json.Unmarshal(raw, &c)
	if evtType == event.EventRedaction {
		return "m.redaction", c.Redacts
	}
	if c.RelatesTo != nil && (c.RelatesTo.RelType == "m.replace" || c.RelatesTo.RelType == "m.annotation") {
		return c.RelatesTo.RelType, c.RelatesTo.EventID
	}
	return "", ""
}

func (s *Store) InsertEvent(ctx context.Context, evt *StoredEvent) (bool, error) {
	if evt.Status == "" {
		evt.Status = "sent"
	}
	res, err := s.db.Exec(ctx, `
		INSERT INTO lm_event (event_id, room_id, sender, type, state_key, content, ts, rel_type, rel_target, status)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
		ON CONFLICT (event_id) DO NOTHING`,
		evt.EventID, evt.RoomID, evt.Sender, evt.Type, evt.StateKey, string(evt.Content), evt.TS,
		evt.RelType, evt.RelTarget, evt.Status)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return false, nil
	}
	if evt.RelType == "m.redaction" && evt.RelTarget != "" {
		_, err = s.db.Exec(ctx, "UPDATE lm_event SET redacted=1 WHERE event_id=$1", evt.RelTarget)
	}
	return true, err
}

func (s *Store) SetEventStatus(ctx context.Context, eventID id.EventID, status, msg string) (id.RoomID, error) {
	var roomID id.RoomID
	err := s.db.QueryRow(ctx, "UPDATE lm_event SET status=$2, status_msg=$3 WHERE event_id=$1 RETURNING room_id", eventID, status, msg).Scan(&roomID)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return roomID, err
}

const eventCols = "seq, event_id, room_id, sender, type, state_key, content, ts, rel_type, rel_target, redacted, status, status_msg"

func scanEvent(row dbutil.Scannable) (*StoredEvent, error) {
	var e StoredEvent
	var content string
	var stateKey sql.NullString
	err := row.Scan(&e.Seq, &e.EventID, &e.RoomID, &e.Sender, &e.Type, &stateKey, &content, &e.TS, &e.RelType, &e.RelTarget, &e.Redacted, &e.Status, &e.StatusMsg)
	if err != nil {
		return nil, err
	}
	if stateKey.Valid {
		e.StateKey = &stateKey.String
	}
	e.Content = json.RawMessage(content)
	return &e, nil
}

func (s *Store) GetEvent(ctx context.Context, eventID id.EventID) (*StoredEvent, error) {
	e, err := scanEvent(s.db.QueryRow(ctx, "SELECT "+eventCols+" FROM lm_event WHERE event_id=$1", eventID))
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	return e, err
}

// TimelineEvents returns "primary" timeline events (messages/stickers, not relations), newest first.
func (s *Store) TimelineEvents(ctx context.Context, roomID id.RoomID, beforeTS int64, beforeSeq int64, limit int) ([]*StoredEvent, error) {
	q := "SELECT " + eventCols + ` FROM lm_event
		WHERE room_id=$1 AND rel_type='' AND type IN ('m.room.message', 'm.sticker', 'local.pin')
		  AND (ts < $2 OR (ts = $2 AND seq < $3))
		ORDER BY ts DESC, seq DESC LIMIT $4`
	return s.queryEvents(ctx, q, roomID, beforeTS, beforeSeq, limit)
}

// TimelineEventsAfter is TimelineEvents the other way: the messages after a point, oldest first.
func (s *Store) TimelineEventsAfter(ctx context.Context, roomID id.RoomID, afterTS int64, afterSeq int64, limit int) ([]*StoredEvent, error) {
	q := "SELECT " + eventCols + ` FROM lm_event
		WHERE room_id=$1 AND rel_type='' AND type IN ('m.room.message', 'm.sticker', 'local.pin')
		  AND (ts > $2 OR (ts = $2 AND seq > $3))
		ORDER BY ts ASC, seq ASC LIMIT $4`
	return s.queryEvents(ctx, q, roomID, afterTS, afterSeq, limit)
}

func (s *Store) RelatedEvents(ctx context.Context, targets []id.EventID) ([]*StoredEvent, error) {
	if len(targets) == 0 {
		return nil, nil
	}
	args := make([]any, len(targets))
	ph := ""
	for i, t := range targets {
		args[i] = t
		if i > 0 {
			ph += ","
		}
		ph += "$" + itoa(i+1)
	}
	q := "SELECT " + eventCols + " FROM lm_event WHERE rel_target IN (" + ph + ") AND redacted=0 ORDER BY ts ASC, seq ASC"
	return s.queryEvents(ctx, q, args...)
}

func (s *Store) queryEvents(ctx context.Context, q string, args ...any) ([]*StoredEvent, error) {
	rows, err := s.db.Query(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []*StoredEvent
	for rows.Next() {
		e, err := scanEvent(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// ---------- receipts ----------

func (s *Store) SetReceipt(ctx context.Context, roomID id.RoomID, userID id.UserID, eventID id.EventID, ts int64) error {
	_, err := s.db.Exec(ctx, `
		INSERT INTO lm_receipt (room_id, user_id, event_id, ts) VALUES ($1, $2, $3, $4)
		ON CONFLICT (room_id, user_id) DO UPDATE SET event_id=excluded.event_id, ts=MAX(lm_receipt.ts, excluded.ts)`,
		roomID, userID, eventID, ts)
	return err
}

type Receipt struct {
	UserID id.UserID `json:"user_id"`
	TS     int64     `json:"ts"`
}

func (s *Store) GetReceipts(ctx context.Context, roomID id.RoomID) ([]Receipt, error) {
	rows, err := s.db.Query(ctx, "SELECT user_id, ts FROM lm_receipt WHERE room_id=$1", roomID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Receipt
	for rows.Next() {
		var r Receipt
		if err = rows.Scan(&r.UserID, &r.TS); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// ---------- media ----------

func (s *Store) PutMedia(ctx context.Context, mediaID, path, mime, name string, size int64) error {
	_, err := s.db.Exec(ctx, "INSERT INTO lm_media (media_id, path, mime, name, size) VALUES ($1, $2, $3, $4, $5) ON CONFLICT DO NOTHING",
		mediaID, path, mime, name, size)
	return err
}

func (s *Store) GetMedia(ctx context.Context, mediaID string) (path, mime, name string, err error) {
	err = s.db.QueryRow(ctx, "SELECT path, mime, name FROM lm_media WHERE media_id=$1", mediaID).Scan(&path, &mime, &name)
	return
}

func nowMS() int64 { return time.Now().UnixMilli() }

func itoa(i int) string {
	return fmtInt(int64(i))
}

func fmtInt(i int64) string {
	if i == 0 {
		return "0"
	}
	neg := i < 0
	if neg {
		i = -i
	}
	var b [20]byte
	p := len(b)
	for i > 0 {
		p--
		b[p] = byte('0' + i%10)
		i /= 10
	}
	if neg {
		p--
		b[p] = '-'
	}
	return string(b[p:])
}
