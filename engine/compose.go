package main

import (
	"context"
	"encoding/json"
	"errors"
	"go.mau.fi/mautrix-meta/pkg/connector"
	"html"
	"net/http"
	"sort"
	"strings"
	"time"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/bridgev2/provisionutil"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"
)

// ---------- forwarding (also used to resend a sticker or GIF seen in another chat) ----------

// forwardContent is the content of a message as it reads now (after edits), ready to send again:
// no reply, no edit relation, no mentions.
func (e *Engine) forwardContent(ctx context.Context, eventID id.EventID) (event.Type, map[string]any, error) {
	stored, err := e.store.GetEvent(ctx, eventID)
	if err != nil || stored == nil {
		return event.Type{}, nil, errors.New("message not found")
	}
	if stored.Redacted || (stored.Type != event.EventMessage.Type && stored.Type != event.EventSticker.Type) {
		return event.Type{}, nil, errors.New("this message can't be forwarded")
	}
	raw := stored.Content
	if related, err := e.store.RelatedEvents(ctx, []id.EventID{eventID}); err == nil {
		var latest *StoredEvent
		for _, rel := range related {
			if rel.RelType == "m.replace" && rel.Sender == stored.Sender && (latest == nil || rel.TS > latest.TS) {
				latest = rel
			}
		}
		if latest != nil {
			var edit struct {
				NewContent json.RawMessage `json:"m.new_content"`
			}
			if json.Unmarshal(latest.Content, &edit) == nil && len(edit.NewContent) > 0 {
				raw = edit.NewContent
			}
		}
	}
	if viewOnceViews(raw) > 0 {
		return event.Type{}, nil, errors.New("this message can't be forwarded")
	}
	var content map[string]any
	if err := json.Unmarshal(raw, &content); err != nil {
		return event.Type{}, nil, err
	}
	for _, k := range []string{"m.relates_to", "m.mentions", "m.new_content", "com.beeper.linkpreviews"} {
		delete(content, k)
	}
	evtType := event.EventMessage
	if stored.Type == event.EventSticker.Type {
		evtType = event.EventSticker
	}
	return evtType, content, nil
}

func (e *Engine) handleForward(w http.ResponseWriter, r *http.Request) {
	var req struct {
		EventID id.EventID `json:"event_id"`
	}
	if err := readJSON(r, &req); err != nil || req.EventID == "" {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	evtType, content, err := e.forwardContent(r.Context(), req.EventID)
	if err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	c := &event.Content{Raw: content}
	if err := c.ParseRaw(evtType); err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	evtID, err := e.queueOwnEvent(r.Context(), roomParam(r), evtType, c, "")
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"event_id": evtID})
}

// handleRecentStickers lists stickers (kind=sticker) or GIFs (kind=gif) seen in any chat, newest first,
// one per picture, so they can be sent again.
func (e *Engine) handleRecentStickers(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	gifs := r.URL.Query().Get("kind") == "gif"
	cond, limit := "type='m.sticker'", "400"
	if gifs {
		// GIFs are images or looping videos; isGIF tells them apart below
		cond, limit = "type='m.room.message' AND json_extract(content, '$.msgtype') IN ('m.image','m.video')", "3000"
	}
	q := "SELECT " + eventCols + " FROM lm_event WHERE rel_type='' AND redacted=0 AND " + cond + " ORDER BY ts DESC, seq DESC LIMIT " + limit
	evts, err := e.store.queryEvents(ctx, q)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	type item struct {
		EventID id.EventID `json:"event_id"`
		URL     string     `json:"url"`
		Mime    string     `json:"mime,omitempty"`
		Thumb   string     `json:"thumb,omitempty"`
		Width   int        `json:"width,omitempty"`
		Height  int        `json:"height,omitempty"`
	}
	out := []item{}
	seen := map[string]bool{}
	for _, ev := range evts {
		var c event.MessageEventContent
		if json.Unmarshal(ev.Content, &c) != nil || c.URL == "" || (gifs && !isGIF(&c, ev.Content)) {
			continue
		}
		// the same sticker arrives as a new upload every time; its name and size tell copies apart
		key := c.Body
		if c.Info != nil {
			key += "|" + c.Info.MimeType + "|" + itoa(c.Info.Size)
		}
		if seen[key] || seen[string(c.URL)] {
			continue
		}
		seen[key], seen[string(c.URL)] = true, true
		it := item{EventID: ev.EventID, URL: mediaURL(string(c.URL))}
		if c.Info != nil {
			it.Width, it.Height, it.Mime = c.Info.Width, c.Info.Height, c.Info.MimeType
			it.Thumb = mediaURL(string(c.Info.ThumbnailURL))
		}
		out = append(out, it)
		if len(out) >= 120 {
			break
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": out})
}

// ---------- new chats ----------

type personResult struct {
	ID     string    `json:"id"`
	MXID   id.UserID `json:"mxid"`
	Name   string    `json:"name"`
	Avatar string    `json:"avatar"`
	RoomID id.RoomID `json:"room_id,omitempty"`
}

// handleSearchPeople finds people to start a chat with on Messenger.
func (e *Engine) handleSearchPeople(w http.ResponseWriter, r *http.Request) {
	ul := e.login(r.Context())
	if ul == nil {
		writeErr(w, http.StatusUnauthorized, errors.New("not logged in"))
		return
	}
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if q == "" {
		writeJSON(w, http.StatusOK, map[string]any{"results": []personResult{}})
		return
	}
	ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 20*time.Second)
	defer cancel()
	resp, err := provisionutil.SearchUsers(ctx, ul, q)
	if err != nil {
		writeErr(w, http.StatusBadGateway, err)
		return
	}
	out := make([]personResult, 0, len(resp.Results))
	for _, res := range resp.Results {
		mxid := res.MXID
		if mxid == "" {
			mxid = e.lm.FormatGhostMXID(res.ID)
		}
		name, avatar := e.store.GetProfile(ctx, mxid)
		if name == "" {
			name = res.Name
		}
		p := personResult{ID: string(res.ID), MXID: mxid, Name: name, RoomID: res.DMRoomID}
		if avatar != "" {
			p.Avatar = mediaURL(avatar)
		} else if res.AvatarURL != "" {
			p.Avatar = mediaURL(string(res.AvatarURL))
		}
		if p.RoomID != "" && !e.store.RoomExists(ctx, p.RoomID) {
			p.RoomID = ""
		}
		out = append(out, p)
	}
	writeJSON(w, http.StatusOK, map[string]any{"results": out})
}

// networkUserID accepts a ghost MXID or a bare Messenger user ID.
func (e *Engine) networkUserID(s string) networkid.UserID {
	if strings.HasPrefix(s, "@") {
		if nid, ok := e.lm.ParseGhostMXID(id.UserID(s)); ok {
			return nid
		}
	}
	return networkid.UserID(s)
}

// handleStartDM opens the one-to-one chat with a person, creating it on Messenger if there's none yet.
func (e *Engine) handleStartDM(w http.ResponseWriter, r *http.Request) {
	var req struct {
		UserID string `json:"user_id"`
		// set when opening a chat found by search: fetch it without creating (and bumping) it
		Existing bool `json:"existing"`
	}
	if err := readJSON(r, &req); err != nil || req.UserID == "" {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	ul := e.login(r.Context())
	if ul == nil {
		writeErr(w, http.StatusUnauthorized, errors.New("not logged in"))
		return
	}
	ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 45*time.Second)
	defer cancel()
	if req.Existing {
		ctx = context.WithValue(ctx, connector.ContextKeyOpenExisting, true)
		// a chat opened earlier while its history didn't come stays empty here; drop this Mac's copy
		// first (nothing changes on Messenger), so opening it sets it up afresh with its history
		key := networkid.PortalKey{ID: networkid.PortalID(e.networkUserID(req.UserID)), Receiver: ul.ID}
		if portal, err := e.br.GetExistingPortalByKey(ctx, key); err == nil && portal != nil && portal.MXID != "" &&
			e.store.MessageCount(ctx, portal.MXID) == 0 {
			roomID := portal.MXID
			if err := portal.Delete(ctx); err != nil {
				e.log.Warn().Err(err).Msg("Failed to drop the empty chat's portal")
			}
			_ = e.br.Bot.DeleteRoom(ctx, roomID, false)
		}
	}
	resp, err := provisionutil.ResolveIdentifier(ctx, ul, string(e.networkUserID(req.UserID)), true)
	if err != nil {
		writeErr(w, http.StatusBadGateway, err)
		return
	}
	if resp.DMRoomID == "" {
		writeErr(w, http.StatusBadGateway, errors.New("Messenger didn't open the chat"))
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"room_id": resp.DMRoomID})
}

// handleCreateGroup makes a new group chat with the given people (at least two besides you).
func (e *Engine) handleCreateGroup(w http.ResponseWriter, r *http.Request) {
	var req struct {
		UserIDs []string `json:"user_ids"`
		Name    string   `json:"name"`
	}
	if err := readJSON(r, &req); err != nil || len(req.UserIDs) < 2 {
		writeErr(w, http.StatusBadRequest, errors.New("a group needs at least two other people"))
		return
	}
	ul := e.login(r.Context())
	if ul == nil {
		writeErr(w, http.StatusUnauthorized, errors.New("not logged in"))
		return
	}
	ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 60*time.Second)
	defer cancel()
	params := &bridgev2.GroupCreateParams{Type: "group"}
	for _, u := range req.UserIDs {
		params.Participants = append(params.Participants, e.networkUserID(u))
	}
	resp, err := provisionutil.CreateGroup(ctx, ul, params)
	if err != nil {
		writeErr(w, http.StatusBadGateway, err)
		return
	}
	roomID := resp.MXID
	if roomID == "" && resp.Portal != nil {
		roomID = resp.Portal.MXID
	}
	if roomID == "" {
		writeErr(w, http.StatusBadGateway, errors.New("Messenger didn't create the group"))
		return
	}
	// Messenger creates groups without a name; set it afterwards
	if name := strings.TrimSpace(req.Name); name != "" {
		if err := e.renameThread(ctx, roomID, name); err != nil {
			writeJSON(w, http.StatusOK, map[string]any{"room_id": roomID, "warning": err.Error()})
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"room_id": roomID})
}

// ---------- mentions ----------

type mentionReq struct {
	UserID id.UserID `json:"user_id"`
	Name   string    `json:"name"`
}

// withMentions turns "@Name" in the text into Matrix mention pills, which the connector sends to
// Messenger as real mentions.
func withMentions(msg *event.MessageEventContent, mentions []mentionReq) {
	type hit struct {
		at, end int
		m       mentionReq
	}
	var hits []hit
	used := make([]bool, len(msg.Body))
	for _, m := range mentions {
		if m.UserID == "" || m.Name == "" {
			continue
		}
		needle := "@" + m.Name
		from := 0
		for {
			i := strings.Index(msg.Body[from:], needle)
			if i < 0 {
				break
			}
			at := from + i
			end := at + len(needle)
			if !used[at] {
				for k := at; k < end; k++ {
					used[k] = true
				}
				hits = append(hits, hit{at, end, m})
			}
			from = end
		}
	}
	if len(hits) == 0 {
		return
	}
	sort.Slice(hits, func(i, j int) bool { return hits[i].at < hits[j].at })
	var b strings.Builder
	last := 0
	msg.Mentions = &event.Mentions{}
	for _, h := range hits {
		b.WriteString(htmlText(msg.Body[last:h.at]))
		b.WriteString(`<a href="` + h.m.UserID.URI().MatrixToURL() + `">` + html.EscapeString(h.m.Name) + `</a>`)
		msg.Mentions.Add(h.m.UserID)
		last = h.end
	}
	b.WriteString(htmlText(msg.Body[last:]))
	msg.Format = event.FormatHTML
	msg.FormattedBody = b.String()
}

func htmlText(s string) string {
	return strings.ReplaceAll(html.EscapeString(s), "\n", "<br>")
}
