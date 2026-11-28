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
