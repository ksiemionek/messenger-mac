package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"

	"github.com/google/uuid"
	"go.mau.fi/whatsmeow"
	waTypes "go.mau.fi/whatsmeow/types"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/mautrix-meta/pkg/metaid"
)

// Chat management: group members and admins, the group photo, leaving, deleting a chat, blocking,
// message requests and deleting a message only for yourself.

// ---------- power levels (who is an admin) ----------

func (s *Store) PowerLevels(ctx context.Context, roomID id.RoomID) *event.PowerLevelsEventContent {
	var raw string
	pl := &event.PowerLevelsEventContent{}
	if s.db.QueryRow(ctx, "SELECT content FROM lm_power WHERE room_id=$1", roomID).Scan(&raw) == nil {
		_ = json.Unmarshal([]byte(raw), pl)
	}
	return pl
}

func (s *Store) SetPowerLevels(ctx context.Context, roomID id.RoomID, pl *event.PowerLevelsEventContent) error {
	raw, err := json.Marshal(pl)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(ctx, `INSERT INTO lm_power (room_id, content) VALUES ($1, $2)
		ON CONFLICT (room_id) DO UPDATE SET content=excluded.content`, roomID, string(raw))
	return err
}

// adminLevel is the lowest power level the connector gives an admin (WhatsApp-style groups use 50,
// Messenger groups 75 for admins and 95 for the creator).
const adminLevel = 50

func (e *Engine) admins(ctx context.Context, roomID id.RoomID) map[id.UserID]bool {
	out := map[id.UserID]bool{}
	pl := e.store.PowerLevels(ctx, roomID)
	myID := e.myContactID(ctx)
	for uid, lvl := range pl.Users {
		if lvl < adminLevel || uid == botMXID {
			continue
		}
		if myID != "" && uid == id.UserID(ghostMXIDString(myID)) {
			uid = meMXID
		}
		out[uid] = true
	}
	return out
}

func (e *Engine) myContactID(ctx context.Context) string {
	if ul := e.login(ctx); ul != nil {
		return string(ul.ID)
	}
	return ""
}

// contactIDFor turns a member's user ID into their Messenger ID.
func (e *Engine) contactIDFor(ctx context.Context, userID id.UserID) int64 {
	var s string
	if userID == meMXID {
		s = e.myContactID(ctx)
	} else if nid, ok := e.lm.ParseGhostMXID(userID); ok {
		s = string(nid)
	}
	n, _ := strconv.ParseInt(s, 10, 64)
	return n
}

func (e *Engine) fillManageSettings(ctx context.Context, ref *threadRef, out *RoomSettings) {
	p := ref.portal
	out.IsDM = p.OtherUserID != ""
	if out.IsDM {
		out.DMUserID = ghostMXIDString(string(p.OtherUserID))
	}
	out.Blocked = p.UserBlocked
	out.MessageRequest = p.MessageRequest
	if p.Disappear.Type != "" && p.Disappear.Timer > 0 {
		out.DisappearSeconds = int64(p.Disappear.Timer.Seconds())
	}
	out.Admins = []string{}
	for uid := range e.admins(ctx, p.MXID) {
		out.Admins = append(out.Admins, string(uid))
		if uid == meMXID {
			out.IsAdmin = true
		}
	}
	// a group without known admins: either Messenger hasn't told us yet, or (in old groups) there are none
	// and everyone may manage it
	out.AdminsKnown = len(out.Admins) > 0
	out.CanChangePhoto = !out.IsDM && !out.Encrypted
	out.CanDeleteForMe = !out.Encrypted
	if !out.IsDM {
		if m, _ := e.lm.GetMemberInfo(ctx, p.MXID, meMXID); m != nil && m.Membership != event.MembershipJoin {
			out.Left = true
		}
	}
}

// ---------- group members ----------

func (e *Engine) changeMembership(ctx context.Context, ref *threadRef, userID id.UserID, kind bridgev2.MembershipChangeType) error {
	if ref.client == nil || ref.client.Client == nil {
		return errors.New("not connected to Messenger")
	}
	if ref.portal.OtherUserID != "" {
		return errors.New("not a group chat")
	}
	var target bridgev2.GhostOrUserLogin
	if userID == meMXID {
		target = ref.client.UserLogin
	} else {
		nid, ok := e.lm.ParseGhostMXID(userID)
		if !ok {
			return errors.New("unknown user")
		}
		ghost, err := e.br.GetGhostByID(ctx, nid)
		if err != nil || ghost == nil {
			return errors.New("unknown user")
		}
		target = ghost
	}
	content := &event.MemberEventContent{Membership: kind.To}
	_, err := ref.client.HandleMatrixMembership(ctx, &bridgev2.MatrixMembershipChange{
		MatrixRoomMeta: bridgev2.MatrixRoomMeta[*event.MemberEventContent]{
			MatrixEventBase: bridgev2.MatrixEventBase[*event.MemberEventContent]{
				Event: &event.Event{
					ID: randomEventID(), RoomID: ref.portal.MXID, Sender: meMXID, Type: event.StateMember,
					StateKey: ptrStr(string(userID)), Timestamp: nowMS(), Content: event.Content{Parsed: content},
				},
				Content: content,
				Portal:  ref.portal,
			},
		},
		Target: target,
		Type:   kind,
	})
	if err != nil {
		return err
	}
	// show the change right away; Messenger's own update follows
	local := &event.MemberEventContent{Membership: event.MembershipLeave}
	if kind == bridgev2.Invite {
		local.Membership = event.MembershipJoin
		if g, ok := target.(*bridgev2.Ghost); ok {
			local.Displayname, local.AvatarURL = g.Name, g.AvatarMXC
		}
	}
	_ = e.store.SetMember(ctx, ref.portal.MXID, userID, local)
	e.lm.hub.Emit("room_settings", map[string]any{"room_id": ref.portal.MXID})
	return nil
}

func ptrStr(s string) *string { return &s }

func (e *Engine) handleAddMembers(w http.ResponseWriter, r *http.Request) {
	var req struct {
		UserIDs []id.UserID `json:"user_ids"`
	}
	if err := readJSON(r, &req); err != nil || len(req.UserIDs) == 0 {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	ref, err := e.threadFor(r.Context(), roomParam(r))
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	for _, uid := range req.UserIDs {
		if err := e.changeMembership(r.Context(), ref, uid, bridgev2.Invite); err != nil {
			writeErr(w, http.StatusBadGateway, err)
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (e *Engine) handleRemoveMember(w http.ResponseWriter, r *http.Request) {
	var req struct {
		UserID id.UserID `json:"user_id"`
	}
	if err := readJSON(r, &req); err != nil || req.UserID == "" || req.UserID == meMXID {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	ref, err := e.threadFor(r.Context(), roomParam(r))
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	taskResult(w, e.changeMembership(r.Context(), ref, req.UserID, bridgev2.Kick))
}

func (e *Engine) handleLeave(w http.ResponseWriter, r *http.Request) {
	ref, err := e.threadFor(r.Context(), roomParam(r))
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	taskResult(w, e.changeMembership(r.Context(), ref, meMXID, bridgev2.Leave))
}

// ---------- admins ----------

func (e *Engine) handleSetAdmin(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	var req struct {
		UserID id.UserID `json:"user_id"`
		Admin  bool      `json:"admin"`
	}
	if err := readJSON(r, &req); err != nil || req.UserID == "" {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	ref, err := e.threadFor(ctx, roomParam(r))
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	contact := e.contactIDFor(ctx, req.UserID)
	if contact == 0 {
		writeErr(w, http.StatusBadRequest, errors.New("unknown user"))
		return
	}
	if ref.client == nil || ref.client.Client == nil {
		writeErr(w, http.StatusBadGateway, errors.New("not connected to Messenger"))
		return
	}
	meta, _ := ref.portal.Metadata.(*metaid.PortalMetadata)
	level := 0
	if meta != nil && meta.ThreadType == table.ENCRYPTED_OVER_WA_GROUP {
		if ref.client.E2EEClient == nil {
			writeErr(w, http.StatusBadGateway, errors.New("not connected to Messenger"))
			return
		}
		action := whatsmeow.ParticipantChangeDemote
		if req.Admin {
			action, level = whatsmeow.ParticipantChangePromote, 50
		}
		target := waTypes.NewJID(strconv.FormatInt(contact, 10), waTypes.MessengerServer)
		resp, err := ref.client.E2EEClient.UpdateGroupParticipants(ctx, meta.JID(ref.portal.ID), []waTypes.JID{target}, action)
		if err == nil && len(resp) > 0 && resp[0].Error != 0 {
			err = fmt.Errorf("Messenger rejected the change (code %d)", resp[0].Error)
		}
		if err != nil {
			writeErr(w, http.StatusBadGateway, err)
			return
		}
	} else {
		isAdmin := 0
		if req.Admin {
			isAdmin, level = 1, 75
		}
		if err := e.runTask(ctx, ref, &socket.UpdateAdminTask{ThreadKey: ref.key, ContactID: contact, IsAdmin: isAdmin}); err != nil {
			writeErr(w, http.StatusBadGateway, err)
			return
		}
	}
	pl := e.store.PowerLevels(ctx, ref.portal.MXID)
	if pl.Users == nil {
		pl.Users = map[id.UserID]int{}
	}
	plUser := req.UserID
	if plUser == meMXID {
		plUser = id.UserID(ghostMXIDString(strconv.FormatInt(contact, 10)))
	}
	if level == 0 {
		delete(pl.Users, plUser)
	} else {
		pl.Users[plUser] = level
	}
	_ = e.store.SetPowerLevels(ctx, ref.portal.MXID, pl)
	e.lm.hub.Emit("room_settings", map[string]any{"room_id": ref.portal.MXID})
	writeJSON(w, http.StatusOK, map[string]any{})
}

// ---------- group photo ----------

func (e *Engine) handleSetGroupPhoto(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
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
	data, err := io.ReadAll(io.LimitReader(file, 20<<20))
	if err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	ref, err := e.threadFor(ctx, roomParam(r))
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	if ref.client == nil || ref.client.Client == nil {
		writeErr(w, http.StatusBadGateway, errors.New("not connected to Messenger"))
		return
	}
	if meta, _ := ref.portal.Metadata.(*metaid.PortalMetadata); meta != nil && meta.ThreadType.IsWhatsApp() {
		writeErr(w, http.StatusBadRequest, errors.New("Zmiana zdjęcia nie jest obsługiwana w czatach szyfrowanych."))
		return
	}
	mimeType := strings.SplitN(hdr.Header.Get("Content-Type"), ";", 2)[0]
	if !strings.HasPrefix(mimeType, "image/") {
		mimeType = http.DetectContentType(data)
	}
	mxc, err := e.lm.saveMedia(ctx, data, "avatar.jpg", mimeType)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	content := &event.RoomAvatarEventContent{URL: mxc}
	_, err = ref.client.HandleMatrixRoomAvatar(ctx, &bridgev2.MatrixRoomAvatar{
		MatrixEventBase: bridgev2.MatrixEventBase[*event.RoomAvatarEventContent]{
			Event: &event.Event{
				ID: randomEventID(), RoomID: ref.portal.MXID, Sender: meMXID, Type: event.StateRoomAvatar,
				StateKey: ptrStr(""), Timestamp: nowMS(), Content: event.Content{Parsed: content},
			},
			Content: content,
			Portal:  ref.portal,
		},
	})
	if err != nil {
		writeErr(w, http.StatusBadGateway, err)
		return
	}
	_ = e.store.SetRoomField(ctx, ref.portal.MXID, "avatar", string(mxc))
	e.lm.hub.Emit("room_changed", map[string]any{"room_id": ref.portal.MXID})
	writeJSON(w, http.StatusOK, map[string]any{})
}

// ---------- delete a chat ----------

func (e *Engine) handleDeleteChat(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	roomID := roomParam(r)
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	// Like "Delete chat" in Messenger: removes the conversation for you; in a group you stay a member.
	if err := e.runTask(ctx, ref, &socket.DeleteThreadTask{ThreadKey: ref.key, RemoveType: 0, SyncGroup: ref.syncGroup}); err != nil {
		writeErr(w, http.StatusBadGateway, err)
		return
	}
	bg := e.br.BackgroundCtx
	if err := ref.portal.Delete(bg); err != nil {
		e.log.Warn().Err(err).Msg("Failed to delete portal after deleting chat")
	}
	_ = e.br.Bot.DeleteRoom(bg, roomID, false)
	writeJSON(w, http.StatusOK, map[string]any{})
}

// ---------- blocking ----------

func (e *Engine) handleBlock(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	var req struct {
		UserID id.UserID `json:"user_id"` // empty: the other person in a 1:1 chat
		Block  bool      `json:"block"`
	}
	if err := readJSON(r, &req); err != nil {
		writeErr(w, http.StatusBadRequest, err)
		return
	}
	ref, err := e.threadFor(ctx, roomParam(r))
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	if ref.client == nil || ref.client.Client == nil {
		writeErr(w, http.StatusBadGateway, errors.New("not connected to Messenger"))
		return
	}
	var contact int64
	if req.UserID == "" {
		contact = metaid.ParseUserID(ref.portal.OtherUserID)
	} else if req.UserID != meMXID {
		contact = e.contactIDFor(ctx, req.UserID)
	}
	if contact == 0 {
		writeErr(w, http.StatusBadRequest, errors.New("unknown user"))
		return
	}
	action := 0
	if req.Block {
		action = 1
	}
	resp, err := ref.client.Client.ExecuteTasks(ctx, &socket.SetUserBlockStatusTask{
		BlockeeID: contact, RequestID: uuid.NewString(), UserBlockAction: action,
	})
	if err == nil && resp != nil {
		for _, reset := range resp.LSResetUserBlockStatus {
			if reset.ContactID == contact && !reset.Success {
				err = errors.New("Messenger odrzucił zmianę blokady")
			}
		}
		e.onTable(ctx, ref.client.UserLogin, resp)
	}
	if err != nil {
		writeErr(w, http.StatusBadGateway, err)
		return
	}
	// remember it on the 1:1 chat with that person
	if dm := e.dmPortalWith(ctx, networkid.UserID(strconv.FormatInt(contact, 10))); dm != nil && dm.UserBlocked != req.Block {
		dm.UserBlocked = req.Block
		_ = dm.Save(ctx)
		e.lm.hub.Emit("room_settings", map[string]any{"room_id": dm.MXID})
	}
	writeJSON(w, http.StatusOK, map[string]any{})
}

func (e *Engine) dmPortalWith(ctx context.Context, user networkid.UserID) *bridgev2.Portal {
	var mxid string
	if e.store.db.QueryRow(ctx, "SELECT mxid FROM portal WHERE other_user_id=$1 AND mxid IS NOT NULL LIMIT 1", string(user)).Scan(&mxid) != nil || mxid == "" {
		return nil
	}
	p, _ := e.br.GetPortalByMXID(ctx, id.RoomID(mxid))
	return p
}

// ---------- message requests ----------

func (e *Engine) handleAcceptRequest(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	ref, err := e.threadFor(ctx, roomParam(r))
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	if err := e.runTask(ctx, ref, &socket.AcceptMessageRequestTask{ThreadKey: ref.key, SyncGroup: ref.syncGroup}); err != nil {
		writeErr(w, http.StatusBadGateway, err)
		return
	}
	ref.portal.MessageRequest = false
	_ = ref.portal.Save(ctx)
	e.lm.hub.Emit("room_settings", map[string]any{"room_id": ref.portal.MXID})
	writeJSON(w, http.StatusOK, map[string]any{})
}

// ---------- delete a message only for me ----------

func (e *Engine) handleDeleteForMe(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	var req struct {
		EventID id.EventID `json:"event_id"`
	}
	if err := readJSON(r, &req); err != nil || req.EventID == "" {
		writeErr(w, http.StatusBadRequest, errors.New("bad request"))
		return
	}
	roomID := roomParam(r)
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	stored, _ := e.store.GetEvent(ctx, req.EventID)
	if stored == nil || stored.RoomID != roomID {
		writeErr(w, http.StatusNotFound, errors.New("message not found"))
		return
	}
	if msg, _ := e.br.DB.Message.GetPartByMXID(ctx, req.EventID); msg != nil {
		fbID, ok := metaid.ParseMessageID(msg.ID).(metaid.ParsedFBMessageID)
		if !ok {
			writeErr(w, http.StatusBadRequest, errors.New("Usuwanie u siebie nie działa w czatach szyfrowanych."))
			return
		}
		if err := e.runTask(ctx, ref, &socket.DeleteMessageMeOnlyTask{ThreadKey: ref.key, MessageId: fbID.ID}); err != nil {
			writeErr(w, http.StatusBadGateway, err)
			return
		}
		_ = e.br.DB.Message.Delete(ctx, msg.RowID)
	}
	// drop it here too, with its reactions and edits
	_, _ = e.store.db.Exec(ctx, "DELETE FROM lm_event WHERE event_id=$1 OR (room_id=$2 AND rel_target=$1)", req.EventID, roomID)
	e.lm.hub.Emit("room_changed", map[string]any{"room_id": roomID, "backfill": true})
	writeJSON(w, http.StatusOK, map[string]any{})
}
