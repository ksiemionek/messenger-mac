package main

import (
	"context"
	"net/http/httptest"
	"testing"

	"github.com/rs/zerolog"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/id"
)

// A chat whose local copy is gone is forgotten at start, so it is set up again; the others stay. Logging out
// forgets them all.
func TestForgetsChatsWithoutLocalCopy(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	e, err := newEngine(dir, "t", zerolog.Nop())
	if err != nil {
		t.Fatal(err)
	}
	if err = e.start(ctx); err != nil {
		t.Fatal(err)
	}
	add := func(key, room string, local bool, kind database.RoomType) {
		p, err := e.br.GetPortalByKey(ctx, networkid.PortalKey{ID: networkid.PortalID(key), Receiver: "1"})
		if err != nil {
			t.Fatal(err)
		}
		p.MXID, p.RoomType = id.RoomID(room), kind
		if err = p.Save(ctx); err != nil {
			t.Fatal(err)
		}
		if local {
			if err = e.store.CreateRoom(ctx, p.MXID, key, "", true, 1); err != nil {
				t.Fatal(err)
			}
		}
	}
	add("10", "!kept", true, database.RoomTypeDM)
	add("11", "!lost", false, database.RoomTypeDM)
	add("12", "!space-x", false, database.RoomTypeSpace)
	left := func(e *Engine) map[id.RoomID]bool {
		ps, err := e.br.GetAllPortalsWithMXID(ctx)
		if err != nil {
			t.Fatal(err)
		}
		out := map[id.RoomID]bool{}
		for _, p := range ps {
			out[p.MXID] = true
		}
		return out
	}
	e.store.KVSet(ctx, "thread_props_synced", "2")
	e.br.Stop()

	// the next launch
	if e, err = newEngine(dir, "t", zerolog.Nop()); err != nil {
		t.Fatal(err)
	}
	if err = e.start(ctx); err != nil {
		t.Fatal(err)
	}
	defer e.br.Stop()
	if got := left(e); len(got) != 2 || !got["!kept"] || !got["!space-x"] {
		t.Fatalf("after start: %v", got)
	}
	if e.conn.Config.CacheConnectionState || !e.store.RoomExists(ctx, "!kept") {
		t.Fatal("should fetch chats again and keep the good one")
	}
	if n, err := e.dropLostPortals(ctx); n != 0 || err != nil {
		t.Fatalf("again: %d %v", n, err)
	}
	e.handleLogout(httptest.NewRecorder(), httptest.NewRequest("POST", "/api/logout", nil))
	if got := left(e); len(got) != 0 || e.store.RoomExists(ctx, "!kept") {
		t.Fatalf("after logout: %v", got)
	}
}
