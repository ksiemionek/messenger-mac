package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.mau.fi/util/random"
	"maunium.net/go/mautrix"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/bridgev2/status"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"
)

const serverName = "local"

var (
	meMXID  = id.UserID("@me:" + serverName)
	botMXID = id.UserID("@bot:" + serverName)
)

// LocalMatrix replaces a Matrix homeserver: bridgev2 "sends" everything here and we
// persist it in SQLite and push live updates to the UI.
type LocalMatrix struct {
	br       *bridgev2.Bridge
	store    *Store
	mediaDir string
	hub      *Hub
	log      zerolog.Logger

	stateLock   sync.Mutex
	bridgeState status.BridgeState
}

var (
	_ bridgev2.MatrixConnector = (*LocalMatrix)(nil)
	_ bridgev2.MatrixAPI       = (*Intent)(nil)
)

func (lm *LocalMatrix) Init(br *bridgev2.Bridge) { lm.br = br }
func (lm *LocalMatrix) Start(ctx context.Context) error {
	if err := os.MkdirAll(lm.mediaDir, 0o700); err != nil {
		return err
	}
	if err := lm.store.Init(ctx); err != nil {
		return err
	}
	return lm.store.InitThreads(ctx)
}
func (lm *LocalMatrix) PreStop() {}
func (lm *LocalMatrix) Stop()    {}

func (lm *LocalMatrix) GetCapabilities() *bridgev2.MatrixCapabilities {
	return &bridgev2.MatrixCapabilities{AutoJoinInvites: true, BatchSending: true}
}

func (lm *LocalMatrix) ParseGhostMXID(userID id.UserID) (networkid.UserID, bool) {
	local, server, err := userID.Parse()
	if err != nil || server != serverName || !strings.HasPrefix(local, "fb_") {
		return "", false
	}
	return networkid.UserID(strings.TrimPrefix(local, "fb_")), true
}

func (lm *LocalMatrix) FormatGhostMXID(userID networkid.UserID) id.UserID {
	return id.NewUserID("fb_"+string(userID), serverName)
}

func (lm *LocalMatrix) GhostIntent(userID networkid.UserID) bridgev2.MatrixAPI {
	return &Intent{lm: lm, mxid: lm.FormatGhostMXID(userID)}
}

func (lm *LocalMatrix) NewUserIntent(ctx context.Context, userID id.UserID, accessToken string) (bridgev2.MatrixAPI, string, error) {
	if userID != meMXID {
		return nil, "", fmt.Errorf("unknown local user %s", userID)
	}
	return &Intent{lm: lm, mxid: meMXID, doublePuppet: true}, accessToken, nil
}

func (lm *LocalMatrix) BotIntent() bridgev2.MatrixAPI {
	return &Intent{lm: lm, mxid: botMXID}
}

func (lm *LocalMatrix) SendBridgeStatus(ctx context.Context, state *status.BridgeState) error {
	lm.stateLock.Lock()
	lm.bridgeState = *state
	lm.stateLock.Unlock()
	lm.log.Info().Str("state", string(state.StateEvent)).Str("error", string(state.Error)).Msg("Bridge state")
	lm.hub.Emit("bridge_state", state)
	return nil
}

func (lm *LocalMatrix) GetBridgeState() status.BridgeState {
	lm.stateLock.Lock()
	defer lm.stateLock.Unlock()
	return lm.bridgeState
}

func (lm *LocalMatrix) SendMessageStatus(ctx context.Context, ms *bridgev2.MessageStatus, info *bridgev2.MessageStatusEventInfo) {
	if info == nil || info.SourceEventID == "" {
		return
	}
	st := "sent"
	switch ms.Status {
	case event.MessageStatusSuccess:
		st = "sent"
	case event.MessageStatusPending:
		st = "sending"
	default:
		st = "failed"
	}
	msg := ms.Message
	if msg == "" && ms.InternalError != nil {
		msg = ms.InternalError.Error()
	}
	roomID, err := lm.store.SetEventStatus(ctx, info.SourceEventID, st, msg)
	if err != nil {
		lm.log.Err(err).Msg("Failed to update message status")
		return
	}
	if roomID != "" {
		lm.hub.Emit("message_status", map[string]any{"room_id": roomID, "event_id": info.SourceEventID, "status": st, "error": msg})
	}
}

func (lm *LocalMatrix) GenerateContentURI(ctx context.Context, mediaID networkid.MediaID) (id.ContentURIString, error) {
	return "", errors.New("direct media not supported")
}

func (lm *LocalMatrix) ParseContentURI(ctx context.Context, uri id.ContentURIString) (networkid.MediaID, error) {
	return nil, errors.New("direct media not supported")
}

func (lm *LocalMatrix) GetPowerLevels(ctx context.Context, roomID id.RoomID) (*event.PowerLevelsEventContent, error) {
	return lm.store.PowerLevels(ctx, roomID), nil
}

func (lm *LocalMatrix) GetMembers(ctx context.Context, roomID id.RoomID) (map[id.UserID]*event.MemberEventContent, error) {
	return lm.store.GetMembers(ctx, roomID)
}

func (lm *LocalMatrix) GetMemberInfo(ctx context.Context, roomID id.RoomID, userID id.UserID) (*event.MemberEventContent, error) {
	members, err := lm.store.GetMembers(ctx, roomID)
	if err != nil {
		return nil, err
	}
	return members[userID], nil
}

func (lm *LocalMatrix) BatchSend(ctx context.Context, roomID id.RoomID, req *mautrix.ReqBeeperBatchSend, extras []*bridgev2.MatrixSendExtra) (*mautrix.RespBeeperBatchSend, error) {
	resp := &mautrix.RespBeeperBatchSend{EventIDs: make([]id.EventID, len(req.Events))}
	var maxTS int64
	for i, evt := range req.Events {
		if evt.ID == "" {
			evt.ID = randomEventID()
		}
		resp.EventIDs[i] = evt.ID
		raw, err := marshalContent(&evt.Content)
		if err != nil {
			return nil, err
		}
		relType, target := relationOf(evt.Type, raw)
		_, err = lm.store.InsertEvent(ctx, &StoredEvent{
			EventID: evt.ID, RoomID: roomID, Sender: evt.Sender, Type: evt.Type.Type,
			Content: raw, TS: evt.Timestamp, RelType: relType, RelTarget: target,
		})
		if err != nil {
			return nil, err
		}
		if evt.Timestamp > maxTS {
			maxTS = evt.Timestamp
		}
	}
	if req.MarkReadBy == meMXID && maxTS > 0 {
		_ = lm.store.SetMyRead(ctx, roomID, maxTS)
	}
	lm.hub.Emit("room_changed", map[string]any{"room_id": roomID, "backfill": true})
	return resp, nil
}

func (lm *LocalMatrix) GenerateDeterministicRoomID(key networkid.PortalKey) id.RoomID {
	return id.RoomID(fmt.Sprintf("!%s.%s:%s", key.ID, key.Receiver, serverName))
}

func (lm *LocalMatrix) GenerateDeterministicEventID(roomID id.RoomID, _ networkid.PortalKey, messageID networkid.MessageID, partID networkid.PartID) id.EventID {
	h := sha256.New()
	h.Write([]byte(roomID))
	h.Write([]byte{0})
	h.Write([]byte(messageID))
	h.Write([]byte{0})
	h.Write([]byte(partID))
	return id.EventID("$" + base64.RawURLEncoding.EncodeToString(h.Sum(nil)) + ":" + serverName)
}

func (lm *LocalMatrix) GenerateReactionEventID(roomID id.RoomID, _ *database.Message, _ networkid.UserID, _ networkid.EmojiID) id.EventID {
	return randomEventID()
}

func (lm *LocalMatrix) ServerName() string { return serverName }

func randomEventID() id.EventID {
	return id.EventID("$" + base64.RawURLEncoding.EncodeToString(random.Bytes(24)) + ":" + serverName)
}

func marshalContent(c *event.Content) (json.RawMessage, error) {
	if c.VeryRaw != nil && c.Parsed == nil && c.Raw == nil {
		return c.VeryRaw, nil
	}
	return json.Marshal(c)
}

// ---------- Intent ----------

type Intent struct {
	lm           *LocalMatrix
	mxid         id.UserID
	doublePuppet bool
}

func (in *Intent) GetMXID() id.UserID   { return in.mxid }
func (in *Intent) IsDoublePuppet() bool { return in.doublePuppet }

func (in *Intent) SendMessage(ctx context.Context, roomID id.RoomID, eventType event.Type, content *event.Content, extra *bridgev2.MatrixSendExtra) (*mautrix.RespSendEvent, error) {
	ts := nowMS()
	if extra != nil && !extra.Timestamp.IsZero() {
		ts = extra.Timestamp.UnixMilli()
	}
	if msg, ok := content.Parsed.(*event.MessageEventContent); ok && eventType == event.EventMessage {
		msg.AddPerMessageProfileFallback()
	}
	raw, err := marshalContent(content)
	if err != nil {
		return nil, err
	}
	evtID := randomEventID()
	relType, target := relationOf(eventType, raw)
	stored := &StoredEvent{
		EventID: evtID, RoomID: roomID, Sender: in.mxid, Type: eventType.Type,
		Content: raw, TS: ts, RelType: relType, RelTarget: target,
	}
	if _, err = in.lm.store.InsertEvent(ctx, stored); err != nil {
		return nil, err
	}
	in.lm.onNewEvent(ctx, stored)
	return &mautrix.RespSendEvent{EventID: evtID}, nil
}

func (lm *LocalMatrix) onNewEvent(ctx context.Context, e *StoredEvent) {
	if e.Sender == meMXID && (e.Type == event.EventMessage.Type || e.Type == event.EventSticker.Type) {
		// Own message from another device → everything before it is read.
		_ = lm.store.SetMyRead(ctx, e.RoomID, e.TS)
	}
	payload := map[string]any{"room_id": e.RoomID, "event_id": e.EventID, "type": e.Type, "sender": e.Sender, "rel_type": e.RelType}
	if e.RelType == "" && (e.Type == event.EventMessage.Type || e.Type == event.EventSticker.Type) && e.Sender != meMXID {
		if room, err := lm.RoomSummary(ctx, e.RoomID); err == nil && room != nil {
			payload["notify"] = room.MutedUntil < nowMS()
			payload["room_name"] = room.Name
			payload["is_dm"] = room.IsDM
		}
		name, _ := lm.store.GetProfile(ctx, e.Sender)
		if nick := lm.store.RoomNicknames(ctx, e.RoomID)[e.Sender]; nick != "" {
			name = nick
		}
		payload["sender_name"] = name
		payload["preview"] = previewOf(e.Type, e.Content)
	} else if e.Type == event.EventReaction.Type && e.Sender != meMXID {
		// someone reacted to one of my messages: notified like a message ("Ala reacted 😍 to your message")
		if t, _ := lm.store.GetEvent(ctx, e.RelTarget); t != nil && t.Sender == meMXID && !t.Redacted {
			if key := reactionKey(e.Content); key != "" {
				if room, err := lm.RoomSummary(ctx, e.RoomID); err == nil && room != nil {
					payload["notify"] = room.MutedUntil < nowMS()
					payload["room_name"] = room.Name
					payload["is_dm"] = room.IsDM
				}
				name, _ := lm.store.GetProfile(ctx, e.Sender)
				if nick := lm.store.RoomNicknames(ctx, e.RoomID)[e.Sender]; nick != "" {
					name = nick
				}
				payload["sender_name"] = name
				payload["reaction"] = key
				payload["preview"] = "Zareagował(a) " + key + " na Twoją wiadomość"
			}
		}
	}
	lm.hub.Emit("event", payload)
}

func (in *Intent) SendState(ctx context.Context, roomID id.RoomID, eventType event.Type, stateKey string, content *event.Content, ts time.Time) (*mautrix.RespSendEvent, error) {
	if err := in.lm.applyState(ctx, roomID, eventType, stateKey, content); err != nil {
		return nil, err
	}
	in.lm.hub.Emit("room_changed", map[string]any{"room_id": roomID})
	return &mautrix.RespSendEvent{EventID: randomEventID()}, nil
}

func (lm *LocalMatrix) applyState(ctx context.Context, roomID id.RoomID, eventType event.Type, stateKey string, content *event.Content) error {
	if content.Parsed == nil && content.VeryRaw != nil {
		_ = content.ParseRaw(eventType)
	}
	switch eventType {
	case event.StateRoomName:
		if c, ok := content.Parsed.(*event.RoomNameEventContent); ok {
			return lm.store.SetRoomField(ctx, roomID, "name", c.Name)
		}
	case event.StateRoomAvatar:
		if c, ok := content.Parsed.(*event.RoomAvatarEventContent); ok {
			return lm.store.SetRoomField(ctx, roomID, "avatar", string(c.URL))
		}
	case event.StateTopic:
		if c, ok := content.Parsed.(*event.TopicEventContent); ok {
			return lm.store.SetRoomField(ctx, roomID, "topic", c.Topic)
		}
	case event.StateMember:
		if c, ok := content.Parsed.(*event.MemberEventContent); ok {
			return lm.store.SetMember(ctx, roomID, id.UserID(stateKey), c)
		}
	case event.StatePowerLevels:
		if c, ok := content.Parsed.(*event.PowerLevelsEventContent); ok {
			return lm.store.SetPowerLevels(ctx, roomID, c)
		}
	}
	return nil
}

func (in *Intent) MarkRead(ctx context.Context, roomID id.RoomID, eventID id.EventID, ts time.Time) error {
	tsMS := ts.UnixMilli()
	if evt, _ := in.lm.store.GetEvent(ctx, eventID); evt != nil && evt.TS > tsMS {
		tsMS = evt.TS
	}
	if tsMS <= 0 {
		tsMS = nowMS()
	}
	if in.mxid == meMXID {
		if err := in.lm.store.SetMyRead(ctx, roomID, tsMS); err != nil {
			return err
		}
	} else if err := in.lm.store.SetReceipt(ctx, roomID, in.mxid, eventID, tsMS); err != nil {
		return err
	}
	in.lm.hub.Emit("receipt", map[string]any{"room_id": roomID, "user_id": in.mxid, "ts": tsMS})
	return nil
}

func (in *Intent) MarkUnread(ctx context.Context, roomID id.RoomID, unread bool) error {
	err := in.lm.store.SetRoomField(ctx, roomID, "marked_unread", unread)
	in.lm.hub.Emit("room_changed", map[string]any{"room_id": roomID})
	return err
}

func (in *Intent) MarkTyping(ctx context.Context, roomID id.RoomID, typingType bridgev2.TypingType, timeout time.Duration) error {
	in.lm.hub.Emit("typing", map[string]any{"room_id": roomID, "user_id": in.mxid, "typing": timeout > 0, "timeout_ms": timeout.Milliseconds()})
	return nil
}

// ---------- media ----------

func mediaIDFromURI(uri id.ContentURIString) (string, error) {
	parsed, err := uri.Parse()
	if err != nil {
		return "", err
	}
	if parsed.Homeserver != serverName {
		return "", fmt.Errorf("unknown media server %s", parsed.Homeserver)
	}
	return parsed.FileID, nil
}

func (lm *LocalMatrix) mediaPath(ctx context.Context, uri id.ContentURIString) (string, error) {
	mid, err := mediaIDFromURI(uri)
	if err != nil {
		return "", err
	}
	path, _, _, err := lm.store.GetMedia(ctx, mid)
	return path, err
}

func (in *Intent) DownloadMedia(ctx context.Context, uri id.ContentURIString, file *event.EncryptedFileInfo) ([]byte, error) {
	path, err := in.lm.mediaPath(ctx, uri)
	if err != nil {
		return nil, err
	}
	return os.ReadFile(path)
}

func (in *Intent) DownloadMediaToFile(ctx context.Context, uri id.ContentURIString, file *event.EncryptedFileInfo, writable bool, callback func(*os.File) error) error {
	path, err := in.lm.mediaPath(ctx, uri)
	if err != nil {
		return err
	}
	if writable {
		tmp, err := os.CreateTemp("", "mx-dl-*")
		if err != nil {
			return err
		}
		defer os.Remove(tmp.Name())
		defer tmp.Close()
		src, err := os.Open(path)
		if err != nil {
			return err
		}
		_, err = io.Copy(tmp, src)
		src.Close()
		if err != nil {
			return err
		}
		if _, err = tmp.Seek(0, io.SeekStart); err != nil {
			return err
		}
		return callback(tmp)
	}
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	return callback(f)
}

func (lm *LocalMatrix) saveMedia(ctx context.Context, data []byte, fileName, mimeType string) (id.ContentURIString, error) {
	mid := base64.RawURLEncoding.EncodeToString(random.Bytes(18))
	path := filepath.Join(lm.mediaDir, mid)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		return "", err
	}
	if err := lm.store.PutMedia(ctx, mid, path, mimeType, fileName, int64(len(data))); err != nil {
		return "", err
	}
	return id.ContentURIString("mxc://" + serverName + "/" + mid), nil
}

func (in *Intent) UploadMedia(ctx context.Context, roomID id.RoomID, data []byte, fileName, mimeType string) (id.ContentURIString, *event.EncryptedFileInfo, error) {
	uri, err := in.lm.saveMedia(ctx, data, fileName, mimeType)
	return uri, nil, err
}

func (in *Intent) UploadMediaStream(ctx context.Context, roomID id.RoomID, size int64, requireFile bool, cb bridgev2.FileStreamCallback) (id.ContentURIString, *event.EncryptedFileInfo, error) {
	mid := base64.RawURLEncoding.EncodeToString(random.Bytes(18))
	path := filepath.Join(in.lm.mediaDir, mid)
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR|os.O_TRUNC, 0o600)
	if err != nil {
		return "", nil, err
	}
	res, err := cb(f)
	f.Close()
	if err != nil {
		_ = os.Remove(path)
		return "", nil, err
	}
	if res.ReplacementFile != "" {
		_ = os.Remove(path)
		if err = moveFile(res.ReplacementFile, path); err != nil {
			return "", nil, err
		}
	}
	st, err := os.Stat(path)
	if err != nil {
		return "", nil, err
	}
	if err = in.lm.store.PutMedia(ctx, mid, path, res.MimeType, res.FileName, st.Size()); err != nil {
		return "", nil, err
	}
	return id.ContentURIString("mxc://" + serverName + "/" + mid), nil, nil
}

func moveFile(src, dst string) error {
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	if _, err = io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	_ = os.Remove(src)
	return out.Close()
}

// ---------- profile ----------

func (in *Intent) SetDisplayName(ctx context.Context, name string) error {
	err := in.lm.store.SetProfile(ctx, in.mxid, &name, nil)
	in.lm.hub.Emit("profile", map[string]any{"user_id": in.mxid})
	return err
}

func (in *Intent) SetAvatarURL(ctx context.Context, avatarURL id.ContentURIString) error {
	a := string(avatarURL)
	err := in.lm.store.SetProfile(ctx, in.mxid, nil, &a)
	in.lm.hub.Emit("profile", map[string]any{"user_id": in.mxid})
	return err
}

func (in *Intent) SetExtraProfileMeta(ctx context.Context, data any) error { return nil }

func (in *Intent) SetProfile(ctx context.Context, data any) error {
	raw, err := json.Marshal(data)
	if err != nil {
		return err
	}
	var p struct {
		DisplayName *string `json:"displayname"`
		AvatarURL   *string `json:"avatar_url"`
	}
	if err = json.Unmarshal(raw, &p); err != nil {
		return err
	}
	err = in.lm.store.SetProfile(ctx, in.mxid, p.DisplayName, p.AvatarURL)
	in.lm.hub.Emit("profile", map[string]any{"user_id": in.mxid})
	return err
}

// ---------- rooms ----------

func (in *Intent) CreateRoom(ctx context.Context, req *mautrix.ReqCreateRoom) (id.RoomID, error) {
	if t, _ := req.CreationContent["type"].(string); t == "m.space" {
		// Spaces are a Matrix concept we don't show; hand back a dummy ID.
		return id.RoomID("!space-" + base64.RawURLEncoding.EncodeToString(random.Bytes(12)) + ":" + serverName), nil
	}
	roomID := req.BeeperLocalRoomID
	if roomID == "" {
		roomID = req.MeowRoomID
	}
	if roomID == "" {
		roomID = id.RoomID("!" + base64.RawURLEncoding.EncodeToString(random.Bytes(18)) + ":" + serverName)
	}
	ts := req.MeowCreateTS
	if ts == 0 {
		ts = nowMS()
	}
	if err := in.lm.store.CreateRoom(ctx, roomID, req.Name, req.Topic, req.IsDirect, ts); err != nil {
		return "", err
	}
	for _, st := range req.InitialState {
		stateKey := ""
		if st.StateKey != nil {
			stateKey = *st.StateKey
		}
		if err := in.lm.applyState(ctx, roomID, st.Type, stateKey, &st.Content); err != nil {
			in.lm.log.Warn().Err(err).Str("type", st.Type.Type).Msg("Failed to apply initial state")
		}
	}
	members := append([]id.UserID{in.mxid}, req.Invite...)
	members = append(members, req.BeeperInitialMembers...)
	for _, uid := range members {
		if uid == botMXID {
			continue
		}
		if err := in.lm.store.EnsureMember(ctx, roomID, uid, "join"); err != nil {
			return "", err
		}
	}
	in.lm.hub.Emit("room_changed", map[string]any{"room_id": roomID, "created": true})
	return roomID, nil
}

func (in *Intent) DeleteRoom(ctx context.Context, roomID id.RoomID, puppetsOnly bool) error {
	err := in.lm.store.DeleteRoom(ctx, roomID)
	in.lm.hub.Emit("room_deleted", map[string]any{"room_id": roomID})
	return err
}

func (in *Intent) EnsureJoined(ctx context.Context, roomID id.RoomID, params ...bridgev2.EnsureJoinedParams) error {
	if in.mxid == botMXID {
		return nil
	}
	return in.lm.store.EnsureMember(ctx, roomID, in.mxid, "join")
}

func (in *Intent) EnsureInvited(ctx context.Context, roomID id.RoomID, userID id.UserID) error {
	if userID == botMXID {
		return nil
	}
	return in.lm.store.EnsureMember(ctx, roomID, userID, "join")
}

func (in *Intent) TagRoom(ctx context.Context, roomID id.RoomID, tag event.RoomTag, isTagged bool) error {
	if tag == event.RoomTagLowPriority || tag == "m.archived" || tag == "com.beeper.archived" {
		_ = in.lm.store.SetRoomField(ctx, roomID, "archived", isTagged)
		in.lm.hub.Emit("room_changed", map[string]any{"room_id": roomID})
	}
	return nil
}

func (in *Intent) MuteRoom(ctx context.Context, roomID id.RoomID, until time.Time) error {
	var v int64
	if !until.IsZero() && until.After(time.Now()) {
		v = until.UnixMilli()
	}
	err := in.lm.store.SetRoomField(ctx, roomID, "muted_until", v)
	in.lm.hub.Emit("room_changed", map[string]any{"room_id": roomID})
	return err
}

func (in *Intent) GetEvent(ctx context.Context, roomID id.RoomID, eventID id.EventID) (*event.Event, error) {
	e, err := in.lm.store.GetEvent(ctx, eventID)
	if err != nil {
		return nil, err
	} else if e == nil {
		return nil, mautrix.MNotFound
	}
	evt := &event.Event{
		ID: e.EventID, RoomID: e.RoomID, Sender: e.Sender, Type: event.Type{Type: e.Type, Class: event.MessageEventType},
		Timestamp: e.TS, StateKey: e.StateKey,
	}
	if err = json.NewDecoder(bytes.NewReader(e.Content)).Decode(&evt.Content); err != nil {
		return nil, err
	}
	_ = evt.Content.ParseRaw(evt.Type)
	return evt, nil
}
