package main

import (
	"context"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"go.mau.fi/whatsmeow/proto/waArmadilloApplication"
	admin "go.mau.fi/whatsmeow/proto/waArmadilloMiTransportAdminMessage"
	"google.golang.org/protobuf/proto"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/event"

	"go.mau.fi/mautrix-meta/pkg/msgconv"
)

func TestAdminMessageText(t *testing.T) {
	name := func(id string) string { return map[string]string{"2": "Anna", "3": "Bartek"}[id] }
	nick := func(target, nick string) *admin.MiTransportAdminMessage {
		return &admin.MiTransportAdminMessage{Content: &admin.MiTransportAdminMessage_NicknameChanged_{
			NicknameChanged: &admin.MiTransportAdminMessage_NicknameChanged{TargetUserID: proto.String(target), Nickname: proto.String(nick)},
		}}
	}
	for _, c := range []struct {
		msg          *admin.MiTransportAdminMessage
		sender, want string
	}{
		{nick("1", "X"), "2", "Anna zmienia Twój nick na „X”."},
		{nick("2", "X"), "2", "Anna zmienia swój nick na „X”."},
		{nick("3", "X"), "2", "Anna zmienia nick na „X” (Bartek)."},
		{nick("3", ""), "1", "Usuwasz nick (Bartek)."},
		{nick("1", "X"), "1", "Zmieniasz swój nick na „X”."},
		{nick("1", "X"), "9", "Ktoś zmienia Twój nick na „X”."},
		{&admin.MiTransportAdminMessage{}, "2", "Anna zmienia ustawienia czatu."},
	} {
		if got := adminMessageText(c.msg, c.sender, "1", name); got != c.want {
			t.Errorf("got %q, want %q", got, c.want)
		}
	}
	if s := viewOnceActionText(waArmadilloApplication.Armadillo_Content_RavenActionNotifMessage_PLAYED, "2", "1", name); s != "" {
		t.Errorf("opening a photo shows %q", s)
	}
}

func TestRestoresProfilesAndConvertsAdminMessage(t *testing.T) {
	ctx := context.Background()
	e, err := newEngine(t.TempDir(), "t", zerolog.Nop())
	if err != nil {
		t.Fatal(err)
	}
	if err = e.start(ctx); err != nil {
		t.Fatal(err)
	}
	defer e.br.Stop()
	g, err := e.br.GetGhostByID(ctx, "42")
	if err != nil {
		t.Fatal(err)
	}
	g.Name, g.NameSet, g.AvatarMXC, g.AvatarSet = "Anna", true, "mxc://local/a", true
	if err = e.br.DB.Ghost.Update(ctx, g.Ghost); err != nil {
		t.Fatal(err)
	}
	if n, err := e.restoreProfiles(ctx); n != 1 || err != nil {
		t.Fatal(n, err)
	}
	if n, a := e.store.GetProfile(ctx, e.lm.FormatGhostMXID(networkid.UserID("42"))); n != "Anna" || a != "mxc://local/a" {
		t.Fatal(n, a)
	}
	if n, _ := e.restoreProfiles(ctx); n != 0 {
		t.Fatal("restored again")
	}
	raw, _ := proto.Marshal(&admin.MiTransportAdminMessage{Content: &admin.MiTransportAdminMessage_NicknameChanged_{
		NicknameChanged: &admin.MiTransportAdminMessage_NicknameChanged{TargetUserID: proto.String("1"), Nickname: proto.String("X")},
	}})
	mc := &msgconv.MessageConverter{Bridge: e.br}
	cm, err := mc.AdminMessageToMatrix(ctx, raw, "42", "1")
	if err != nil {
		t.Fatal(err)
	}
	if c := cm.Parts[0].Content; c.MsgType != event.MsgNotice || c.Body != "Anna zmienia Twój nick na „X”." {
		t.Fatal(c.Body)
	}
}

func TestSendableAudio(t *testing.T) {
	ctx := context.Background()
	m4a := append([]byte("\x00\x00\x00\x20ftypM4A "), make([]byte, 20)...)
	if _, name, typ := sendableAudio(ctx, m4a, "a.m4a", "audio/mp4a-latm"); typ != "audio/mp4" || name != "a.m4a" {
		t.Fatal(name, typ)
	}
	if _, _, typ := sendableAudio(ctx, []byte("nonsense"), "a.xyz", "audio/x-odd"); typ != "" {
		t.Fatal(typ)
	}
	if _, err := exec.LookPath("afconvert"); err != nil {
		t.Skip("no afconvert")
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	data, err := exec.CommandContext(ctx, "cat", "/System/Library/Sounds/Glass.aiff").Output()
	if err != nil {
		t.Skip("no sample")
	}
	out, name, typ := sendableAudio(ctx, data, "Glass.aiff", "audio/x-aiff")
	if typ != "audio/mp4" || filepath.Ext(name) != ".m4a" || !strings.Contains(string(out[:12]), "ftyp") {
		t.Fatal(name, typ)
	}
	if ms := audioDurationMS(ctx, out, name); ms < 500 || ms > 5000 {
		t.Fatal(ms)
	}
}
