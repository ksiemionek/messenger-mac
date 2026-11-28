package main

import (
	"context"

	"maunium.net/go/mautrix/id"
)

// RoomNicknames returns the Messenger nicknames set in a chat, keyed by our user IDs.
func (s *Store) RoomNicknames(ctx context.Context, roomID id.RoomID) map[id.UserID]string {
	out := map[id.UserID]string{}
	var myID string
	_ = s.db.QueryRow(ctx, "SELECT id FROM user_login LIMIT 1").Scan(&myID)
	rows, err := s.db.Query(ctx, `SELECT n.contact_id, n.nickname FROM lm_nickname n
		JOIN portal p ON (n.thread_key = p.id OR n.thread_key = CAST(json_extract(p.metadata, '$.fb_thread_key') AS TEXT))
		WHERE p.mxid=$1`, roomID)
	if err != nil {
		return out
	}
	defer rows.Close()
	for rows.Next() {
		var c, n string
		if rows.Scan(&c, &n) != nil || n == "" {
			continue
		}
		if c == myID {
			out[meMXID] = n
		} else {
			out[id.UserID(ghostMXIDString(c))] = n
		}
	}
	return out
}
