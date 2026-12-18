package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"path/filepath"
	"testing"

	"github.com/rs/zerolog"
	"go.mau.fi/util/dbutil"
	"maunium.net/go/mautrix/id"
)

// Every match in a chat is counted and reachable page by page, and an edited message goes by its newest text.
func TestSearchPages(t *testing.T) {
	ctx := context.Background()
	db, err := dbutil.NewFromConfig("test", dbutil.Config{PoolConfig: dbutil.PoolConfig{
		Type: "sqlite3-fk-wal", URI: "file:" + filepath.Join(t.TempDir(), "t.db") + "?_txlock=immediate", MaxOpenConns: 5, MaxIdleConns: 1,
	}}, dbutil.ZeroLogger(zerolog.Nop()))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	store := &Store{db: db}
	if err := store.Init(ctx); err != nil {
		t.Fatal(err)
	}
	e := &Engine{store: store, lm: &LocalMatrix{store: store}}
	ts := int64(1000)
	add := func(evID, room, relType, target, content string) {
		ts++
		if _, err := store.InsertEvent(ctx, &StoredEvent{EventID: id.EventID(evID), RoomID: id.RoomID(room), Sender: meMXID,
			Type: "m.room.message", Content: json.RawMessage(content), TS: ts, RelType: relType, RelTarget: id.EventID(target)}); err != nil {
			t.Fatal(err)
		}
	}
	text := func(s string) string { return fmt.Sprintf(`{"msgtype":"m.text","body":%q}`, s) }
	edit := func(s string) string {
		return fmt.Sprintf(`{"msgtype":"m.text","body":"* x","m.new_content":{"msgtype":"m.text","body":%q}}`, s)
	}
	for i := range 450 {
		add(fmt.Sprintf("$m%d", i), "!a", "", "", text(fmt.Sprintf("Żółty kot %d", i)))
		add(fmt.Sprintf("$n%d", i), "!a", "", "", text("pies"))
	}
	add("$other", "!b", "", "", text("kot obok"))
	add("$e1", "!a", "m.replace", "$m10", edit("teraz pies")) // no longer matches
	add("$e2", "!a", "m.replace", "$n10", edit("teraz kot"))  // matches since the edit
	add("$e3", "!a", "m.replace", "$n11", edit("kot"))        // matched for a while
	add("$e4", "!a", "m.replace", "$n11", edit("pies"))

	get := func(q string) (ids []string, total, next *int) {
		w := httptest.NewRecorder()
		e.handleSearch(w, httptest.NewRequest("GET", "/api/search?"+q, nil))
		var r struct {
			Results     []struct{ Message Message }
			Total, Next *int
		}
		if err := json.Unmarshal(w.Body.Bytes(), &r); err != nil {
			t.Fatal(err)
		}
		for _, m := range r.Results {
			ids = append(ids, string(m.Message.EventID))
		}
		return ids, r.Total, r.Next
	}
	seen := map[string]bool{}
	offset, pages := 0, 0
	for {
		ids, total, next := get(fmt.Sprintf("q=kot&room=!a&limit=100&offset=%d", offset))
		if total == nil || *total != 450 {
			t.Fatalf("total %v", total)
		}
		for _, i := range ids {
			if seen[i] {
				t.Fatalf("%s twice", i)
			}
			seen[i] = true
		}
		pages++
		if next == nil {
			break
		}
		offset = *next
	}
	if len(seen) != 450 || pages != 5 || seen["$m10"] || seen["$n11"] || !seen["$n10"] || seen["$other"] {
		t.Fatalf("%d results in %d pages", len(seen), pages)
	}
	if ids, total, next := get("q=kot&limit=60"); len(ids) != 60 || ids[0] != "$other" || total != nil || next == nil {
		t.Fatalf("all chats: %d %v %v", len(ids), total, next)
	}
	if ids, _, next := get("q=kot&room=!a&offset=9999"); len(ids) != 0 || next != nil {
		t.Fatal("past the end")
	}
}
