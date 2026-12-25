package main

import (
	"cmp"
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/id"

	"go.mau.fi/mautrix-meta/pkg/connector"
	"go.mau.fi/mautrix-meta/pkg/messagix/graphql"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/mautrix-meta/pkg/metaid"
)

// Per-thread Messenger customisation (theme, quick-reaction emoji, nicknames), synced with Facebook.

const threadSchema = `
CREATE TABLE IF NOT EXISTS lm_thread (
	thread_key   TEXT PRIMARY KEY,
	theme_fbid   INTEGER NOT NULL DEFAULT 0,
	custom_emoji TEXT NOT NULL DEFAULT '',
	bubble_color INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS lm_theme (
	fbid           INTEGER PRIMARY KEY,
	name           TEXT NOT NULL DEFAULT '',
	fallback_color INTEGER NOT NULL DEFAULT 0,
	icon_url       TEXT NOT NULL DEFAULT '',
	background_url TEXT NOT NULL DEFAULT '',
	deprecated     INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS lm_theme_gradient (
	fbid  INTEGER NOT NULL,
	idx   INTEGER NOT NULL,
	color INTEGER NOT NULL,
	PRIMARY KEY (fbid, idx)
);
CREATE TABLE IF NOT EXISTS lm_theme_color (
	fbid  INTEGER NOT NULL,
	type  INTEGER NOT NULL,
	idx   INTEGER NOT NULL,
	color INTEGER NOT NULL,
	PRIMARY KEY (fbid, type, idx)
);
CREATE TABLE IF NOT EXISTS lm_pinned (
	thread_key TEXT NOT NULL,
	message_id TEXT NOT NULL,
	pinned_ts  INTEGER NOT NULL DEFAULT 0,
	PRIMARY KEY (thread_key, message_id)
);
CREATE TABLE IF NOT EXISTS lm_nickname (
	thread_key TEXT NOT NULL,
	contact_id TEXT NOT NULL,
	nickname   TEXT NOT NULL,
	PRIMARY KEY (thread_key, contact_id)
);
`

type ThemeInfo struct {
	FBID    string      `json:"fbid"`
	Name    string      `json:"name"`
	Colors  []string    `json:"colors"`
	Builtin bool        `json:"builtin"`
	IconURL string      `json:"icon_url,omitempty"`
	Light   *ThemeStyle `json:"light,omitempty"`
	Dark    *ThemeStyle `json:"dark,omitempty"`
	AltIDs  []string    `json:"-"`
}

// Classic Messenger colour themes. Their IDs are stable and accepted by the theme task.
var builtinThemes = []ThemeInfo{
	{FBID: "196241301102133", Name: "Klasyczny", Colors: []string{"#0084FF"}},
	{FBID: "169463077092846", Name: "Gorący róż", Colors: []string{"#FF5CA1"}},
	{FBID: "2442142322678320", Name: "Błękit", Colors: []string{"#0EDCDE"}},
	{FBID: "234137870477637", Name: "Fiolet", Colors: []string{"#7646FF"}},
	{FBID: "980963458735625", Name: "Koral", Colors: []string{"#FF7E80"}},
	{FBID: "175615189761153", Name: "Pomarańcz", Colors: []string{"#FF7E29"}},
	{FBID: "2136751179887052", Name: "Zieleń", Colors: []string{"#13CF13"}},
	{FBID: "2058653964378557", Name: "Lawenda", Colors: []string{"#D696BB"}},
	{FBID: "2129984390566328", Name: "Czerwień", Colors: []string{"#FA3C4C"}},
	{FBID: "174636906462322", Name: "Żółty", Colors: []string{"#FFC300"}},
	{FBID: "1928399724138152", Name: "Morski", Colors: []string{"#44BEC7"}},
	{FBID: "417639218648241", Name: "Aqua", Colors: []string{"#19C9FF", "#0084FF"}},
	{FBID: "930060997172551", Name: "Mango", Colors: []string{"#FFDC2D", "#FF6F07"}},
	{FBID: "164535220883264", Name: "Jagoda", Colors: []string{"#5E007E", "#FF2E19"}},
	{FBID: "370940413392601", Name: "Cytrus", Colors: []string{"#FFD200", "#6EDF00"}},
	{FBID: "205488546921017", Name: "Cukierek", Colors: []string{"#FF3A8D", "#FFBE8D"}},
}

func argbHex(c int64) string {
	return fmt.Sprintf("#%06X", c&0xFFFFFF)
}

func (s *Store) InitThreads(ctx context.Context) error {
	if _, err := s.db.Exec(ctx, threadSchema); err != nil {
		return err
	}
	// added later; ignore "duplicate column" on existing databases
	_, _ = s.db.Exec(ctx, "ALTER TABLE lm_theme ADD COLUMN sort_idx INTEGER NOT NULL DEFAULT 1000000")
	_, _ = s.db.Exec(ctx, "ALTER TABLE lm_theme ADD COLUMN raw TEXT NOT NULL DEFAULT ''")
	_, _ = s.db.Exec(ctx, "ALTER TABLE lm_thread ADD COLUMN sync_group INTEGER NOT NULL DEFAULT 0")
	return nil
}

func init() {
	graphql.GraphQLDocs["MWPThreadThemeQuery_AllThemesQuery"] = graphql.GraphQLDoc{
		DocID:        "24474714052117636",
		FriendlyName: "MWPThreadThemeQuery_AllThemesQuery",
	}
}

// fetchThemeCatalog downloads the list of themes Messenger offers in its theme picker.
func (e *Engine) fetchThemeCatalog(ctx context.Context) error {
	ul := e.login(ctx)
	if ul == nil {
		return errors.New("not logged in")
	}
	mc, ok := ul.Client.(*connector.MetaClient)
	if !ok || mc.Client == nil {
		return errors.New("not connected")
	}
	_, data, err := mc.Client.GetHTTP().MakeGraphQLRequest(ctx, "MWPThreadThemeQuery_AllThemesQuery", map[string]any{"version": "default"})
	if err != nil {
		return err
	}
	if i := strings.IndexByte(string(data), '{'); i > 0 {
		data = data[i:]
	}
	var rawResp struct {
		Data struct {
			Themes []json.RawMessage `json:"messenger_thread_themes"`
		} `json:"data"`
	}
	_ = json.Unmarshal(data, &rawResp)
	var resp struct {
		Data struct {
			Themes []struct {
				ID                 json.Number `json:"id"`
				AccessibilityLabel string      `json:"accessibility_label"`
				GradientColors     []string    `json:"gradient_colors"`
				FallbackColor      string      `json:"fallback_color"`
				BackgroundAsset    *struct {
					Image struct {
						URI string `json:"uri"`
					} `json:"image"`
				} `json:"background_asset"`
				IconAsset *struct {
					Image struct {
						URI string `json:"uri"`
					} `json:"image"`
				} `json:"icon_asset"`
			} `json:"messenger_thread_themes"`
		} `json:"data"`
	}
	if err = json.Unmarshal(data, &resp); err != nil {
		e.log.Debug().Str("body", truncate(string(data), 2000)).Msg("Unexpected theme catalog response")
		return fmt.Errorf("parse themes: %w", err)
	}
	if len(resp.Data.Themes) == 0 {
		e.log.Debug().Str("body", truncate(string(data), 2000)).Msg("Empty theme catalog response")
		return errors.New("no themes returned")
	}
	for i, t := range resp.Data.Themes {
		fbid, err := t.ID.Int64()
		if err != nil || fbid == 0 {
			continue
		}
		var colors []int64
		for _, c := range t.GradientColors {
			if v, ok := parseHexColor(c); ok {
				colors = append(colors, v)
			}
		}
		fallback, _ := parseHexColor(t.FallbackColor)
		if fallback == 0 && len(colors) > 0 {
			fallback = colors[0]
		}
		icon := ""
		if t.IconAsset != nil {
			icon = t.IconAsset.Image.URI
		}
		bg := ""
		if t.BackgroundAsset != nil {
			bg = t.BackgroundAsset.Image.URI
		}
		_, _ = e.store.db.Exec(ctx, `INSERT INTO lm_theme (fbid, name, fallback_color, icon_url, background_url, deprecated, sort_idx) VALUES ($1, $2, $3, $4, $5, 0, $6)
			ON CONFLICT (fbid) DO UPDATE SET name=excluded.name, fallback_color=excluded.fallback_color, icon_url=excluded.icon_url,
				background_url=excluded.background_url, deprecated=0, sort_idx=excluded.sort_idx`,
			fbid, t.AccessibilityLabel, fallback, icon, bg, i)
		if i < len(rawResp.Data.Themes) {
			_, _ = e.store.db.Exec(ctx, "UPDATE lm_theme SET raw=$1 WHERE fbid=$2", string(rawResp.Data.Themes[i]), fbid)
		}
		if len(colors) > 0 {
			_, _ = e.store.db.Exec(ctx, "DELETE FROM lm_theme_gradient WHERE fbid=$1", fbid)
			for j, c := range colors {
				_, _ = e.store.db.Exec(ctx, "INSERT INTO lm_theme_gradient (fbid, idx, color) VALUES ($1, $2, $3)", fbid, j, c)
			}
		}
	}
	e.store.KVSet(ctx, "theme_catalog_ts", strconv.FormatInt(time.Now().Unix(), 10))
	e.log.Info().Int("count", len(resp.Data.Themes)).Msg("Fetched Messenger theme catalog")
	e.lm.hub.Emit("themes_changed", map[string]any{})
	return nil
}

func (e *Engine) ensureThemeCatalog(ctx context.Context) {
	ts, _ := strconv.ParseInt(e.store.KVGet(ctx, "theme_catalog_ts"), 10, 64)
	if time.Since(time.Unix(ts, 0)) < 24*time.Hour {
		return
	}
	if !e.themeFetch.TryLock() {
		return
	}
	defer e.themeFetch.Unlock()
	if err := e.fetchThemeCatalog(ctx); err != nil {
		e.log.Warn().Err(err).Msg("Failed to fetch theme catalog")
	}
}

func parseHexColor(s string) (int64, bool) {
	s = strings.TrimPrefix(strings.TrimSpace(s), "#")
	if s == "" {
		return 0, false
	}
	v, err := strconv.ParseUint(s, 16, 64)
	if err != nil {
		return 0, false
	}
	return int64(v & 0xFFFFFF), true
}

func truncate(s string, n int) string {
	if len(s) > n {
		return s[:n]
	}
	return s
}

// ---------- incoming LightSpeed tables ----------

func (e *Engine) onTable(ctx context.Context, login *bridgev2.UserLogin, tbl *table.LSTable) {
	changed := map[string]struct{}{}
	db := e.store.db
	setThread := func(key int64, theme int64, emoji string, bubble int64, full bool) {
		k := strconv.FormatInt(key, 10)
		if full {
			_, _ = db.Exec(ctx, `INSERT INTO lm_thread (thread_key, theme_fbid, custom_emoji, bubble_color) VALUES ($1, $2, $3, $4)
				ON CONFLICT (thread_key) DO UPDATE SET theme_fbid=excluded.theme_fbid, custom_emoji=excluded.custom_emoji, bubble_color=excluded.bubble_color`,
				k, theme, emoji, bubble)
		} else {
			_, _ = db.Exec(ctx, `INSERT INTO lm_thread (thread_key, theme_fbid) VALUES ($1, $2)
				ON CONFLICT (thread_key) DO UPDATE SET theme_fbid=excluded.theme_fbid`, k, theme)
		}
		changed[k] = struct{}{}
	}
	for _, t := range tbl.LSDeleteThenInsertThread {
		setThread(t.ThreadKey, t.ThemeFbid, t.CustomEmoji, t.OutgoingBubbleColor, true)
	}
	for _, t := range tbl.LSUpdateOrInsertThread {
		setThread(t.ThreadKey, t.ThemeFbid, t.CustomEmoji, t.OutgoingBubbleColor, t.ThemeFbid != 0 || t.CustomEmoji != "")
	}
	setSyncGroup := func(key, group int64) {
		if group != 0 {
			_, _ = db.Exec(ctx, "UPDATE lm_thread SET sync_group=$2 WHERE thread_key=$1", strconv.FormatInt(key, 10), group)
		}
	}
	for _, t := range tbl.LSDeleteThenInsertThread {
		setSyncGroup(t.ThreadKey, t.SyncGroup)
	}
	for _, t := range tbl.LSUpdateOrInsertThread {
		setSyncGroup(t.ThreadKey, t.SyncGroup)
	}
	for _, t := range tbl.LSUpdateThreadTheme {
		e.log.Debug().Int64("thread", t.ThreadKey).Int64("u1", t.Unknown1).Int64("u2", t.Unknown2).Any("unrec", t.Unrecognized).Msg("Thread theme update")
		if t.Unknown1 > 1000 {
			setThread(t.ThreadKey, t.Unknown1, "", 0, false)
		}
	}
	for _, th := range tbl.LSUpsertTheme {
		_, _ = db.Exec(ctx, `INSERT INTO lm_theme (fbid, name, fallback_color, icon_url, background_url, deprecated) VALUES ($1, $2, $3, $4, $5, $6)
			ON CONFLICT (fbid) DO UPDATE SET name=excluded.name, fallback_color=excluded.fallback_color, icon_url=excluded.icon_url,
				background_url=excluded.background_url, deprecated=excluded.deprecated`,
			th.Fbid, th.AccessibilityLabel, th.FallbackColor, th.IconUrl, th.BackgroundUrl, th.IsDeprecated)
		if raw, err := json.Marshal(map[string]any{"ls": th}); err == nil {
			_, _ = db.Exec(ctx, "UPDATE lm_theme SET raw=$1 WHERE fbid=$2 AND (raw='' OR raw LIKE '{\"ls\":%')", string(raw), th.Fbid)
		}
	}
	for _, g := range tbl.LSUpsertGradientColor {
		_, _ = db.Exec(ctx, `INSERT INTO lm_theme_color (fbid, type, idx, color) VALUES ($1, $2, $3, $4)
			ON CONFLICT (fbid, type, idx) DO UPDATE SET color=excluded.color`, g.ThemeFbid, g.Type, g.GradientIndex, g.Color)
	}
	if len(tbl.LSUpsertTheme) > 0 || len(tbl.LSUpsertGradientColor) > 0 {
		e.log.Debug().Int("themes", len(tbl.LSUpsertTheme)).Int("gradients", len(tbl.LSUpsertGradientColor)).Msg("Received theme definitions")
		e.lm.hub.Emit("themes_changed", map[string]any{})
	}
	for _, p := range tbl.LSAddParticipantIdToGroupThread {
		k := strconv.FormatInt(p.ThreadKey, 10)
		c := strconv.FormatInt(p.ContactId, 10)
		if p.Nickname != "" {
			_, _ = db.Exec(ctx, `INSERT INTO lm_nickname (thread_key, contact_id, nickname) VALUES ($1, $2, $3)
				ON CONFLICT (thread_key, contact_id) DO UPDATE SET nickname=excluded.nickname`, k, c, p.Nickname)
		} else {
			_, _ = db.Exec(ctx, `DELETE FROM lm_nickname WHERE thread_key=$1 AND contact_id=$2`, k, c)
		}
		changed[k] = struct{}{}
	}
	// pinned messages: a clear for the thread, then one row per message still pinned. What changed is
	// shown in the chat ("Przypięto wiadomość."), except when the whole list is re-read from the page.
	pinsBefore := map[string]map[string]bool{}
	if ctx.Value(ctxPinResync) == nil {
		note := func(key int64) {
			k := strconv.FormatInt(key, 10)
			if _, ok := pinsBefore[k]; !ok {
				pinsBefore[k] = e.pinnedIDs(ctx, k)
			}
		}
		for _, c := range tbl.LSClearPinnedMessages {
			note(c.ThreadKey)
		}
		for _, p := range tbl.LSSetOrUnsetPinnedMessage {
			note(p.ThreadKey)
		}
		for _, p := range tbl.LSSetPinnedMessage {
			note(p.ThreadKey)
		}
	}
	for _, c := range tbl.LSClearPinnedMessages {
		k := strconv.FormatInt(c.ThreadKey, 10)
		_, _ = db.Exec(ctx, "DELETE FROM lm_pinned WHERE thread_key=$1", k)
		changed[k] = struct{}{}
	}
	for _, p := range tbl.LSSetOrUnsetPinnedMessage {
		k := strconv.FormatInt(p.ThreadKey, 10)
		e.log.Debug().Str("thread", k).Str("message_id", p.MessageId).Int64("pinned_ts", p.PinnedTimestampMs).
			Int64("pinned", p.IsPinned).Any("rest", p.Unrecognized).Msg("Pinned message set/unset")
		if p.IsPinned != 0 {
			_, _ = db.Exec(ctx, `INSERT INTO lm_pinned (thread_key, message_id, pinned_ts) VALUES ($1, $2, $3)
				ON CONFLICT (thread_key, message_id) DO UPDATE SET pinned_ts=excluded.pinned_ts`, k, p.MessageId, p.PinnedTimestampMs)
		} else {
			_, _ = db.Exec(ctx, "DELETE FROM lm_pinned WHERE thread_key=$1 AND message_id=$2", k, p.MessageId)
		}
		changed[k] = struct{}{}
	}
	for _, p := range tbl.LSSetPinnedMessage {
		k := strconv.FormatInt(p.ThreadKey, 10)
		e.log.Debug().Str("thread", k).Str("message_id", p.MessageId).Int64("pinned_ts", p.PinnedTimestampMs).Msg("Pinned message update")
		if p.PinnedTimestampMs > 0 {
			_, _ = db.Exec(ctx, `INSERT INTO lm_pinned (thread_key, message_id, pinned_ts) VALUES ($1, $2, $3)
				ON CONFLICT (thread_key, message_id) DO UPDATE SET pinned_ts=excluded.pinned_ts`, k, p.MessageId, p.PinnedTimestampMs)
		} else {
			_, _ = db.Exec(ctx, "DELETE FROM lm_pinned WHERE thread_key=$1 AND message_id=$2", k, p.MessageId)
		}
		changed[k] = struct{}{}
	}
	for k, before := range pinsBefore {
		after := e.pinnedIDs(ctx, k)
		for id := range after {
			if !before[id] {
				e.pinNotice(ctx, k, id, true)
			}
		}
		for id := range before {
			if !after[id] {
				e.pinNotice(ctx, k, id, false)
			}
		}
	}
	if len(tbl.LSDeleteThenInsertThread) > 0 {
		e.store.KVSet(ctx, "thread_props_synced", "2")
	}
	for k := range changed {
		for _, room := range e.roomsForThreadKey(ctx, k) {
			e.lm.hub.Emit("room_settings", map[string]any{"room_id": room})
		}
	}
}

func (e *Engine) roomsForThreadKey(ctx context.Context, key string) []id.RoomID {
	rows, err := e.store.db.Query(ctx, `SELECT mxid FROM portal WHERE mxid IS NOT NULL AND mxid<>'' AND
		(id=$1 OR CAST(json_extract(metadata, '$.fb_thread_key') AS TEXT)=$2)`, key, key)
	if err != nil {
		return nil
	}
	defer rows.Close()
	var out []id.RoomID
	for rows.Next() {
		var r string
		if rows.Scan(&r) == nil {
			out = append(out, id.RoomID(r))
		}
	}
	return out
}

// ---------- room settings ----------

type threadRef struct {
	portal    *bridgev2.Portal
	key       int64
	syncGroup int64
	client    *connector.MetaClient
}

func (e *Engine) threadFor(ctx context.Context, roomID id.RoomID) (*threadRef, error) {
	portal, err := e.br.GetPortalByMXID(ctx, roomID)
	if err != nil || portal == nil {
		return nil, errors.New("chat not found")
	}
	ref := &threadRef{portal: portal, key: metaid.ParseFBPortalID(portal.ID), syncGroup: 1}
	if meta, ok := portal.Metadata.(*metaid.PortalMetadata); ok && meta.ThreadType.IsWhatsApp() && meta.FBThreadKey != 0 {
		ref.key = meta.FBThreadKey
		ref.syncGroup = 95
	} else {
		// changes sent to the wrong sync group are turned down (encrypted groups aren't in the usual one)
		var group int64
		_ = e.store.db.QueryRow(ctx, "SELECT sync_group FROM lm_thread WHERE thread_key=$1", strconv.FormatInt(ref.key, 10)).Scan(&group)
		if group != 0 {
			ref.syncGroup = group
		}
	}
	if ul := e.login(ctx); ul != nil {
		ref.client, _ = ul.Client.(*connector.MetaClient)
	}
	return ref, nil
}

type Nickname struct {
	UserID   string `json:"user_id"`
	Nickname string `json:"nickname"`
}

type RoomSettings struct {
	ThemeFBID   string     `json:"theme_fbid"`
	Theme       *ThemeInfo `json:"theme,omitempty"`
	CustomEmoji string     `json:"custom_emoji"`
	BubbleColor string     `json:"bubble_color,omitempty"`
	Nicknames   []Nickname `json:"nicknames"`
	Pinned      []*Message `json:"pinned"`
	CanRename   bool       `json:"can_rename"`
	Encrypted   bool       `json:"encrypted"`
	ProfileURL  string     `json:"profile_url,omitempty"`
	ThreadURL   string     `json:"thread_url,omitempty"`
	// chat management
	IsDM             bool     `json:"is_dm"`
	DMUserID         string   `json:"dm_user_id,omitempty"`
	Blocked          bool     `json:"blocked"`
	MessageRequest   bool     `json:"message_request"`
	DisappearSeconds int64    `json:"disappear_seconds"`
	IsAdmin          bool     `json:"is_admin"`
	Admins           []string `json:"admins"`
	AdminsKnown      bool     `json:"admins_known"`
	CanChangePhoto   bool     `json:"can_change_photo"`
	CanDeleteForMe   bool     `json:"can_delete_for_me"`
	Left             bool     `json:"left"`
}

func (e *Engine) roomSettings(ctx context.Context, roomID id.RoomID) (*RoomSettings, error) {
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		return nil, err
	}
	key := strconv.FormatInt(ref.key, 10)
	out := &RoomSettings{Nicknames: []Nickname{}}
	var theme, bubble int64
	_ = e.store.db.QueryRow(ctx, "SELECT theme_fbid, custom_emoji, bubble_color FROM lm_thread WHERE thread_key=$1", key).
		Scan(&theme, &out.CustomEmoji, &bubble)
	if theme != 0 {
		out.ThemeFBID = strconv.FormatInt(theme, 10)
		out.Theme = e.themeByID(ctx, theme)
	}
	if bubble != 0 {
		out.BubbleColor = argbHex(bubble)
	}
	myID := ""
	if ul := e.login(ctx); ul != nil {
		myID = string(ul.ID)
	}
	rows, err := e.store.db.Query(ctx, "SELECT contact_id, nickname FROM lm_nickname WHERE thread_key=$1", key)
	if err == nil {
		for rows.Next() {
			var c, n string
			if rows.Scan(&c, &n) == nil {
				uid := ghostMXIDString(c)
				if c == myID {
					uid = string(meMXID)
				}
				out.Nicknames = append(out.Nicknames, Nickname{uid, n})
			}
		}
		rows.Close()
	}
	out.Pinned = e.pinnedMessages(ctx, key)
	meta, _ := ref.portal.Metadata.(*metaid.PortalMetadata)
	if meta != nil {
		out.Encrypted = meta.ThreadType.IsWhatsApp()
	}
	isDM := ref.portal.OtherUserID != ""
	out.CanRename = !isDM
	if isDM {
		out.ProfileURL = "https://www.facebook.com/" + string(ref.portal.OtherUserID)
	}
	out.ThreadURL = "https://www.facebook.com/messages/t/" + key
	if out.Encrypted {
		out.ThreadURL = "https://www.facebook.com/messages/e2ee/t/" + string(ref.portal.ID)
	}
	e.fillManageSettings(ctx, ref, out)
	return out, nil
}

func ghostMXIDString(contactID string) string {
	return "@fb_" + contactID + ":" + serverName
}

func (e *Engine) themeByID(ctx context.Context, fbid int64) *ThemeInfo {
	s := strconv.FormatInt(fbid, 10)
	for _, t := range e.themes(ctx, true) {
		if t.FBID == s || slices.Contains(t.AltIDs, s) {
			t := t
			return &t
		}
	}
	return nil
}

func (e *Engine) allThemes(ctx context.Context) []ThemeInfo { return e.themes(ctx, false) }

func (e *Engine) themes(ctx context.Context, includeHidden bool) []ThemeInfo {
	out := make([]ThemeInfo, 0, len(builtinThemes)+64)
	idx := map[string]int{}
	hasCatalog := e.store.KVGet(ctx, "theme_catalog_ts") != ""
	if !hasCatalog || includeHidden {
		for _, t := range builtinThemes {
			t.Builtin = true
			t.Light = &ThemeStyle{Outgoing: t.Colors}
			idx[t.FBID] = len(out)
			out = append(out, t)
		}
	}
	grads := map[int64][]string{}
	if rows, err := e.store.db.Query(ctx, "SELECT fbid, color FROM lm_theme_gradient ORDER BY fbid, idx"); err == nil {
		for rows.Next() {
			var f, c int64
			if rows.Scan(&f, &c) == nil {
				grads[f] = append(grads[f], argbHex(c))
			}
		}
		rows.Close()
	}
	typed := map[int64]map[int64][]string{}
	if rows, err := e.store.db.Query(ctx, "SELECT fbid, type, color FROM lm_theme_color ORDER BY fbid, type, idx"); err == nil {
		for rows.Next() {
			var f, ty, c int64
			if rows.Scan(&f, &ty, &c) == nil {
				if typed[f] == nil {
					typed[f] = map[int64][]string{}
				}
				typed[f][ty] = append(typed[f][ty], argbHex(c))
			}
		}
		rows.Close()
	}
	// LightSpeed themes come as separate light/dark rows sharing a name; the dark one is marked deprecated.
	darkByName := map[string]*ThemeInfo{}
	if rows, err := e.store.db.Query(ctx, "SELECT fbid, name, raw FROM lm_theme WHERE deprecated=1 AND raw LIKE '{\"ls\":%'"); err == nil {
		for rows.Next() {
			var f int64
			var name, raw string
			if rows.Scan(&f, &name, &raw) == nil {
				var t ThemeInfo
				if e.parseLSTheme(raw, typed[f], &t) && t.Light != nil {
					darkByName[name] = &t
				}
			}
		}
		rows.Close()
	}
	rows, err := e.store.db.Query(ctx, "SELECT fbid, name, fallback_color, icon_url, background_url, deprecated, raw FROM lm_theme ORDER BY sort_idx, fbid")
	if err != nil {
		return out
	}
	defer rows.Close()
	for rows.Next() {
		var f, fallback int64
		var name, icon, bg, raw string
		var deprecated bool
		if rows.Scan(&f, &name, &fallback, &icon, &bg, &deprecated, &raw) != nil {
			continue
		}
		s := strconv.FormatInt(f, 10)
		var t ThemeInfo
		if raw != "" && e.parseCatalogTheme(raw, &t) {
			// rich definition from the theme catalog
		} else if raw != "" && e.parseLSTheme(raw, typed[f], &t) {
			// definition from a LightSpeed sync table (e.g. custom AI themes)
			if d := darkByName[name]; d != nil && !deprecated && t.Dark == nil {
				t.Dark = d.Light
			}
		} else {
			colors := grads[f]
			if len(colors) == 0 && fallback != 0 {
				colors = []string{argbHex(fallback)}
			}
			t = ThemeInfo{FBID: s, Colors: colors, IconURL: e.assetPath(icon)}
			t.Light = &ThemeStyle{Outgoing: colors, BackgroundImage: e.assetPath(bg)}
		}
		if name != "" {
			t.Name = strings.TrimSuffix(name, " theme")
		}
		if t.Name == "" {
			t.Name = "Motyw"
		}
		if i, ok := idx[s]; ok {
			t.Builtin = out[i].Builtin
			out[i] = t
			continue
		}
		if !includeHidden && (deprecated || len(t.Colors) == 0) {
			continue
		}
		out = append(out, t)
	}
	return out
}

type ThemeStyle struct {
	Outgoing        []string `json:"outgoing"`
	OutgoingText    string   `json:"outgoing_text,omitempty"`
	Incoming        []string `json:"incoming,omitempty"`
	IncomingText    string   `json:"incoming_text,omitempty"`
	Background      []string `json:"background,omitempty"`
	BackgroundImage string   `json:"background_image,omitempty"`
	Composer        string   `json:"composer,omitempty"`
	ComposerInput   string   `json:"composer_input,omitempty"`
	ComposerTint    string   `json:"composer_tint,omitempty"`
	TitleBar        string   `json:"title_bar,omitempty"`
	TitleBarText    string   `json:"title_bar_text,omitempty"`
	TitleBarTint    string   `json:"title_bar_tint,omitempty"`
	ReactionPill    string   `json:"reaction_pill,omitempty"`
	SecondaryText   string   `json:"secondary_text,omitempty"`
}

type rawAsset struct {
	Image struct {
		URI string `json:"uri"`
	} `json:"image"`
}

type rawTheme struct {
	ID                           json.Number `json:"id"`
	AccessibilityLabel           string      `json:"accessibility_label"`
	AppColorMode                 string      `json:"app_color_mode"`
	GradientColors               []string    `json:"gradient_colors"`
	FallbackColor                string      `json:"fallback_color"`
	MessageTextColor             string      `json:"message_text_color"`
	InboundMessageGradientColors []string    `json:"inbound_message_gradient_colors"`
	InboundMessageTextColor      string      `json:"inbound_message_text_color"`
	BackgroundGradientColors     []string    `json:"background_gradient_colors"`
	BackgroundAsset              *rawAsset   `json:"background_asset"`
	IconAsset                    *rawAsset   `json:"icon_asset"`
	ComposerBackgroundColor      string      `json:"composer_background_color"`
	ComposerInputBackgroundColor string      `json:"composer_input_background_color"`
	ComposerTintColor            string      `json:"composer_tint_color"`
	TitleBarBackgroundColor      string      `json:"title_bar_background_color"`
	TitleBarTextColor            string      `json:"title_bar_text_color"`
	TitleBarButtonTintColor      string      `json:"title_bar_button_tint_color"`
	ReactionPillBackgroundColor  string      `json:"reaction_pill_background_color"`
	SecondaryTextColor           string      `json:"secondary_text_color"`
	AlternativeThemes            []rawTheme  `json:"alternative_themes"`
}

// colorStr turns Facebook's AARRGGBB into #RRGGBB (or #AARRGGBB when translucent).
func colorStr(c string) string {
	c = strings.TrimPrefix(strings.TrimSpace(c), "#")
	switch len(c) {
	case 6:
		return "#" + strings.ToUpper(c)
	case 8:
		if strings.EqualFold(c[:2], "FF") {
			return "#" + strings.ToUpper(c[2:])
		}
		return "#" + strings.ToUpper(c)
	}
	return ""
}

func colorList(cs []string) []string {
	out := make([]string, 0, len(cs))
	for _, c := range cs {
		if v := colorStr(c); v != "" {
			out = append(out, v)
		}
	}
	return out
}

func (e *Engine) styleOf(r *rawTheme) *ThemeStyle {
	st := &ThemeStyle{
		Outgoing:      colorList(r.GradientColors),
		OutgoingText:  colorStr(r.MessageTextColor),
		Incoming:      colorList(r.InboundMessageGradientColors),
		IncomingText:  colorStr(r.InboundMessageTextColor),
		Background:    colorList(r.BackgroundGradientColors),
		Composer:      colorStr(r.ComposerBackgroundColor),
		ComposerInput: colorStr(r.ComposerInputBackgroundColor),
		ComposerTint:  colorStr(r.ComposerTintColor),
		TitleBar:      colorStr(r.TitleBarBackgroundColor),
		TitleBarText:  colorStr(r.TitleBarTextColor),
		TitleBarTint:  colorStr(r.TitleBarButtonTintColor),
		ReactionPill:  colorStr(r.ReactionPillBackgroundColor),
		SecondaryText: colorStr(r.SecondaryTextColor),
	}
	if len(st.Outgoing) == 0 {
		if c := colorStr(r.FallbackColor); c != "" {
			st.Outgoing = []string{c}
		}
	}
	if r.BackgroundAsset != nil {
		st.BackgroundImage = e.assetPath(r.BackgroundAsset.Image.URI)
	}
	return st
}

func (e *Engine) parseCatalogTheme(raw string, t *ThemeInfo) bool {
	var r rawTheme
	if json.Unmarshal([]byte(raw), &r) != nil || r.ID == "" {
		return false
	}
	t.FBID = string(r.ID)
	t.Name = r.AccessibilityLabel
	main := e.styleOf(&r)
	if r.AppColorMode == "DARK" {
		t.Dark = main
	} else {
		t.Light = main
	}
	t.Colors = main.Outgoing
	if r.IconAsset != nil {
		t.IconURL = e.assetPath(r.IconAsset.Image.URI)
	}
	for i := range r.AlternativeThemes {
		alt := &r.AlternativeThemes[i]
		t.AltIDs = append(t.AltIDs, string(alt.ID))
		if alt.AppColorMode == "DARK" && t.Dark == nil {
			t.Dark = e.styleOf(alt)
		} else if alt.AppColorMode != "DARK" && t.Light == nil {
			t.Light = e.styleOf(alt)
		}
	}
	return true
}

func argbStr(c int64) string {
	if c == 0 {
		return ""
	}
	return colorStr(fmt.Sprintf("%08X", uint32(c)))
}

func (e *Engine) parseLSTheme(raw string, typed map[int64][]string, t *ThemeInfo) bool {
	var w struct {
		LS *table.LSUpsertTheme `json:"ls"`
	}
	if json.Unmarshal([]byte(raw), &w) != nil || w.LS == nil {
		return false
	}
	th := w.LS
	t.FBID = strconv.FormatInt(th.Fbid, 10)
	t.Name = th.AccessibilityLabel
	t.IconURL = e.assetPath(th.IconUrl)
	colors := typed[0]
	if len(colors) == 0 && th.FallbackColor != 0 {
		colors = []string{argbStr(th.FallbackColor)}
	}
	t.Colors = colors
	st := &ThemeStyle{
		Outgoing:        colors,
		OutgoingText:    argbStr(th.MessageTextColor),
		IncomingText:    argbStr(th.IncomingMessageTextColor),
		BackgroundImage: e.assetPath(th.BackgroundUrl),
		Composer:        argbStr(th.ComposerBackgroundColor),
		ComposerInput:   argbStr(th.ComposerInputBackgroundColor),
		ComposerTint:    argbStr(th.ComposerTintColor),
		TitleBar:        argbStr(th.TitlebarBackgroundColor),
		TitleBarText:    argbStr(th.TitlebarTextColor),
		TitleBarTint:    argbStr(th.TitlebarButtonTintColor),
		SecondaryText:   argbStr(th.SecondaryTextColor),
	}
	st.Incoming = typed[1]
	if len(st.Incoming) == 0 {
		if q := argbStr(th.QuotedIncomingMessageBubbleColor); q != "" {
			st.Incoming = []string{q}
		}
	}
	st.Background = typed[2]
	t.Light = st
	return true
}

// ---------- theme images (cached on disk; Facebook's signed URLs expire) ----------

func (e *Engine) assetPath(uri string) string {
	if !strings.HasPrefix(uri, "https://") {
		return ""
	}
	sum := sha1.Sum([]byte(assetKeySource(uri)))
	key := hex.EncodeToString(sum[:10])
	e.assets.Store(key, uri)
	return "/theme-asset/" + key
}

// assetKeySource drops the signature part of the query so the cache key survives URL re-signing,
// but keeps the size/transform parameter (icons and wallpapers can share a path).
func assetKeySource(uri string) string {
	u, err := url.Parse(uri)
	if err != nil {
		return uri
	}
	return u.Host + u.Path + "|" + u.Query().Get("stp")
}

func (e *Engine) handleThemeAsset(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("key")
	if len(key) != 20 || strings.ContainsAny(key, "./") {
		http.Error(w, "bad key", http.StatusBadRequest)
		return
	}
	dir := filepath.Join(e.lm.mediaDir, "themes")
	path := filepath.Join(dir, key)
	if _, err := os.Stat(path); err != nil {
		v, ok := e.assets.Load(key)
		if !ok {
			e.themes(r.Context(), true) // repopulate the key → URL map after a restart
			v, ok = e.assets.Load(key)
		}
		if !ok {
			http.Error(w, "not found", http.StatusNotFound)
			return
		}
		u, err := url.Parse(v.(string))
		if err != nil || !strings.HasSuffix(u.Hostname(), ".fbcdn.net") {
			http.Error(w, "bad url", http.StatusBadRequest)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadGateway)
			return
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			http.Error(w, resp.Status, http.StatusBadGateway)
			return
		}
		data, err := io.ReadAll(io.LimitReader(resp.Body, 20<<20))
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadGateway)
			return
		}
		_ = os.MkdirAll(dir, 0o700)
		_ = os.WriteFile(path, data, 0o600)
	}
	w.Header().Set("Cache-Control", "max-age=86400")
	http.ServeFile(w, r, path)
}

// ---------- outgoing tasks ----------

type rawTask struct {
	label   string
	queue   string
	payload map[string]any
}

func (t *rawTask) GetLabel() string             { return t.label }
func (t *rawTask) Create() (any, string)        { return t.payload, t.queue }
func (t *rawTask) MarshalJSON() ([]byte, error) { return json.Marshal(t.payload) }

func (e *Engine) runTask(ctx context.Context, ref *threadRef, t socket.Task) error {
	if ref.client == nil || ref.client.Client == nil {
		return errors.New("not connected to Messenger")
	}
	resp, err := ref.client.Client.ExecuteTasks(ctx, t)
	if err != nil {
		return err
	}
	if resp != nil {
		e.onTable(ctx, ref.client.UserLogin, resp)
		if len(resp.LSHandleFailedTask) > 0 {
			msg := resp.LSHandleFailedTask[0].Message
			e.log.Warn().Str("task", t.GetLabel()).Int64("sync_group", ref.syncGroup).Str("reason", msg).Msg("Messenger turned down a change")
			return errors.New(cmp.Or(msg, "unknown reason"))
		}
	}
	e.log.Debug().Str("task", t.GetLabel()).Int64("sync_group", ref.syncGroup).Msg("Messenger accepted a change")
	return nil
}

func (e *Engine) setTheme(ctx context.Context, roomID id.RoomID, fbid int64) error {
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		return err
	}
	err = e.runTask(ctx, ref, &rawTask{label: "43", queue: "thread_theme", payload: map[string]any{
		"thread_key": ref.key, "theme_fbid": fbid, "source": nil, "sync_group": ref.syncGroup, "payload": nil,
	}})
	if err != nil {
		return err
	}
	_, _ = e.store.db.Exec(ctx, `INSERT INTO lm_thread (thread_key, theme_fbid) VALUES ($1, $2)
		ON CONFLICT (thread_key) DO UPDATE SET theme_fbid=excluded.theme_fbid`, strconv.FormatInt(ref.key, 10), fbid)
	e.lm.hub.Emit("room_settings", map[string]any{"room_id": roomID})
	return nil
}

func (e *Engine) setEmoji(ctx context.Context, roomID id.RoomID, emoji string) error {
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		return err
	}
	err = e.runTask(ctx, ref, &rawTask{label: "100003", queue: "thread_quick_reaction", payload: map[string]any{
		"thread_key": ref.key, "custom_emoji": emoji, "sync_group": ref.syncGroup,
	}})
	if err != nil {
		return err
	}
	_, _ = e.store.db.Exec(ctx, `INSERT INTO lm_thread (thread_key, custom_emoji) VALUES ($1, $2)
		ON CONFLICT (thread_key) DO UPDATE SET custom_emoji=excluded.custom_emoji`, strconv.FormatInt(ref.key, 10), emoji)
	e.lm.hub.Emit("room_settings", map[string]any{"room_id": roomID})
	return nil
}

func (e *Engine) setNickname(ctx context.Context, roomID id.RoomID, userID id.UserID, nickname string) error {
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		return err
	}
	var contact string
	if userID == meMXID {
		if ul := e.login(ctx); ul != nil {
			contact = string(ul.ID)
		}
	} else if nid, ok := e.lm.ParseGhostMXID(userID); ok {
		contact = string(nid)
	}
	contactID, _ := strconv.ParseInt(contact, 10, 64)
	if contactID == 0 {
		return errors.New("unknown user")
	}
	err = e.runTask(ctx, ref, &rawTask{label: "44", queue: "thread_participant_nickname", payload: map[string]any{
		"thread_key": ref.key, "contact_id": contactID, "nickname": nickname, "sync_group": ref.syncGroup,
	}})
	if err != nil {
		return err
	}
	k := strconv.FormatInt(ref.key, 10)
	if nickname == "" {
		_, _ = e.store.db.Exec(ctx, `DELETE FROM lm_nickname WHERE thread_key=$1 AND contact_id=$2`, k, contact)
	} else {
		_, _ = e.store.db.Exec(ctx, `INSERT INTO lm_nickname (thread_key, contact_id, nickname) VALUES ($1, $2, $3)
			ON CONFLICT (thread_key, contact_id) DO UPDATE SET nickname=excluded.nickname`, k, contact, nickname)
	}
	e.lm.hub.Emit("room_settings", map[string]any{"room_id": roomID})
	return nil
}

func (e *Engine) setMuteRemote(ctx context.Context, roomID id.RoomID, until int64) error {
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		return err
	}
	return e.runTask(ctx, ref, &rawTask{label: "144", queue: strconv.FormatInt(ref.key, 10), payload: map[string]any{
		"thread_key": ref.key, "mailbox_type": 0, "mute_expire_time_ms": until, "sync_group": ref.syncGroup,
	}})
}

func (e *Engine) renameThread(ctx context.Context, roomID id.RoomID, name string) error {
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		return err
	}
	return e.runTask(ctx, ref, &rawTask{label: "32", queue: strconv.FormatInt(ref.key, 10), payload: map[string]any{
		"thread_key": ref.key, "thread_name": name, "sync_group": ref.syncGroup,
	}})
}

// ---------- HTTP ----------

func (e *Engine) handleRoomSettings(w http.ResponseWriter, r *http.Request) {
	if e.store.KVGet(r.Context(), "theme_catalog_ts") == "" {
		go e.ensureThemeCatalog(e.br.BackgroundCtx)
	}
	go e.syncRoomPins(e.br.BackgroundCtx, roomParam(r))
	s, err := e.roomSettings(r.Context(), roomParam(r))
	if err != nil {
		writeErr(w, http.StatusNotFound, err)
		return
	}
	writeJSON(w, http.StatusOK, s)
}

func (e *Engine) handleThemes(w http.ResponseWriter, r *http.Request) {
	e.ensureThemeCatalog(r.Context())
	writeJSON(w, http.StatusOK, map[string]any{"themes": e.allThemes(r.Context())})
}

func taskResult(w http.ResponseWriter, err error) {
	if err != nil {
		writeErr(w, http.StatusBadGateway, err)
	} else {
		writeJSON(w, http.StatusOK, map[string]any{})
	}
}

func (e *Engine) handleSetTheme(w http.ResponseWriter, r *http.Request) {
	var req struct {
		FBID string `json:"fbid"`
	}
	_ = readJSON(r, &req)
	fbid, err := strconv.ParseInt(req.FBID, 10, 64)
	if err != nil || fbid == 0 {
		writeErr(w, http.StatusBadRequest, errors.New("invalid theme"))
		return
	}
	ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 30*time.Second)
	defer cancel()
	taskResult(w, e.setTheme(ctx, roomParam(r), fbid))
}

func (e *Engine) handleSetEmoji(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Emoji string `json:"emoji"`
	}
	_ = readJSON(r, &req)
	ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 30*time.Second)
	defer cancel()
	taskResult(w, e.setEmoji(ctx, roomParam(r), req.Emoji))
}

func (e *Engine) handleSetNickname(w http.ResponseWriter, r *http.Request) {
	var req struct {
		UserID   id.UserID `json:"user_id"`
		Nickname string    `json:"nickname"`
	}
	_ = readJSON(r, &req)
	ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 30*time.Second)
	defer cancel()
	taskResult(w, e.setNickname(ctx, roomParam(r), req.UserID, strings.TrimSpace(req.Nickname)))
}

func (e *Engine) handleRename(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name string `json:"name"`
	}
	_ = readJSON(r, &req)
	ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 30*time.Second)
	defer cancel()
	taskResult(w, e.renameThread(ctx, roomParam(r), strings.TrimSpace(req.Name)))
}

// handleRoomMedia lists photos/videos (kind=media), files (kind=files) or messages with links
// (kind=links) of a chat, newest first.
func (e *Engine) handleRoomMedia(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	kind := r.URL.Query().Get("kind")
	types := "'m.image','m.video'"
	extra := ""
	switch kind {
	case "files":
		types = "'m.file','m.audio'"
	case "links":
		types = "'m.text','m.notice'"
		extra = " AND (content LIKE '%http%' OR content LIKE '%www.%')"
	}
	beforeTS, _ := strconv.ParseInt(r.URL.Query().Get("before_ts"), 10, 64)
	if beforeTS <= 0 {
		beforeTS = 1 << 62
	}
	q := "SELECT " + eventCols + " FROM lm_event WHERE room_id=$1 AND rel_type='' AND redacted=0 AND type='m.room.message' AND ts<$2 AND json_extract(content, '$.msgtype') IN (" + types + ")" + extra + " ORDER BY ts DESC, seq DESC LIMIT 120"
	evts, err := e.store.queryEvents(ctx, q, roomParam(r), beforeTS)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	pc := e.lm.newProfileCache(ctx, roomParam(r))
	out := make([]*Message, 0, len(evts))
	for _, ev := range evts {
		m := e.lm.cook(ctx, ev, nil, pc)
		if m == nil || m.Kind == "view_once" {
			continue
		}
		if kind == "links" {
			if len(m.Links) > 0 || strings.Contains(m.Body, "http") || strings.Contains(m.Body, "www.") {
				out = append(out, m)
			}
		} else if m.Media != nil {
			out = append(out, m)
		}
	}
	var oldest int64
	_ = e.store.db.QueryRow(ctx, "SELECT COALESCE(MIN(ts), 0) FROM lm_event WHERE room_id=$1 AND type IN ('m.room.message','m.sticker')", roomParam(r)).Scan(&oldest)
	writeJSON(w, http.StatusOK, map[string]any{"messages": out, "oldest_ts": oldest})
}

// pinnedMessages returns the thread's pinned messages, most recently pinned first. Messenger names them by
// its own message ID; the bridge keeps that (with a prefix) next to the event it became.
func (e *Engine) pinnedMessages(ctx context.Context, key string) []*Message {
	out := []*Message{}
	rows, err := e.store.db.Query(ctx, "SELECT message_id FROM lm_pinned WHERE thread_key=$1 ORDER BY pinned_ts DESC", key)
	if err != nil {
		return out
	}
	var ids []string
	for rows.Next() {
		var m string
		if rows.Scan(&m) == nil {
			ids = append(ids, m)
		}
	}
	rows.Close()
	for _, mid := range ids {
		var mxid string
		err := e.store.db.QueryRow(ctx, `SELECT mxid FROM message WHERE id=$1 OR id LIKE $2 ORDER BY part_id LIMIT 1`,
			"fb:"+mid, "%:"+mid).Scan(&mxid)
		if err != nil || mxid == "" {
			continue
		}
		if m, err := e.lm.Message(ctx, id.EventID(mxid)); err == nil && m != nil && !m.Deleted {
			out = append(out, m)
		}
	}
	return out
}

var pinLoaded sync.Map // room ID -> time its pins were last read

// syncRoomPins reads a chat's pinned messages by opening the chat's page, as a browser does: the data
// embedded in it includes the pins, which the live sync only reports when they change. At most once every
// half hour per chat; nothing else from the page is applied.
func (e *Engine) syncRoomPins(ctx context.Context, roomID id.RoomID) {
	if t, ok := pinLoaded.Load(roomID); ok && time.Since(t.(time.Time)) < 30*time.Minute {
		return
	}
	pinLoaded.Store(roomID, time.Now())
	ref, err := e.threadFor(ctx, roomID)
	if err != nil || ref.client == nil || ref.client.Client == nil {
		pinLoaded.Delete(roomID)
		return
	}
	key := strconv.FormatInt(ref.key, 10)
	page := "https://www.facebook.com/messages/t/" + key
	if meta, ok := ref.portal.Metadata.(*metaid.PortalMetadata); ok && meta.ThreadType.IsWhatsApp() {
		page = "https://www.facebook.com/messages/e2ee/t/" + string(ref.portal.ID)
	}
	t, err := ref.client.Client.LoadPageLS(ctx, page)
	if t == nil {
		e.log.Warn().Err(err).Str("thread", key).Msg("Failed to read pinned messages")
		pinLoaded.Delete(roomID)
		return
	}
	e.log.Info().Err(err).Str("thread", key).Int("set_or_unset", len(t.LSSetOrUnsetPinnedMessage)).
		Int("set", len(t.LSSetPinnedMessage)).Strs("tables", t.NonNilFields()).Msg("Read chat page for pinned messages")
	got := &table.LSTable{LSSetOrUnsetPinnedMessage: t.LSSetOrUnsetPinnedMessage, LSSetPinnedMessage: t.LSSetPinnedMessage}
	if len(got.LSSetOrUnsetPinnedMessage)+len(got.LSSetPinnedMessage) == 0 {
		return
	}
	_, _ = e.store.db.Exec(ctx, "DELETE FROM lm_pinned WHERE thread_key=$1", key)
	e.onTable(context.WithValue(ctx, ctxPinResync, true), ref.client.UserLogin, got)
	e.lm.hub.Emit("room_settings", map[string]any{"room_id": roomID})
}

// setPinned pins or unpins a message, the way messenger.com does it: an LS task, a different one for
// encrypted chats (which name the message by its offline threading ID).
func (e *Engine) setPinned(ctx context.Context, roomID id.RoomID, eventID id.EventID, pin bool) error {
	ref, err := e.threadFor(ctx, roomID)
	if err != nil {
		return err
	}
	msg, err := e.br.DB.Message.GetPartByMXID(ctx, eventID)
	if err != nil || msg == nil {
		return errors.New("message is not linked to Messenger")
	}
	now := time.Now().UnixMilli()
	key := strconv.FormatInt(ref.key, 10)
	var task *rawTask
	var storedID string
	switch parsed := metaid.ParseMessageID(msg.ID).(type) {
	case metaid.ParsedFBMessageID:
		storedID = parsed.ID
		payload := map[string]any{"thread_key": ref.key, "message_id": parsed.ID, "timestamp_ms": now}
		if pin {
			task = &rawTask{label: "430", queue: "pin_msg_v2_" + key, payload: payload}
		} else {
			task = &rawTask{label: "431", queue: "unpin_msg_v2_" + key, payload: payload}
		}
	case metaid.ParsedWAMessageID:
		otid, err := strconv.ParseInt(parsed.ID, 10, 64)
		if err != nil {
			return errors.New("this message can't be pinned")
		}
		storedID = parsed.ID
		payload := map[string]any{"armadillo_thread_key": ref.key, "offline_threading_id": otid, "timestamp_ms": now, "sync_group": ref.syncGroup}
		ts := strconv.FormatInt(now, 10)
		if pin {
			task = &rawTask{label: "1010", queue: "e2ee_pin_msg_" + ts, payload: payload}
		} else {
			task = &rawTask{label: "1011", queue: "e2ee_unpin_msg_" + ts, payload: payload}
		}
	default:
		return errors.New("this message can't be pinned")
	}
	if err = e.runTask(ctx, ref, task); err != nil {
		return err
	}
	// Messenger confirms with setOrUnsetPinnedMessage later; show it straight away
	if e.pinnedIDs(ctx, key)[storedID] != pin {
		e.pinNotice(ctx, key, storedID, pin)
	}
	if pin {
		_, _ = e.store.db.Exec(ctx, `INSERT INTO lm_pinned (thread_key, message_id, pinned_ts) VALUES ($1, $2, $3)
			ON CONFLICT (thread_key, message_id) DO UPDATE SET pinned_ts=excluded.pinned_ts`, key, storedID, now)
	} else {
		_, _ = e.store.db.Exec(ctx, "DELETE FROM lm_pinned WHERE thread_key=$1 AND message_id=$2", key, storedID)
	}
	e.lm.hub.Emit("room_settings", map[string]any{"room_id": roomID})
	return nil
}

func (e *Engine) handlePin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		EventID id.EventID `json:"event_id"`
		Pin     bool       `json:"pin"`
	}
	_ = readJSON(r, &req)
	ctx, cancel := context.WithTimeout(e.br.BackgroundCtx, 30*time.Second)
	defer cancel()
	taskResult(w, e.setPinned(ctx, roomParam(r), req.EventID, req.Pin))
}

type pinResyncKey struct{}

// ctxPinResync marks onTable calls that re-read a chat's whole pin list, which aren't news to show.
var ctxPinResync = pinResyncKey{}

func (e *Engine) pinnedIDs(ctx context.Context, key string) map[string]bool {
	out := map[string]bool{}
	rows, err := e.store.db.Query(ctx, "SELECT message_id FROM lm_pinned WHERE thread_key=$1", key)
	if err != nil {
		return out
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			out[id] = true
		}
	}
	return out
}

// pinNotice puts "Przypięto wiadomość." / "Odpięto wiadomość." in the chat, like the phone app. It's a
// local event type, so it doesn't count as unread or show as the chat's last message.
func (e *Engine) pinNotice(ctx context.Context, key, messageID string, pin bool) {
	body := "Odpięto wiadomość."
	if pin {
		body = "Przypięto wiadomość."
	}
	raw, _ := json.Marshal(map[string]any{"msgtype": "m.notice", "body": body, "pinned": pin, "message_id": messageID})
	for _, room := range e.roomsForThreadKey(ctx, key) {
		stored := &StoredEvent{EventID: randomEventID(), RoomID: room, Sender: botMXID, Type: pinEventType, Content: raw, TS: nowMS()}
		if _, err := e.store.InsertEvent(ctx, stored); err != nil {
			continue
		}
		e.lm.hub.Emit("event", map[string]any{"room_id": room, "event_id": stored.EventID, "type": stored.Type, "sender": stored.Sender, "rel_type": ""})
	}
}
