package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/rs/zerolog"
	"go.mau.fi/whatsmeow/proto/waArmadilloApplication"
	"go.mau.fi/whatsmeow/types/events"
	"maunium.net/go/mautrix/id"

	"go.mau.fi/mautrix-meta/pkg/msgconv"
)

func TestViewOnce(t *testing.T) {
	ctx := context.Background()
	e, err := newEngine(t.TempDir(), "t", zerolog.Nop())
	if err != nil {
		t.Fatal(err)
	}
	if err = e.start(ctx); err != nil {
		t.Fatal(err)
	}
	defer e.br.Stop()
	add := func(eid, sender, kind string) {
		raw := json.RawMessage(`{"msgtype":"m.image","body":"a.jpg","url":"mxc://local/a","local.view_once":"` + kind + `"}`)
		if _, err := e.store.InsertEvent(ctx, &StoredEvent{EventID: id.EventID(eid), RoomID: "!r", Sender: id.UserID(sender), Type: "m.room.message", Content: raw, TS: 1}); err != nil {
			t.Fatal(err)
		}
	}
	add("$once", "@fb_2:local", "once")
	add("$replay", "@fb_2:local", "replay")
	add("$mine", string(meMXID), "once")
	call := func(method, path string) (int, string) {
		req := httptest.NewRequest(method, path, nil)
		req.Header.Set("Authorization", "Bearer t")
		w := httptest.NewRecorder()
		e.router().ServeHTTP(w, req)
		return w.Code, w.Body.String()
	}
	for eid, views := range map[string]int{"$once": 1, "$replay": 2} {
		for i := 0; i < views; i++ {
			m, err := e.lm.Message(ctx, id.EventID(eid))
			if err != nil || m.Kind != "view_once" || m.Media != nil || m.ViewOnce.Left != views-i {
				t.Fatalf("%s: %+v %v", eid, m, err)
			}
			if code, body := call("GET", "/api/messages/"+eid+"/view_once"); code != http.StatusOK || !strings.Contains(body, "/media/") {
				t.Fatal(eid, code, body)
			}
			if code, _ := call("POST", "/api/messages/"+eid+"/viewed"); code != http.StatusOK {
				t.Fatal(eid, code)
			}
		}
		if code, _ := call("GET", "/api/messages/"+eid+"/view_once"); code != http.StatusGone {
			t.Fatal(eid, "still opens", code)
		}
	}
	if m, _ := e.lm.Message(ctx, "$mine"); m.Kind != "image" || m.Media == nil || m.ViewOnce == nil {
		t.Fatalf("mine: %+v", m)
	}
	if _, _, err := e.forwardContent(ctx, "$once"); err == nil {
		t.Fatal("can be forwarded")
	}

	raven := func(kind waArmadilloApplication.Armadillo_Content_RavenMessage_EphemeralType) *events.FBMessage {
		return &events.FBMessage{Message: &waArmadilloApplication.Armadillo{Payload: &waArmadilloApplication.Armadillo_Payload{
			Payload: &waArmadilloApplication.Armadillo_Payload_Content{Content: &waArmadilloApplication.Armadillo_Content{
				Content: &waArmadilloApplication.Armadillo_Content_RavenMessage_{RavenMessage: &waArmadilloApplication.Armadillo_Content_RavenMessage{EphemeralType: &kind}},
			}},
		}}}
	}
	for kind, want := range map[waArmadilloApplication.Armadillo_Content_RavenMessage_EphemeralType]string{0: "once", 1: "replay", 2: ""} {
		if got := msgconv.ViewOnceKind(raven(kind)); got != want {
			t.Errorf("%v: %q", kind, got)
		}
	}
}
