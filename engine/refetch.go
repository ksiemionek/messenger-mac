package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"time"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"
)

// handleRefetch downloads a message again from Messenger and replaces its stored copy. It is meant for
// attachments that failed to transfer (e.g. arrived while the E2EE connection was not ready yet).
func (e *Engine) handleRefetch(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	var req struct {
		EventID id.EventID `json:"event_id"`
	}
	if err := readJSON(r, &req); err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	stored, err := e.store.GetEvent(ctx, req.EventID)
	if err != nil || stored == nil || stored.RoomID != roomParam(r) {
		writeErr(w, http.StatusNotFound, errors.New("message not found"))
		return
	}
	msg, err := e.br.DB.Message.GetPartByMXID(ctx, req.EventID)
	if err != nil || msg == nil {
		writeErr(w, http.StatusNotFound, errors.New("message is not linked to Messenger"))
		return
	}
	portal, err := e.br.GetPortalByKey(ctx, msg.Room)
	if err != nil || portal == nil {
		writeErr(w, http.StatusNotFound, errors.New("portal not found"))
		return
	}
	ul := e.login(ctx)
	if ul == nil {
		writeErr(w, http.StatusBadRequest, errors.New("not logged in"))
		return
	}
	api, ok := ul.Client.(bridgev2.BackfillingNetworkAPI)
	if !ok {
		writeErr(w, http.StatusBadRequest, errors.New("history fetching not supported"))
		return
	}
	// fetch the few messages just before (and including) this one
	resp, err := api.FetchMessages(ctx, bridgev2.FetchMessagesParams{
		Portal:        portal,
		Forward:       false,
		Count:         10,
		AnchorMessage: &database.Message{ID: msg.ID, Timestamp: msg.Timestamp.Add(time.Millisecond)},
	})
	if err != nil {
		writeErr(w, http.StatusBadGateway, fmt.Errorf("fetching from Messenger failed: %w", err))
		return
	} else if resp == nil {
		writeErr(w, http.StatusBadRequest, errors.New("this chat's history can't be fetched again"))
		return
	}
	for _, m := range resp.Messages {
		if m.ID != msg.ID || m.ConvertedMessage == nil {
			continue
		}
		for _, part := range m.Parts {
			if part.ID != msg.PartID || part.Content == nil {
				continue
			}
			if part.Content.MsgType == event.MsgNotice && part.Content.Body == stored.noticeBody() {
				writeErr(w, http.StatusBadGateway, errors.New("Messenger still can't provide this attachment"))
				return
			}
			raw, err := marshalContent(&event.Content{Parsed: part.Content, Raw: part.Extra})
			if err != nil {
				writeErr(w, http.StatusInternalServerError, err)
				return
			}
			if err = e.store.ReplaceEventContent(ctx, req.EventID, part.Type.Type, raw); err != nil {
				writeErr(w, http.StatusInternalServerError, err)
				return
			}
			// no "notify": this is an old message being repaired, not a new one
			e.lm.hub.Emit("event", map[string]any{"room_id": stored.RoomID, "event_id": req.EventID, "type": part.Type.Type, "sender": stored.Sender, "rel_type": ""})
			writeJSON(w, http.StatusOK, map[string]any{"ok": true})
			return
		}
	}
	writeErr(w, http.StatusNotFound, errors.New("Messenger didn't return this message"))
}

func (e *StoredEvent) noticeBody() string {
	var c struct {
		Body string `json:"body"`
	}
	_ = json.Unmarshal(e.Content, &c)
	return c.Body
}

func (s *Store) ReplaceEventContent(ctx context.Context, eventID id.EventID, evtType string, content json.RawMessage) error {
	_, err := s.db.Exec(ctx, "UPDATE lm_event SET type=$2, content=$3 WHERE event_id=$1", eventID, evtType, string(content))
	return err
}
