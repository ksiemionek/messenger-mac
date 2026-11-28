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
