package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"maunium.net/go/mautrix/bridgev2/status"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/coder/websocket"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"

	"go.mau.fi/mautrix-meta/pkg/connector"
	"go.mau.fi/mautrix-meta/pkg/messagix/useragent"
)

func (e *Engine) router() http.Handler {
	mux := http.NewServeMux()
	h := func(pattern string, fn func(w http.ResponseWriter, r *http.Request)) {
		mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
			if !e.checkToken(r) {
				http.Error(w, "unauthorized", http.StatusUnauthorized)
				return
			}
			fn(w, r)
		})
	}
	h("GET /api/status", e.handleStatus)
	h("POST /api/login/cookies", e.handleLoginCookies)
	h("POST /api/login/pin", e.handleLoginPIN)
	h("POST /api/logout", e.handleLogout)
	h("GET /api/rooms", e.handleRooms)
	h("GET /api/rooms/{room}", e.handleRoom)
	h("GET /api/rooms/{room}/messages", e.handleMessages)
	h("GET /api/rooms/{room}/members", e.handleMembers)
	h("GET /api/messages/{event}", e.handleMessage)
	h("GET /api/messages/{event}/view_once", e.handleViewOnce)
	h("POST /api/messages/{event}/viewed", e.handleViewed)
	h("POST /api/rooms/{room}/send", e.handleSend)
	h("POST /api/rooms/{room}/upload", e.handleUpload)
	h("POST /api/rooms/{room}/react", e.handleReact)
	h("POST /api/rooms/{room}/redact", e.handleRedact)
	h("POST /api/rooms/{room}/edit", e.handleEdit)
	h("POST /api/rooms/{room}/read", e.handleRead)
	h("POST /api/rooms/{room}/unread", e.handleUnread)
	h("POST /api/rooms/{room}/typing", e.handleTyping)
	h("POST /api/rooms/{room}/mute", e.handleMute)
	h("POST /api/rooms/{room}/backfill", e.handleBackfill)
	h("POST /api/rooms/{room}/refetch", e.handleRefetch)
	h("POST /api/rooms/{room}/forward", e.handleForward)
	h("GET /api/stickers", e.handleRecentStickers)
	h("GET /api/people", e.handleSearchPeople)
	h("POST /api/chats/dm", e.handleStartDM)
	h("POST /api/chats/group", e.handleCreateGroup)
	h("GET /api/search", e.handleSearch)
	h("GET /api/rooms/{room}/settings", e.handleRoomSettings)
	h("POST /api/rooms/{room}/theme", e.handleSetTheme)
	h("POST /api/rooms/{room}/emoji", e.handleSetEmoji)
	h("POST /api/rooms/{room}/pin", e.handlePin)
	h("POST /api/rooms/{room}/nickname", e.handleSetNickname)
	h("POST /api/rooms/{room}/rename", e.handleRename)
	h("GET /api/rooms/{room}/media", e.handleRoomMedia)
	h("POST /api/rooms/{room}/members/add", e.handleAddMembers)
	h("POST /api/rooms/{room}/members/remove", e.handleRemoveMember)
	h("POST /api/rooms/{room}/leave", e.handleLeave)
	h("POST /api/rooms/{room}/admin", e.handleSetAdmin)
	h("POST /api/rooms/{room}/photo", e.handleSetGroupPhoto)
	h("POST /api/rooms/{room}/delete", e.handleDeleteChat)
	h("POST /api/rooms/{room}/block", e.handleBlock)
	h("POST /api/rooms/{room}/accept", e.handleAcceptRequest)
	h("POST /api/rooms/{room}/delete_for_me", e.handleDeleteForMe)
	h("GET /api/themes", e.handleThemes)
	h("GET /api/ws", e.handleWS)
	h("GET /media/{media}", e.handleMedia)
	h("GET /theme-asset/{key}", e.handleThemeAsset)
	return mux
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeErr(w http.ResponseWriter, status int, err error) {
	writeJSON(w, status, map[string]any{"error": err.Error()})
}

func readJSON(r *http.Request, v any) error {
	return json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(v)
}

func roomParam(r *http.Request) id.RoomID { return id.RoomID(r.PathValue("room")) }

// ---------- status & login ----------

func (e *Engine) handleStatus(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	resp := map[string]any{
		"logged_in":    false,
		"bridge_state": e.lm.GetBridgeState(),
		"user_agent":   useragent.UserAgent,
	}
	if ul := e.login(ctx); ul != nil {
		resp["logged_in"] = true
		ghostMXID := e.lm.FormatGhostMXID(nidUser(string(ul.ID)))
		name, avatar := e.store.GetProfile(ctx, ghostMXID)
		if name == "" {
			name = ul.RemoteName
		}
		resp["user"] = map[string]any{"id": ul.ID, "name": name, "avatar": mediaURL(avatar), "mxid": ghostMXID}
		resp["bridge_state"] = ul.BridgeState.GetPrev()
		resp["session_ended"] = sessionEnded(ul)
	}
	e.loginLock.Lock()
	resp["login_in_progress"] = e.loginProc != nil
	e.loginLock.Unlock()
	writeJSON(w, http.StatusOK, resp)
}

// sessionEnded reports whether Facebook ended this login's session (e.g. the device was logged out remotely).
func sessionEnded(ul *bridgev2.UserLogin) bool {
	switch ul.BridgeState.GetPrev().StateEvent {
	case status.StateBadCredentials, status.StateLoggedOut:
		return true
	}
	return false
}

func (e *Engine) handleLoginCookies(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Cookies map[string]string `json:"cookies"`
	}
	if err := readJSON(r, &req); err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	ctx := e.br.BackgroundCtx
	e.loginLock.Lock()
	defer e.loginLock.Unlock()
	user, err := e.user(ctx)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	if existing := user.GetDefaultLogin(); existing != nil && !sessionEnded(existing) {
		writeJSON(w, http.StatusOK, map[string]any{"type": "complete", "already": true})
		return
	}
	// a login whose session Facebook ended is logged into again in place, keeping chats and history
	proc, err := e.conn.CreateLogin(ctx, user, connector.FlowIDFacebookCookies)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	if _, err = proc.Start(ctx); err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	step, err := proc.(bridgev2.LoginProcessCookies).SubmitCookies(ctx, req.Cookies)
	e.finishLoginStep(w, proc, step, err)
}

func (e *Engine) handleLoginPIN(w http.ResponseWriter, r *http.Request) {
	var req struct {
		PIN string `json:"pin"`
	}
	if err := readJSON(r, &req); err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	e.loginLock.Lock()
	defer e.loginLock.Unlock()
	proc, ok := e.loginProc.(bridgev2.LoginProcessUserInput)
	if !ok {
		writeErr(w, http.StatusBadRequest, errors.New("no login waiting for PIN"))
		return
	}
	step, err := proc.SubmitUserInput(e.br.BackgroundCtx, map[string]string{"pin": req.PIN})
	e.finishLoginStep(w, e.loginProc, step, err)
}

// must hold loginLock
func (e *Engine) finishLoginStep(w http.ResponseWriter, proc bridgev2.LoginProcess, step *bridgev2.LoginStep, err error) {
	if err != nil {
		e.log.Err(err).Msg("Login step failed")
		// keep the process if it is waiting for user input (e.g. wrong PIN)
		if _, ok := proc.(bridgev2.LoginProcessUserInput); !ok || e.loginProc == nil {
			e.loginProc = nil
		}
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	switch step.Type {
	case bridgev2.LoginStepTypeComplete:
		e.loginProc = nil
		ctx := e.br.BackgroundCtx
		if user, err := e.user(ctx); err == nil && user.AccessToken == "" {
			_ = user.LoginDoublePuppet(ctx, "local")
		}
		writeJSON(w, http.StatusOK, map[string]any{"type": "complete"})
	case bridgev2.LoginStepTypeUserInput:
		e.loginProc = proc
		writeJSON(w, http.StatusOK, map[string]any{"type": "pin", "step_id": step.StepID, "instructions": step.Instructions})
	default:
		e.loginProc = nil
		writeJSON(w, http.StatusOK, map[string]any{"type": string(step.Type), "step": step})
	}
}

func (e *Engine) handleLogout(w http.ResponseWriter, r *http.Request) {
	ctx := e.br.BackgroundCtx
	if ul := e.login(ctx); ul != nil {
		ul.Logout(ctx)
	}
	// the bridge has to forget the chats too, or after the next login it takes them for already set up
	if portals, err := e.br.GetAllPortalsWithMXID(ctx); err != nil {
		e.log.Err(err).Msg("Failed to list chats to forget")
	} else {
		for _, p := range portals {
			if err = e.dropPortal(ctx, p); err != nil {
				e.log.Err(err).Msg("Failed to forget a chat")
			}
		}
	}
	for _, t := range []string{"lm_event", "lm_room", "lm_member", "lm_receipt", "lm_power"} {
		_, _ = e.store.db.Exec(ctx, "DELETE FROM "+t)
	}
	// other people's names and avatars stay: the bridge remembers having sent them and wouldn't again
	_, _ = e.store.db.Exec(ctx, "DELETE FROM lm_profile WHERE user_id=$1", meMXID)
	e.lm.hub.Emit("logged_out", nil)
	writeJSON(w, http.StatusOK, map[string]any{})
}

// ---------- reading ----------

func (e *Engine) handleRooms(w http.ResponseWriter, r *http.Request) {
	rooms, err := e.lm.Rooms(r.Context())
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"rooms": rooms})
}

func (e *Engine) handleRoom(w http.ResponseWriter, r *http.Request) {
	room, err := e.lm.RoomSummary(r.Context(), roomParam(r))
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
	} else if room == nil {
		writeErr(w, http.StatusNotFound, errors.New("room not found"))
	} else {
		writeJSON(w, http.StatusOK, room)
	}
}

func (e *Engine) handleMessages(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	beforeTS, _ := strconv.ParseInt(q.Get("before_ts"), 10, 64)
	beforeSeq, _ := strconv.ParseInt(q.Get("before_seq"), 10, 64)
	limit, _ := strconv.Atoi(q.Get("limit"))
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	ctx := r.Context()
	roomID := roomParam(r)
	var msgs []*Message
	var err error
	if afterTS, _ := strconv.ParseInt(q.Get("after_ts"), 10, 64); afterTS > 0 {
		afterSeq, _ := strconv.ParseInt(q.Get("after_seq"), 10, 64)
		msgs, err = e.lm.MessagesAfter(ctx, roomID, afterTS, afterSeq, limit)
	} else {
		msgs, err = e.lm.Messages(ctx, roomID, beforeTS, beforeSeq, limit)
	}
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	receipts, _ := e.store.GetReceipts(ctx, roomID)
	type rcpt struct {
		Receipt
		Name   string `json:"name"`
		Avatar string `json:"avatar"`
	}
	outR := make([]rcpt, 0, len(receipts))
	nicks := e.store.RoomNicknames(ctx, roomID)
	for _, rc := range receipts {
		n, a := e.store.GetProfile(ctx, rc.UserID)
		if nick := nicks[rc.UserID]; nick != "" {
			n = nick
		}
		outR = append(outR, rcpt{rc, n, mediaURL(a)})
	}
	writeJSON(w, http.StatusOK, map[string]any{"messages": msgs, "receipts": outR, "has_more_local": len(msgs) == limit})
}

func (e *Engine) handleMessage(w http.ResponseWriter, r *http.Request) {
	m, err := e.lm.Message(r.Context(), id.EventID(r.PathValue("event")))
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
	} else if m == nil {
		writeErr(w, http.StatusNotFound, errors.New("not found"))
	} else {
		writeJSON(w, http.StatusOK, m)
	}
}

func (e *Engine) handleMembers(w http.ResponseWriter, r *http.Request) {
	members, err := e.store.GetMembers(r.Context(), roomParam(r))
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	type mem struct {
		UserID   id.UserID `json:"user_id"`
		Name     string    `json:"name"`
		Avatar   string    `json:"avatar"`
		Nickname string    `json:"nickname,omitempty"`
		Admin    bool      `json:"admin,omitempty"`
	}
	nicks := e.store.RoomNicknames(r.Context(), roomParam(r))
	admins := e.admins(r.Context(), roomParam(r))
	out := []mem{}
	for uid, m := range members {
		if uid == botMXID || m.Membership != event.MembershipJoin {
			continue
		}
		name, avatar := m.Displayname, string(m.AvatarURL)
		if uid == meMXID && avatar == "" {
			// my own member entry carries no profile; use my Facebook one
			if my := e.myContactID(r.Context()); my != "" {
				n, a := e.store.GetProfile(r.Context(), id.UserID(ghostMXIDString(my)))
				avatar = a
				if name == "" {
					name = n
				}
			}
		}
		out = append(out, mem{uid, name, mediaURL(avatar), nicks[uid], admins[uid]})
	}
	writeJSON(w, http.StatusOK, map[string]any{"members": out})
}

func (e *Engine) handleMedia(w http.ResponseWriter, r *http.Request) {
	path, mimeType, name, err := e.store.GetMedia(r.Context(), r.PathValue("media"))
	if err != nil {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	f, err := os.Open(path)
	if err != nil {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	defer f.Close()
	st, _ := f.Stat()
	if mimeType != "" {
		w.Header().Set("Content-Type", mimeType)
	}
	w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
	http.ServeContent(w, r, name, st.ModTime(), f)
}

// ---------- sending ----------

func (e *Engine) queueOwnEvent(ctx context.Context, roomID id.RoomID, evtType event.Type, content *event.Content, redacts id.EventID) (id.EventID, error) {
	if e.login(ctx) == nil {
		return "", errors.New("not logged in")
	}
	evt := &event.Event{
		ID: randomEventID(), RoomID: roomID, Sender: meMXID, Type: evtType,
		Timestamp: nowMS(), Content: *content, Redacts: redacts,
	}
	raw, err := marshalContent(content)
	if err != nil {
		return "", err
	}
	relType, target := relationOf(evtType, raw)
	stored := &StoredEvent{
		EventID: evt.ID, RoomID: roomID, Sender: meMXID, Type: evtType.Type,
		Content: raw, TS: evt.Timestamp, RelType: relType, RelTarget: target, Status: "sending",
	}
	if _, err = e.store.InsertEvent(ctx, stored); err != nil {
		return "", err
	}
	e.lm.onNewEvent(ctx, stored)
	go func() {
		res := e.br.QueueMatrixEvent(e.br.BackgroundCtx, evt)
		if !res.Success && !res.Queued && !res.Ignored {
			msg := "failed to send"
			if res.Error != nil {
				msg = res.Error.Error()
			}
			if roomID, _ := e.store.SetEventStatus(e.br.BackgroundCtx, evt.ID, "failed", msg); roomID != "" {
				e.lm.hub.Emit("message_status", map[string]any{"room_id": roomID, "event_id": evt.ID, "status": "failed", "error": msg})
			}
		}
	}()
	return evt.ID, nil
}

func (e *Engine) handleSend(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Text     string       `json:"text"`
		ReplyTo  id.EventID   `json:"reply_to"`
		Mentions []mentionReq `json:"mentions"`
	}
	if err := readJSON(r, &req); err != nil || strings.TrimSpace(req.Text) == "" {
		writeErr(w, http.StatusBadRequest, errors.New("empty message"))
		return
	}
	msg := &event.MessageEventContent{MsgType: event.MsgText, Body: req.Text}
	withMentions(msg, req.Mentions)
	if req.ReplyTo != "" {
		msg.RelatesTo = &event.RelatesTo{InReplyTo: &event.InReplyTo{EventID: req.ReplyTo}}
	}
	evtID, err := e.queueOwnEvent(r.Context(), roomParam(r), event.EventMessage, &event.Content{Parsed: msg}, "")
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"event_id": evtID})
}

func (e *Engine) handleUpload(w http.ResponseWriter, r *http.Request) {
	if err := r.ParseMultipartForm(32 << 20); err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	file, hdr, err := r.FormFile("file")
	if err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, 100<<20))
	if err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	name := filepath.Base(hdr.Filename)
	mimeType := hdr.Header.Get("Content-Type")
	if mimeType == "" || mimeType == "application/octet-stream" {
		if t := mime.TypeByExtension(strings.ToLower(filepath.Ext(name))); t != "" {
			mimeType = t
		} else {
			mimeType = http.DetectContentType(data)
		}
	}
	mimeType = strings.SplitN(mimeType, ";", 2)[0]
	voice := r.FormValue("voice") == "1"
	if voice {
		// recorded by the app as AAC in an .m4a, which Messenger takes as a voice clip as is
		mimeType = "audio/mp4"
	} else if strings.HasPrefix(mimeType, "audio/") {
		if data, name, mimeType = sendableAudio(r.Context(), data, name, mimeType); mimeType == "" {
			mimeType = "application/octet-stream"
		}
	}
	uri, err := e.lm.saveMedia(r.Context(), data, name, mimeType)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	msg := &event.MessageEventContent{
		Body: name, FileName: name, URL: uri,
		Info: &event.FileInfo{MimeType: mimeType, Size: len(data)},
	}
	switch {
	case strings.HasPrefix(mimeType, "image/"):
		msg.MsgType = event.MsgImage
		if cfg, _, err := image.DecodeConfig(bytes.NewReader(data)); err == nil {
			msg.Info.Width, msg.Info.Height = cfg.Width, cfg.Height
		}
	case strings.HasPrefix(mimeType, "video/"):
		msg.MsgType = event.MsgVideo
		// the phone apps show a video without a thumbnail and size as unavailable
		msg.Info.Width, _ = strconv.Atoi(r.FormValue("width"))
		msg.Info.Height, _ = strconv.Atoi(r.FormValue("height"))
		msg.Info.Duration, _ = strconv.Atoi(r.FormValue("duration_ms"))
		if thumb, err := base64.StdEncoding.DecodeString(r.FormValue("thumbnail")); err == nil && len(thumb) > 0 {
			if turi, err := e.lm.saveMedia(r.Context(), thumb, "thumbnail.jpg", "image/jpeg"); err == nil {
				msg.Info.ThumbnailURL = turi
				tw, _ := strconv.Atoi(r.FormValue("thumbnail_width"))
				th, _ := strconv.Atoi(r.FormValue("thumbnail_height"))
				msg.Info.ThumbnailInfo = &event.FileInfo{MimeType: "image/jpeg", Size: len(thumb), Width: tw, Height: th}
			}
		}
	case strings.HasPrefix(mimeType, "audio/"):
		msg.MsgType = event.MsgAudio
		if !voice {
			msg.Info.Duration = audioDurationMS(r.Context(), data, name)
		}
	default:
		msg.MsgType = event.MsgFile
	}
	var raw map[string]any
	if voice {
		msg.MsgType = event.MsgAudio
		durationMS, _ := strconv.Atoi(r.FormValue("duration_ms"))
		var waveform []int
		_ = json.Unmarshal([]byte(r.FormValue("waveform")), &waveform)
		msg.Info.Duration = durationMS
		msg.MSC1767Audio = &event.MSC1767Audio{Duration: durationMS, Waveform: waveform}
		msg.MSC3245Voice = &event.MSC3245Voice{}
		// the encrypted-chat path looks for the voice flag in the raw content
		raw = map[string]any{"org.matrix.msc3245.voice": map[string]any{}}
	}
	if caption := strings.TrimSpace(r.FormValue("caption")); caption != "" {
		msg.Body = caption
	}
	if replyTo := r.FormValue("reply_to"); replyTo != "" {
		msg.RelatesTo = &event.RelatesTo{InReplyTo: &event.InReplyTo{EventID: id.EventID(replyTo)}}
	}
	evtID, err := e.queueOwnEvent(r.Context(), roomParam(r), event.EventMessage, &event.Content{Parsed: msg, Raw: raw}, "")
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"event_id": evtID})
}

func (e *Engine) handleReact(w http.ResponseWriter, r *http.Request) {
	var req struct {
		EventID id.EventID `json:"event_id"`
		Key     string     `json:"key"`
	}
	if err := readJSON(r, &req); err != nil || req.EventID == "" || req.Key == "" {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	ctx := r.Context()
	roomID := roomParam(r)
	// Messenger allows one reaction per person: toggle off if same, replace otherwise.
	related, _ := e.store.RelatedEvents(ctx, []id.EventID{req.EventID})
	for _, rel := range related {
		if rel.RelType == "m.annotation" && rel.Sender == meMXID {
			var c event.ReactionEventContent
			_ = json.Unmarshal(rel.Content, &c)
			if c.RelatesTo.Key == req.Key {
				_, err := e.queueOwnEvent(ctx, roomID, event.EventRedaction, &event.Content{Parsed: &event.RedactionEventContent{Redacts: rel.EventID}}, rel.EventID)
				if err != nil {
					writeErr(w, http.StatusInternalServerError, err)
				} else {
					writeJSON(w, http.StatusOK, map[string]any{"removed": true})
				}
				return
			}
		}
	}
	content := &event.ReactionEventContent{RelatesTo: event.RelatesTo{Type: event.RelAnnotation, EventID: req.EventID, Key: req.Key}}
	evtID, err := e.queueOwnEvent(ctx, roomID, event.EventReaction, &event.Content{Parsed: content}, "")
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	// Hide the previous own reaction locally (the bridge replaces it on Messenger's side).
	for _, rel := range related {
		if rel.RelType == "m.annotation" && rel.Sender == meMXID {
			_, _ = e.store.db.Exec(ctx, "UPDATE lm_event SET redacted=1 WHERE event_id=$1", rel.EventID)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"event_id": evtID})
}

func (e *Engine) handleRedact(w http.ResponseWriter, r *http.Request) {
	var req struct {
		EventID id.EventID `json:"event_id"`
	}
	if err := readJSON(r, &req); err != nil || req.EventID == "" {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	_, err := e.queueOwnEvent(r.Context(), roomParam(r), event.EventRedaction, &event.Content{Parsed: &event.RedactionEventContent{Redacts: req.EventID}}, req.EventID)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (e *Engine) handleEdit(w http.ResponseWriter, r *http.Request) {
	var req struct {
		EventID id.EventID `json:"event_id"`
		Text    string     `json:"text"`
	}
	if err := readJSON(r, &req); err != nil || req.EventID == "" || strings.TrimSpace(req.Text) == "" {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	msg := &event.MessageEventContent{MsgType: event.MsgText, Body: req.Text}
	msg.SetEdit(req.EventID)
	_, err := e.queueOwnEvent(r.Context(), roomParam(r), event.EventMessage, &event.Content{Parsed: msg}, "")
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (e *Engine) handleRead(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	roomID := roomParam(r)
	room, err := e.lm.RoomSummary(ctx, roomID)
	if err != nil || room == nil {
		writeErr(w, http.StatusNotFound, errors.New("room not found"))
		return
	}
	evts, _ := e.store.TimelineEvents(ctx, roomID, 1<<62, 1<<62, 1)
	if len(evts) == 0 {
		writeJSON(w, http.StatusOK, map[string]any{})
		return
	}
	last := evts[0]
	needRemote := last.TS > room.MyReadTS || room.MarkedUnread
	// up to the last message, or a newer reaction to one of mine, so that reads too
	_ = e.store.SetMyRead(ctx, roomID, max(last.TS, room.LastTS))
	e.lm.hub.Emit("room_changed", map[string]any{"room_id": roomID})
	if needRemote && last.Sender != meMXID {
		rc := &event.Event{
			Sender: meMXID,
			Type:   event.EphemeralEventReceipt,
			RoomID: roomID,
			// the bridge routes receipts (and typing) only when marked as ephemeral; without it they were
			// dropped silently, so the other side saw a message as read only once a reply implied it
			Mautrix: event.MautrixInfo{EventSource: event.SourceEphemeral},
			Content: event.Content{Parsed: &event.ReceiptEventContent{
				last.EventID: {event.ReceiptTypeRead: {meMXID: {Timestamp: time.Now()}}},
			}},
		}
		go e.br.QueueMatrixEvent(e.br.BackgroundCtx, rc)
	}
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (e *Engine) handleUnread(w http.ResponseWriter, r *http.Request) {
	err := e.store.SetRoomField(r.Context(), roomParam(r), "marked_unread", true)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	e.lm.hub.Emit("room_changed", map[string]any{"room_id": roomParam(r)})
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (e *Engine) handleTyping(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Typing bool `json:"typing"`
	}
	_ = readJSON(r, &req)
	users := []id.UserID{}
	if req.Typing {
		users = append(users, meMXID)
	}
	evt := &event.Event{
		Sender: meMXID, Type: event.EphemeralEventTyping, RoomID: roomParam(r),
		Mautrix: event.MautrixInfo{EventSource: event.SourceEphemeral},
		Content: event.Content{Parsed: &event.TypingEventContent{UserIDs: users}},
	}
	go e.br.QueueMatrixEvent(e.br.BackgroundCtx, evt)
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (e *Engine) handleMute(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Muted   bool `json:"muted"`
		Minutes int  `json:"minutes"`
	}
	_ = readJSON(r, &req)
	var until, remote int64
	if req.Muted {
		until = time.Now().AddDate(50, 0, 0).UnixMilli()
		remote = -1
		if req.Minutes > 0 {
			until = time.Now().Add(time.Duration(req.Minutes) * time.Minute).UnixMilli()
			remote = until
		}
	}
	if err := e.store.SetRoomField(r.Context(), roomParam(r), "muted_until", until); err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	go func(roomID id.RoomID) {
		ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 30*time.Second)
		defer cancel()
		if err := e.setMuteRemote(ctx, roomID, remote); err != nil {
			e.log.Warn().Err(err).Msg("Failed to sync mute setting")
		}
	}(roomParam(r))
	e.lm.hub.Emit("room_changed", map[string]any{"room_id": roomParam(r)})
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (e *Engine) handleBackfill(w http.ResponseWriter, r *http.Request) {
	ctx := e.br.BackgroundCtx
	roomID := roomParam(r)
	portal, err := e.br.GetPortalByMXID(ctx, roomID)
	if err != nil || portal == nil {
		writeErr(w, http.StatusNotFound, errors.New("portal not found"))
		return
	}
	ul := e.login(ctx)
	if ul == nil {
		writeErr(w, http.StatusBadRequest, errors.New("not logged in"))
		return
	}
	task, _ := e.br.DB.BackfillTask.GetNextForPortal(ctx, portal.PortalKey, false)
	if task == nil {
		writeJSON(w, http.StatusOK, map[string]any{"done": true})
		return
	}
	done := make(chan error, 1)
	e.br.WakeupBackfillQueue(&bridgev2.ManualBackfill{
		Source: ul, Portal: portal, RequestCtx: r.Context(),
		DoneCallback: func(err error) { done <- err },
	})
	select {
	case err = <-done:
	case <-time.After(45 * time.Second):
		err = errors.New("timeout")
	case <-r.Context().Done():
		return
	}
	next, _ := e.br.DB.BackfillTask.GetNextForPortal(ctx, portal.PortalKey, false)
	resp := map[string]any{"done": next == nil}
	var oldest int64
	_ = e.store.db.QueryRow(ctx, "SELECT COALESCE(MIN(ts), 0) FROM lm_event WHERE room_id=$1 AND type IN ('m.room.message','m.sticker')", roomID).Scan(&oldest)
	resp["oldest_ts"] = oldest
	if err != nil {
		resp["error"] = err.Error()
	}
	writeJSON(w, http.StatusOK, resp)
}

// ---------- websocket ----------

func (e *Engine) handleWS(w http.ResponseWriter, r *http.Request) {
	c, err := websocket.Accept(w, r, &websocket.AcceptOptions{InsecureSkipVerify: true})
	if err != nil {
		return
	}
	defer c.CloseNow()
	ch := e.lm.hub.Subscribe()
	defer e.lm.hub.Unsubscribe(ch)
	ctx := c.CloseRead(r.Context())
	ping := time.NewTicker(30 * time.Second)
	defer ping.Stop()
	for {
		select {
		case msg := <-ch:
			wctx, cancel := context.WithTimeout(ctx, 10*time.Second)
			err = c.Write(wctx, websocket.MessageText, msg)
			cancel()
			if err != nil {
				return
			}
		case <-ping.C:
			pctx, cancel := context.WithTimeout(ctx, 10*time.Second)
			err = c.Ping(pctx)
			cancel()
			if err != nil {
				return
			}
		case <-ctx.Done():
			return
		}
	}
}
