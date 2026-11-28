package main

import (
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
	"time"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/id"

	"go.mau.fi/mautrix-meta/pkg/connector"
	"go.mau.fi/mautrix-meta/pkg/messagix/graphql"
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
	if len(tbl.LSDeleteThenInsertThread) > 0 {
		e.store.KVSet(ctx, "thread_props_synced", "1")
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
	CanRename   bool       `json:"can_rename"`
	Encrypted   bool       `json:"encrypted"`
	ProfileURL  string     `json:"profile_url,omitempty"`
	ThreadURL   string     `json:"thread_url,omitempty"`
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
