package main

import (
	"context"
	"encoding/json"
	"strings"

	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"
)

// ---------- rooms ----------

type RoomSummary struct {
	RoomID       id.RoomID `json:"room_id"`
	Name         string    `json:"name"`
	Avatar       string    `json:"avatar"`
	IsDM         bool      `json:"is_dm"`
	DMUserID     id.UserID `json:"dm_user_id,omitempty"`
	MemberCount  int       `json:"member_count"`
	LastTS       int64     `json:"last_ts"`
	LastPreview  string    `json:"last_preview"`
	LastSender   string    `json:"last_sender"`
	LastFromMe   bool      `json:"last_from_me"`
	Unread       int       `json:"unread"`
	MarkedUnread bool      `json:"marked_unread"`
	MutedUntil   int64     `json:"muted_until"`
	Archived     bool      `json:"archived"`
	MyReadTS     int64     `json:"my_read_ts"`
}

const roomQuery = `
SELECT r.room_id, r.name, r.avatar, r.is_dm, r.created_ts, r.my_read_ts, r.marked_unread, r.muted_until, r.archived,
	(SELECT COUNT(*) FROM lm_member m WHERE m.room_id=r.room_id AND m.membership='join'),
	COALESCE((SELECT e.ts FROM lm_event e WHERE e.room_id=r.room_id AND e.rel_type='' AND e.type IN ('m.room.message','m.sticker') ORDER BY e.ts DESC, e.seq DESC LIMIT 1), 0),
	COALESCE((SELECT e.event_id FROM lm_event e WHERE e.room_id=r.room_id AND e.rel_type='' AND e.type IN ('m.room.message','m.sticker') ORDER BY e.ts DESC, e.seq DESC LIMIT 1), ''),
	(SELECT COUNT(*) FROM (SELECT 1 FROM lm_event e WHERE e.room_id=r.room_id AND e.rel_type='' AND e.type IN ('m.room.message','m.sticker')
		AND e.sender<>'@me:local' AND e.redacted=0 AND e.ts>r.my_read_ts LIMIT 100))
FROM lm_room r`

func (lm *LocalMatrix) listRooms(ctx context.Context, where string, args ...any) ([]*RoomSummary, error) {
	rows, err := lm.store.db.Query(ctx, roomQuery+" "+where, args...)
	if err != nil {
		return nil, err
	}
	type pending struct {
		r      *RoomSummary
		lastID id.EventID
	}
	var list []pending
	for rows.Next() {
		var r RoomSummary
		var createdTS int64
		var lastID string
		err = rows.Scan(&r.RoomID, &r.Name, &r.Avatar, &r.IsDM, &createdTS, &r.MyReadTS, &r.MarkedUnread, &r.MutedUntil, &r.Archived,
			&r.MemberCount, &r.LastTS, &lastID, &r.Unread)
		if err != nil {
			rows.Close()
			return nil, err
		}
		list = append(list, pending{&r, id.EventID(lastID)})
	}
	rows.Close()
	out := make([]*RoomSummary, 0, len(list))
	for _, p := range list {
		r := p.r
		nicks := lm.store.RoomNicknames(ctx, r.RoomID)
		if r.IsDM || r.Name == "" || r.Avatar == "" {
			if members, err := lm.store.GetMembers(ctx, r.RoomID); err == nil {
				for uid, m := range members {
					if uid == meMXID || uid == botMXID || m.Membership != event.MembershipJoin {
						continue
					}
					if r.IsDM || len(members) <= 2 {
						r.DMUserID = uid
						if nick := nicks[uid]; nick != "" {
							r.Name = nick
						} else if r.Name == "" {
							r.Name = m.Displayname
						}
						if r.Avatar == "" {
							r.Avatar = string(m.AvatarURL)
						}
					}
				}
			}
		}
		r.Avatar = mediaURL(r.Avatar)
		if p.lastID != "" {
			if e, _ := lm.store.GetEvent(ctx, p.lastID); e != nil {
				r.LastFromMe = e.Sender == meMXID
				if !r.LastFromMe {
					r.LastSender, _ = lm.store.GetProfile(ctx, e.Sender)
					if nick := nicks[e.Sender]; nick != "" {
						r.LastSender = nick
					}
				}
				if e.Redacted {
					r.LastPreview = "Wiadomość została usunięta"
				} else {
					r.LastPreview = lm.latestPreview(ctx, e)
				}
			}
		}
		out = append(out, r)
	}
	return out, nil
}

func (lm *LocalMatrix) Rooms(ctx context.Context) ([]*RoomSummary, error) {
	return lm.listRooms(ctx, "")
}

func (lm *LocalMatrix) RoomSummary(ctx context.Context, roomID id.RoomID) (*RoomSummary, error) {
	rooms, err := lm.listRooms(ctx, "WHERE r.room_id=$1", roomID)
	if err != nil || len(rooms) == 0 {
		return nil, err
	}
	return rooms[0], nil
}

// latestPreview applies the newest edit (if any) to the preview text.
func (lm *LocalMatrix) latestPreview(ctx context.Context, e *StoredEvent) string {
	rel, _ := lm.store.RelatedEvents(ctx, []id.EventID{e.EventID})
	content := e.Content
	for _, r := range rel {
		if r.RelType == "m.replace" && r.Sender == e.Sender {
			var c struct {
				NewContent json.RawMessage `json:"m.new_content"`
			}
			if json.Unmarshal(r.Content, &c) == nil && c.NewContent != nil {
				content = c.NewContent
			}
		}
	}
	return previewOf(e.Type, content)
}

func previewOf(evtType string, raw json.RawMessage) string {
	if evtType == event.EventSticker.Type {
		return "Naklejka"
	}
	var c event.MessageEventContent
	_ = json.Unmarshal(raw, &c)
	switch c.MsgType {
	case event.MsgImage:
		if isGIF(&c, raw) {
			return "GIF"
		}
		return "📷 Zdjęcie"
	case event.MsgVideo:
		if isGIF(&c, raw) {
			return "GIF"
		}
		return "🎥 Film"
	case event.MsgAudio:
		return "🎤 Wiadomość głosowa"
	case event.MsgFile:
		return "📎 " + c.Body
	case event.MsgLocation:
		return "📍 Lokalizacja"
	}
	body := c.Body
	if c.RelatesTo != nil && c.RelatesTo.InReplyTo != nil {
		body = stripReplyFallback(body)
	}
	return strings.TrimSpace(strings.ReplaceAll(body, "\n", " "))
}

func stripReplyFallback(body string) string {
	if !strings.HasPrefix(body, "> ") {
		return body
	}
	lines := strings.Split(body, "\n")
	i := 0
	for i < len(lines) && strings.HasPrefix(lines[i], ">") {
		i++
	}
	if i < len(lines) && lines[i] == "" {
		i++
	}
	return strings.Join(lines[i:], "\n")
}
