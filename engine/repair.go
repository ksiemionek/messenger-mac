package main

import (
	"context"
	"fmt"
	"strings"
	"time"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"

	"go.mau.fi/mautrix-meta/pkg/connector"
	"go.mau.fi/mautrix-meta/pkg/metaid"
)

// restoreProfiles fills in names and avatars missing here from the bridge's own records. The bridge sends
// each only once, so after they were lost (logging out used to delete them) they never came back.
func (e *Engine) restoreProfiles(ctx context.Context) (int, error) {
	rows, err := e.br.DB.Database.Query(ctx, "SELECT id, name, avatar_mxc FROM ghost WHERE name<>'' OR avatar_mxc<>''")
	if err != nil {
		return 0, err
	}
	type profile struct{ id, name, avatar string }
	var known []profile
	for rows.Next() {
		var p profile
		if err = rows.Scan(&p.id, &p.name, &p.avatar); err != nil {
			rows.Close()
			return 0, err
		}
		known = append(known, p)
	}
	rows.Close()
	n := 0
	for _, p := range known {
		uid := e.lm.FormatGhostMXID(networkid.UserID(p.id))
		haveName, haveAvatar := e.store.GetProfile(ctx, uid)
		var name, avatar *string
		if haveName == "" && p.name != "" {
			name = &p.name
		}
		if haveAvatar == "" && p.avatar != "" {
			avatar = &p.avatar
		}
		if name == nil && avatar == nil {
			continue
		}
		if err = e.store.SetProfile(ctx, uid, name, avatar); err != nil {
			return n, err
		}
		n++
	}
	return n, rows.Err()
}

const placeholdersRepaired = "placeholders_repaired"

// repairPlaceholders replaces, once, messages stored as "unsupported" or without their attachment by older
// versions with what can be shown now.
func (e *Engine) repairPlaceholders(ctx context.Context) {
	if e.store.KVGet(ctx, placeholdersRepaired) != "" {
		return
	}
	// a line saying that someone opened a view-once photo; nothing to show for it
	evts, err := e.store.queryEvents(ctx, "SELECT "+eventCols+` FROM lm_event WHERE type='m.room.message'
		AND json_extract(content, '$.msgtype')='m.notice' AND (json_extract(content, '$.body') LIKE '%RavenActionNotifMessage%'
		OR json_extract(content, '$.body') LIKE '%NoteReplyMessage%'
		OR json_extract(content, '$.body') IN ('Unsupported message content type', 'Failed to transfer media'))
		ORDER BY ts DESC`)
	if err != nil {
		e.log.Err(err).Msg("Failed to look for messages to repair")
		return
	}
	rooms := map[id.RoomID][]*StoredEvent{}
	for _, ev := range evts {
		if strings.Contains(ev.noticeBody(), "RavenActionNotifMessage") {
			_, _ = e.store.db.Exec(ctx, "DELETE FROM lm_event WHERE event_id=$1", ev.EventID)
			e.roomRepaired(ev.RoomID)
			continue
		}
		rooms[ev.RoomID] = append(rooms[ev.RoomID], ev)
	}
	if len(rooms) > 0 && !e.waitForEncrypted(ctx, 5*time.Minute) {
		return
	}
	complete, fixed := true, 0
	for room, list := range rooms {
		n, err := e.repairRoom(ctx, list)
		fixed += n
		if err != nil {
			e.log.Err(err).Stringer("room", room).Msg("Failed to repair messages")
			complete = false
		}
		if n > 0 {
			e.roomRepaired(room)
		}
	}
	e.log.Info().Int("found", len(evts)).Int("fetched_again", fixed).Bool("complete", complete).Msg("Repaired messages")
	if complete && ctx.Err() == nil {
		e.store.KVSet(ctx, placeholdersRepaired, "1")
	}
}

func (e *Engine) roomRepaired(room id.RoomID) {
	e.lm.hub.Emit("room_changed", map[string]any{"room_id": room, "backfill": true})
}

func (e *Engine) waitForEncrypted(ctx context.Context, limit time.Duration) bool {
	for deadline := time.Now().Add(limit); time.Now().Before(deadline); {
		if ul := e.login(ctx); ul != nil {
			if c, ok := ul.Client.(*connector.MetaClient); ok && c.E2EEClient != nil && c.E2EEClient.IsLoggedIn() {
				return true
			}
		}
		select {
		case <-ctx.Done():
			return false
		case <-time.After(2 * time.Second):
		}
	}
	return false
}

// repairRoom fetches the given messages of one chat (newest first) again.
func (e *Engine) repairRoom(ctx context.Context, evts []*StoredEvent) (int, error) {
	byID := map[networkid.MessageID]*StoredEvent{}
	parts := map[networkid.MessageID]*database.Message{}
	var order []*database.Message
	for _, ev := range evts {
		msg, err := e.br.DB.Message.GetPartByMXID(ctx, ev.EventID)
		if err != nil {
			return 0, err
		} else if msg == nil || byID[msg.ID] != nil || !strings.HasPrefix(string(msg.ID), string(metaid.MessageIDPrefixWA)) {
			continue
		}
		byID[msg.ID], parts[msg.ID] = ev, msg
		order = append(order, msg)
	}
	if len(order) == 0 {
		return 0, nil
	}
	portal, err := e.br.GetPortalByKey(ctx, order[0].Room)
	if err != nil {
		return 0, err
	}
	ul := e.login(ctx)
	if portal == nil || ul == nil || !portal.Metadata.(*metaid.PortalMetadata).ThreadType.IsWhatsApp() {
		return 0, nil
	}
	api, ok := ul.Client.(bridgev2.BackfillingNetworkAPI)
	if !ok {
		return 0, nil
	}
	wanted := make(map[networkid.MessageID]bool, len(order))
	for _, msg := range order {
		wanted[msg.ID] = true
	}
	n := 0
	for _, msg := range order {
		if !wanted[msg.ID] {
			continue
		}
		resp, err := api.FetchMessages(connector.WithOnlyMessages(e.log.WithContext(ctx), wanted), bridgev2.FetchMessagesParams{
			Portal: portal, Count: 100,
			AnchorMessage: &database.Message{ID: msg.ID, Timestamp: msg.Timestamp.Add(time.Millisecond)},
		})
		if err != nil {
			return n, fmt.Errorf("fetching from Messenger failed: %w", err)
		}
		delete(wanted, msg.ID)
		if resp != nil {
			for _, m := range resp.Messages {
				ev := byID[m.ID]
				if ev == nil || m.ConvertedMessage == nil {
					continue
				}
				delete(wanted, m.ID)
				for _, part := range m.Parts {
					if part.ID != parts[m.ID].PartID || part.Content == nil || part.DontBridge ||
						part.Content.MsgType == event.MsgNotice && part.Content.Body == ev.noticeBody() {
						continue
					}
					if err = e.replaceWithPart(ctx, ev.EventID, part); err != nil {
						return n, err
					}
					n++
				}
			}
		}
		select {
		case <-ctx.Done():
			return n, ctx.Err()
		case <-time.After(300 * time.Millisecond):
		}
	}
	return n, nil
}

func (e *Engine) replaceWithPart(ctx context.Context, eventID id.EventID, part *bridgev2.ConvertedMessagePart) error {
	raw, err := marshalContent(&event.Content{Parsed: part.Content, Raw: part.Extra})
	if err != nil {
		return err
	}
	return e.store.ReplaceEventContent(ctx, eventID, part.Type.Type, raw)
}
