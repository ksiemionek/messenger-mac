package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"

	"go.mau.fi/mautrix-meta/pkg/connector"
	"go.mau.fi/mautrix-meta/pkg/metaid"
	"go.mau.fi/mautrix-meta/pkg/msgconv"
)

// ViewOnce describes a photo or video sent to be seen once. Received ones come without the media itself,
// which is only handed out by handleViewOnce while there are views left.
type ViewOnce struct {
	Kind string `json:"kind"` // image or video
	Left int    `json:"left"`
	// how many times it may be opened in all
	Views int `json:"views"`
}

// viewOnceViews is how many times a message may be opened, or 0 if there is no limit.
func viewOnceViews(raw json.RawMessage) int {
	var c map[string]json.RawMessage
	if json.Unmarshal(raw, &c) != nil {
		return 0
	}
	switch string(c[msgconv.ViewOnceKey]) {
	case `"once"`:
		return 1
	case `"replay"`:
		return 2
	}
	return 0
}

// viewKey identifies a message by its Messenger ID, so what was seen stays seen after the chat is fetched again.
func (s *Store) viewKey(ctx context.Context, eventID id.EventID) string {
	var key string
	if s.db.QueryRow(ctx, "SELECT id FROM message WHERE mxid=$1", eventID).Scan(&key) != nil || key == "" {
		return string(eventID)
	}
	return key
}

func (s *Store) timesViewed(ctx context.Context, eventID id.EventID) (n int) {
	_ = s.db.QueryRow(ctx, "SELECT views FROM lm_viewed WHERE message_id=$1", s.viewKey(ctx, eventID)).Scan(&n)
	return
}

func (s *Store) addView(ctx context.Context, eventID id.EventID) error {
	_, err := s.db.Exec(ctx, `INSERT INTO lm_viewed (message_id, views) VALUES ($1, 1)
		ON CONFLICT (message_id) DO UPDATE SET views=views+1`, s.viewKey(ctx, eventID))
	return err
}

// limitViews hides the media of a received view-once message; my own stay visible.
func (lm *LocalMatrix) limitViews(ctx context.Context, m *Message, raw json.RawMessage) {
	views := viewOnceViews(raw)
	if views == 0 || (m.Kind != "image" && m.Kind != "video") {
		return
	}
	m.ViewOnce = &ViewOnce{Kind: m.Kind, Left: views, Views: views}
	if m.FromMe {
		return
	}
	m.ViewOnce.Left = max(views-lm.store.timesViewed(ctx, m.EventID), 0)
	m.Body = "Jednorazowe zdjęcie"
	if m.Kind == "video" {
		m.Body = "Jednorazowy film"
	}
	m.Kind, m.Media = "view_once", nil
}

// viewOnceEvent finds a received view-once message which still may be opened.
func (e *Engine) viewOnceEvent(w http.ResponseWriter, r *http.Request) *StoredEvent {
	ctx := r.Context()
	ev, err := e.store.GetEvent(ctx, id.EventID(r.PathValue("event")))
	if err != nil || ev == nil || ev.Redacted || ev.Sender == meMXID {
		writeErr(w, http.StatusNotFound, errors.New("message not found"))
		return nil
	}
	if views := viewOnceViews(ev.Content); views == 0 || e.store.timesViewed(ctx, ev.EventID) >= views {
		writeErr(w, http.StatusGone, errors.New("To zdjęcie zostało już obejrzane."))
		return nil
	}
	return ev
}

// handleViewOnce hands out the media. The view is counted by handleViewed once it is really on screen.
func (e *Engine) handleViewOnce(w http.ResponseWriter, r *http.Request) {
	if ev := e.viewOnceEvent(w, r); ev != nil {
		var c event.MessageEventContent
		_ = json.Unmarshal(ev.Content, &c)
		writeJSON(w, http.StatusOK, mediaOf(&c, ev.Content))
	}
}

func (e *Engine) handleViewed(w http.ResponseWriter, r *http.Request) {
	ev := e.viewOnceEvent(w, r)
	if ev == nil {
		return
	}
	if err := e.store.addView(r.Context(), ev.EventID); err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	e.lm.hub.Emit("event", map[string]any{"room_id": ev.RoomID, "event_id": ev.EventID, "type": ev.Type, "sender": ev.Sender, "rel_type": ""})
	writeJSON(w, http.StatusOK, map[string]any{})
}

const viewOnceMarked = "view_once_marked"

// markViewOnce finds out, once, which photos and videos stored by older versions were sent as view-once.
func (e *Engine) markViewOnce(ctx context.Context) {
	if e.store.KVGet(ctx, viewOnceMarked) != "" {
		return
	}
	evts, err := e.store.queryEvents(ctx, "SELECT "+eventCols+` FROM lm_event WHERE type='m.room.message' AND redacted=0
		AND sender<>$1 AND json_extract(content, '$.msgtype') IN ('m.image', 'm.video') ORDER BY ts DESC`, meMXID)
	if err != nil {
		e.log.Err(err).Msg("Failed to look for view-once photos")
		return
	}
	rooms := map[id.RoomID][]*StoredEvent{}
	for _, ev := range evts {
		rooms[ev.RoomID] = append(rooms[ev.RoomID], ev)
	}
	if len(rooms) > 0 && !e.waitForEncrypted(ctx, 5*time.Minute) {
		return
	}
	complete, marked, pages := true, 0, 0
	for room, list := range rooms {
		n, p, err := e.markRoomViewOnce(ctx, list)
		marked += n
		pages += p
		if err != nil {
			e.log.Err(err).Stringer("room", room).Msg("Failed to look for view-once photos in a chat")
			complete = false
		}
		if n > 0 {
			e.roomRepaired(room)
		}
	}
	e.log.Info().Int("found", marked).Int("pages", pages).Bool("complete", complete).Msg("Marked view-once photos")
	if complete && ctx.Err() == nil {
		e.store.KVSet(ctx, viewOnceMarked, "1")
	}
}

// pages of history looked through in one chat; view-once photos further back stay as they are
const maxViewOncePages = 60

func (e *Engine) markRoomViewOnce(ctx context.Context, evts []*StoredEvent) (marked, pages int, err error) {
	type target struct {
		ev  *StoredEvent
		msg *database.Message
	}
	var targets []target
	for _, ev := range evts {
		msg, err := e.br.DB.Message.GetPartByMXID(ctx, ev.EventID)
		if err != nil {
			return 0, 0, err
		} else if msg != nil && strings.HasPrefix(string(msg.ID), metaid.MessageIDPrefixWA+":") {
			targets = append(targets, target{ev, msg})
		}
	}
	if len(targets) == 0 {
		return
	}
	portal, err := e.br.GetPortalByKey(ctx, targets[0].msg.Room)
	if err != nil {
		return 0, 0, err
	}
	ul := e.login(ctx)
	if portal == nil || ul == nil || !portal.Metadata.(*metaid.PortalMetadata).ThreadType.IsWhatsApp() {
		return
	}
	api, ok := ul.Client.(bridgev2.BackfillingNetworkAPI)
	if !ok {
		return
	}
	kinds := map[networkid.MessageID]string{}
	reached := int64(1) << 62
	for _, t := range targets {
		ts := t.msg.Timestamp.UnixMilli()
		if ts >= reached {
			continue // on a page already read
		} else if pages == maxViewOncePages {
			break
		}
		resp, err := api.FetchMessages(connector.WithViewOnceKinds(e.log.WithContext(ctx), kinds), bridgev2.FetchMessagesParams{
			Portal: portal, Count: 100,
			AnchorMessage: &database.Message{ID: t.msg.ID, Timestamp: t.msg.Timestamp.Add(time.Millisecond)},
		})
		if err != nil {
			return marked, pages, err
		}
		pages++
		var cursor struct {
			Timestamp    int64 `json:"timestamp"`
			OpenThreadID int64 `json:"open_thread_id"`
		}
		if resp == nil || json.Unmarshal([]byte(resp.Cursor), &cursor) != nil || cursor.OpenThreadID != 0 || !resp.HasMore {
			break // no encrypted history before this page
		}
		reached = min(ts, cursor.Timestamp+1)
		select {
		case <-ctx.Done():
			return marked, pages, ctx.Err()
		case <-time.After(300 * time.Millisecond):
		}
	}
	for _, t := range targets {
		kind := kinds[t.msg.ID]
		if kind == "" {
			continue
		}
		var c map[string]any
		if json.Unmarshal(t.ev.Content, &c) != nil {
			continue
		}
		c[msgconv.ViewOnceKey] = kind
		raw, err := json.Marshal(c)
		if err != nil {
			return marked, pages, err
		}
		if err = e.store.ReplaceEventContent(ctx, t.ev.EventID, t.ev.Type, raw); err != nil {
			return marked, pages, err
		}
		marked++
	}
	return marked, pages, nil
}
