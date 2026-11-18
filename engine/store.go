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
