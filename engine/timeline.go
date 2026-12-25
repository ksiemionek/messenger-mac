package main

import (
	"context"
	"encoding/json"
	"slices"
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
	// set when the latest activity is someone's reaction to one of my messages (the emoji); the
	// preview then reads like the phone app's "Ala reacted 😍 to your message", by LastSender
	LastReaction string `json:"last_reaction,omitempty"`
	Request      bool   `json:"request,omitempty"`
}

const roomQuery = `
SELECT r.room_id, r.name, r.avatar, r.is_dm, r.created_ts, r.my_read_ts, r.marked_unread, r.muted_until, r.archived,
	(SELECT COUNT(*) FROM lm_member m WHERE m.room_id=r.room_id AND m.membership='join'),
	COALESCE((SELECT e.ts FROM lm_event e WHERE e.room_id=r.room_id AND e.rel_type='' AND e.type IN ('m.room.message','m.sticker') ORDER BY e.ts DESC, e.seq DESC LIMIT 1), 0),
	COALESCE((SELECT e.event_id FROM lm_event e WHERE e.room_id=r.room_id AND e.rel_type='' AND e.type IN ('m.room.message','m.sticker') ORDER BY e.ts DESC, e.seq DESC LIMIT 1), ''),
	(SELECT COUNT(*) FROM (SELECT 1 FROM lm_event e WHERE e.room_id=r.room_id AND e.rel_type='' AND e.type IN ('m.room.message','m.sticker')
		AND e.sender<>'@me:local' AND e.redacted=0 AND e.ts>r.my_read_ts LIMIT 100))
	+ (SELECT COUNT(*) FROM (SELECT 1 FROM lm_event e JOIN lm_event t ON t.event_id=e.rel_target WHERE e.room_id=r.room_id
		AND e.type='m.reaction' AND e.sender<>'@me:local' AND e.redacted=0 AND e.ts>r.my_read_ts AND t.sender='@me:local' AND t.redacted=0 LIMIT 100)),
	COALESCE((SELECT p.message_request FROM portal p WHERE p.mxid=r.room_id LIMIT 1), 0),
	COALESCE((SELECT e.event_id FROM lm_event e JOIN lm_event t ON t.event_id=e.rel_target WHERE e.room_id=r.room_id
		AND e.type='m.reaction' AND e.sender<>'@me:local' AND e.redacted=0 AND t.sender='@me:local' AND t.redacted=0
		ORDER BY e.ts DESC LIMIT 1), '')
FROM lm_room r`

func (lm *LocalMatrix) listRooms(ctx context.Context, where string, args ...any) ([]*RoomSummary, error) {
	rows, err := lm.store.db.Query(ctx, roomQuery+" "+where, args...)
	if err != nil {
		return nil, err
	}
	type pending struct {
		r          *RoomSummary
		lastID     id.EventID
		reactionID id.EventID
	}
	var list []pending
	for rows.Next() {
		var r RoomSummary
		var createdTS int64
		var lastID, reactionID string
		err = rows.Scan(&r.RoomID, &r.Name, &r.Avatar, &r.IsDM, &createdTS, &r.MyReadTS, &r.MarkedUnread, &r.MutedUntil, &r.Archived,
			&r.MemberCount, &r.LastTS, &lastID, &r.Unread, &r.Request, &reactionID)
		if err != nil {
			rows.Close()
			return nil, err
		}
		list = append(list, pending{&r, id.EventID(lastID), id.EventID(reactionID)})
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
		// a reaction to one of my messages newer than the last message stands in for it, like on the phone
		if p.reactionID != "" {
			if e, _ := lm.store.GetEvent(ctx, p.reactionID); e != nil && e.TS > r.LastTS {
				if key := reactionKey(e.Content); key != "" {
					r.LastTS = e.TS
					r.LastFromMe = false
					r.LastReaction = key
					r.LastSender, _ = lm.store.GetProfile(ctx, e.Sender)
					if nick := nicks[e.Sender]; nick != "" {
						r.LastSender = nick
					}
					r.LastPreview = "Zareagował(a) " + key + " na Twoją wiadomość"
				}
			}
		}
		out = append(out, r)
	}
	return out, nil
}

// reactionKey is the emoji of a reaction event's content.
func reactionKey(raw json.RawMessage) string {
	var c struct {
		RelatesTo struct {
			Key string `json:"key"`
		} `json:"m.relates_to"`
	}
	_ = json.Unmarshal(raw, &c)
	return c.RelatesTo.Key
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
	if viewOnceViews(raw) > 0 {
		if c.MsgType == event.MsgVideo {
			return "🎥 Jednorazowy film"
		}
		return "📷 Jednorazowe zdjęcie"
	}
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

func isGIF(c *event.MessageEventContent, raw json.RawMessage) bool {
	if c.Info != nil && c.Info.MimeType == "image/gif" {
		return true
	}
	var extra struct {
		Info struct {
			Gif  bool `json:"fi.mau.gif"`
			Loop bool `json:"fi.mau.loop"`
		} `json:"info"`
		Gif bool `json:"fi.mau.gif"`
	}
	_ = json.Unmarshal(raw, &extra)
	return extra.Gif || extra.Info.Gif || extra.Info.Loop
}

func mediaURL(mxc string) string {
	if mxc == "" {
		return ""
	}
	mid, err := mediaIDFromURI(id.ContentURIString(mxc))
	if err != nil {
		return ""
	}
	return "/media/" + mid
}

// ---------- messages ----------

type Media struct {
	URL      string `json:"url"`
	Thumb    string `json:"thumb,omitempty"`
	Mime     string `json:"mime,omitempty"`
	Name     string `json:"name,omitempty"`
	Size     int    `json:"size,omitempty"`
	Width    int    `json:"width,omitempty"`
	Height   int    `json:"height,omitempty"`
	Duration int    `json:"duration_ms,omitempty"`
	GIF      bool   `json:"gif,omitempty"`
}

type ReplyPreview struct {
	EventID    id.EventID `json:"event_id"`
	SenderName string     `json:"sender_name"`
	FromMe     bool       `json:"from_me"`
	Preview    string     `json:"preview"`
	Deleted    bool       `json:"deleted"`
}

type Reaction struct {
	Key       string     `json:"key"`
	Count     int        `json:"count"`
	Senders   []string   `json:"senders"`
	Mine      bool       `json:"mine"`
	MyEventID id.EventID `json:"my_event_id,omitempty"`
	// who reacted, in the same order as Senders
	Users []ReactionUser `json:"users,omitempty"`
}

type ReactionUser struct {
	ID     id.UserID `json:"id"`
	Name   string    `json:"name"`
	Avatar string    `json:"avatar"`
	Mine   bool      `json:"mine"`
}

type LinkPreview struct {
	URL         string `json:"url"`
	Title       string `json:"title,omitempty"`
	Description string `json:"description,omitempty"`
	Image       string `json:"image,omitempty"`
}

const pinEventType = "local.pin"

type Message struct {
	EventID      id.EventID     `json:"event_id"`
	Seq          int64          `json:"seq"`
	TS           int64          `json:"ts"`
	Sender       id.UserID      `json:"sender"`
	SenderName   string         `json:"sender_name"`
	SenderAvatar string         `json:"sender_avatar"`
	FromMe       bool           `json:"from_me"`
	Kind         string         `json:"kind"`
	Body         string         `json:"body"`
	Media        *Media         `json:"media,omitempty"`
	ViewOnce     *ViewOnce      `json:"view_once,omitempty"`
	Location     string         `json:"location,omitempty"`
	ReplyTo      *ReplyPreview  `json:"reply_to,omitempty"`
	Reactions    []*Reaction    `json:"reactions,omitempty"`
	Links        []*LinkPreview `json:"links,omitempty"`
	Edited       bool           `json:"edited"`
	Deleted      bool           `json:"deleted"`
	Status       string         `json:"status"`
	Error        string         `json:"error,omitempty"`
}

type msgContent struct {
	event.MessageEventContent
	BeeperLinkPreviews []struct {
		MatchedURL   string `json:"matched_url"`
		CanonicalURL string `json:"og:url"`
		Title        string `json:"og:title"`
		Description  string `json:"og:description"`
		ImageURL     string `json:"og:image"`
	} `json:"com.beeper.linkpreviews"`
}

type profileCache struct {
	lm    *LocalMatrix
	names map[id.UserID][2]string
	nicks map[id.UserID]string
}

func (lm *LocalMatrix) newProfileCache(ctx context.Context, roomID id.RoomID) *profileCache {
	return &profileCache{lm: lm, names: make(map[id.UserID][2]string), nicks: lm.store.RoomNicknames(ctx, roomID)}
}

func (pc *profileCache) get(ctx context.Context, uid id.UserID) (string, string) {
	if v, ok := pc.names[uid]; ok {
		return v[0], v[1]
	}
	n, a := pc.lm.store.GetProfile(ctx, uid)
	if nick := pc.nicks[uid]; nick != "" && uid != meMXID {
		n = nick
	}
	if uid == meMXID && n == "" {
		n = "Ty"
	}
	pc.names[uid] = [2]string{n, mediaURL(a)}
	return pc.names[uid][0], pc.names[uid][1]
}

func (lm *LocalMatrix) Messages(ctx context.Context, roomID id.RoomID, beforeTS, beforeSeq int64, limit int) ([]*Message, error) {
	if beforeTS <= 0 {
		beforeTS = 1 << 62
		beforeSeq = 1 << 62
	}
	evts, err := lm.store.TimelineEvents(ctx, roomID, beforeTS, beforeSeq, limit)
	if err != nil {
		return nil, err
	}
	return lm.cookAll(ctx, roomID, evts)
}

// MessagesAfter returns up to limit messages after a point, oldest → newest.
func (lm *LocalMatrix) MessagesAfter(ctx context.Context, roomID id.RoomID, afterTS, afterSeq int64, limit int) ([]*Message, error) {
	evts, err := lm.store.TimelineEventsAfter(ctx, roomID, afterTS, afterSeq, limit)
	if err != nil {
		return nil, err
	}
	slices.Reverse(evts)
	return lm.cookAll(ctx, roomID, evts)
}

// cookAll turns events given newest first into messages oldest → newest.
func (lm *LocalMatrix) cookAll(ctx context.Context, roomID id.RoomID, evts []*StoredEvent) ([]*Message, error) {
	ids := make([]id.EventID, len(evts))
	for i, e := range evts {
		ids[i] = e.EventID
	}
	related, err := lm.store.RelatedEvents(ctx, ids)
	if err != nil {
		return nil, err
	}
	byTarget := make(map[id.EventID][]*StoredEvent)
	for _, r := range related {
		byTarget[r.RelTarget] = append(byTarget[r.RelTarget], r)
	}
	pc := lm.newProfileCache(ctx, roomID)
	out := make([]*Message, 0, len(evts))
	// return oldest → newest
	for i := len(evts) - 1; i >= 0; i-- {
		out = append(out, lm.cook(ctx, evts[i], byTarget[evts[i].EventID], pc))
	}
	return out, nil
}

func (lm *LocalMatrix) Message(ctx context.Context, eventID id.EventID) (*Message, error) {
	e, err := lm.store.GetEvent(ctx, eventID)
	if err != nil || e == nil {
		return nil, err
	}
	for i := 0; i < 3 && e.RelType != "" && e.RelTarget != ""; i++ {
		if e, err = lm.store.GetEvent(ctx, e.RelTarget); err != nil || e == nil {
			return nil, err
		}
	}
	related, err := lm.store.RelatedEvents(ctx, []id.EventID{e.EventID})
	if err != nil {
		return nil, err
	}
	return lm.cook(ctx, e, related, lm.newProfileCache(ctx, e.RoomID)), nil
}

func (lm *LocalMatrix) cook(ctx context.Context, e *StoredEvent, related []*StoredEvent, pc *profileCache) *Message {
	m := &Message{
		EventID: e.EventID, Seq: e.Seq, TS: e.TS, Sender: e.Sender, FromMe: e.Sender == meMXID,
		Status: e.Status, Error: e.StatusMsg,
	}
	m.SenderName, m.SenderAvatar = pc.get(ctx, e.Sender)
	if e.Type == pinEventType {
		var c struct {
			Body string `json:"body"`
		}
		_ = json.Unmarshal(e.Content, &c)
		m.Kind, m.Body = "pin", c.Body
		return m
	}
	if e.Redacted {
		m.Deleted = true
		m.Kind = "deleted"
		return m
	}
	content := e.Content
	// a message that first arrived undecryptable is replaced by its real content once it decrypts;
	// that replacement isn't an edit by the sender
	var placeholder struct {
		Undecryptable bool `json:"fi.mau.meta.undecryptable"`
	}
	_ = json.Unmarshal(e.Content, &placeholder)
	reactions := make(map[string]*Reaction)
	var order []string
	for _, r := range related {
		switch r.RelType {
		case "m.replace":
			if r.Sender != e.Sender {
				continue
			}
			var c struct {
				NewContent json.RawMessage `json:"m.new_content"`
			}
			if json.Unmarshal(r.Content, &c) == nil && c.NewContent != nil {
				if placeholder.Undecryptable {
					// the first replacement only reveals the message; any later one is a real edit
					placeholder.Undecryptable = false
				} else {
					m.Edited = true
				}
				content = c.NewContent
			}
		case "m.annotation":
			var c event.ReactionEventContent
			if json.Unmarshal(r.Content, &c) != nil {
				continue
			}
			key := c.RelatesTo.Key
			re, ok := reactions[key]
			if !ok {
				re = &Reaction{Key: key}
				reactions[key] = re
				order = append(order, key)
			}
			re.Count++
			name, avatar := pc.get(ctx, r.Sender)
			re.Senders = append(re.Senders, name)
			re.Users = append(re.Users, ReactionUser{ID: r.Sender, Name: name, Avatar: avatar, Mine: r.Sender == meMXID})
			if r.Sender == meMXID {
				re.Mine = true
				re.MyEventID = r.EventID
			}
		}
	}
	for _, k := range order {
		m.Reactions = append(m.Reactions, reactions[k])
	}

	var c msgContent
	_ = json.Unmarshal(content, &c)
	// m.new_content doesn't carry the reply relation; take it from the original
	var orig event.MessageEventContent
	_ = json.Unmarshal(e.Content, &orig)
	if orig.RelatesTo != nil && orig.RelatesTo.InReplyTo != nil {
		m.ReplyTo = lm.replyPreview(ctx, orig.RelatesTo.InReplyTo.EventID, pc)
	}
	body := c.Body
	if m.ReplyTo != nil {
		body = stripReplyFallback(body)
	}
	m.Body = body
	if e.Type == event.EventSticker.Type {
		m.Kind = "sticker"
		m.Media = mediaOf(&c.MessageEventContent, content)
		m.Body = ""
		return m
	}
	switch c.MsgType {
	case event.MsgImage, event.MsgVideo, event.MsgAudio, event.MsgFile:
		m.Kind = strings.TrimPrefix(string(c.MsgType), "m.")
		m.Media = mediaOf(&c.MessageEventContent, content)
		// Body is the filename unless there's a separate caption
		if c.FileName != "" && c.FileName != c.Body {
			m.Body = c.Body
		} else {
			m.Body = ""
		}
		lm.limitViews(ctx, m, content)
	case event.MsgLocation:
		m.Kind = "location"
		m.Location = c.GeoURI
	case event.MsgNotice:
		m.Kind = "notice"
	case event.MsgEmote:
		m.Kind = "emote"
	default:
		m.Kind = "text"
	}
	for _, lp := range c.BeeperLinkPreviews {
		u := lp.CanonicalURL
		if u == "" {
			u = lp.MatchedURL
		}
		m.Links = append(m.Links, &LinkPreview{URL: u, Title: lp.Title, Description: lp.Description, Image: mediaURL(lp.ImageURL)})
	}
	return m
}

func mediaOf(c *event.MessageEventContent, raw json.RawMessage) *Media {
	uri := c.URL
	if uri == "" && c.File != nil {
		uri = c.File.URL
	}
	md := &Media{URL: mediaURL(string(uri)), Name: c.FileName, GIF: isGIF(c, raw)}
	if md.Name == "" {
		md.Name = c.Body
	}
	if c.Info != nil {
		md.Mime = c.Info.MimeType
		md.Size = c.Info.Size
		md.Width = c.Info.Width
		md.Height = c.Info.Height
		md.Duration = c.Info.Duration
		if c.Info.ThumbnailURL != "" {
			md.Thumb = mediaURL(string(c.Info.ThumbnailURL))
		}
	}
	return md
}

func (lm *LocalMatrix) replyPreview(ctx context.Context, target id.EventID, pc *profileCache) *ReplyPreview {
	t, err := lm.store.GetEvent(ctx, target)
	if err != nil || t == nil {
		return &ReplyPreview{EventID: target, Preview: "Oryginalna wiadomość niedostępna"}
	}
	rp := &ReplyPreview{EventID: target, FromMe: t.Sender == meMXID}
	rp.SenderName, _ = pc.get(ctx, t.Sender)
	if t.Redacted {
		rp.Deleted = true
		rp.Preview = "Wiadomość została usunięta"
	} else {
		rp.Preview = lm.latestPreview(ctx, t)
	}
	return rp
}
