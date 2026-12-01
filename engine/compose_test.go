package main

import (
	"testing"

	"maunium.net/go/mautrix/event"
)

func TestWithMentions(t *testing.T) {
	msg := &event.MessageEventContent{MsgType: event.MsgText, Body: "hej @Ola Nowak i @Kuba, <b> @Ola Nowak\nok"}
	withMentions(msg, []mentionReq{{UserID: "@meta_1:local", Name: "Ola Nowak"}, {UserID: "@meta_2:local", Name: "Kuba"}})
	want := `hej <a href="https://matrix.to/#/@meta_1:local">Ola Nowak</a> i <a href="https://matrix.to/#/@meta_2:local">Kuba</a>, &lt;b&gt; <a href="https://matrix.to/#/@meta_1:local">Ola Nowak</a><br>ok`
	if msg.FormattedBody != want || msg.Format != event.FormatHTML {
		t.Fatalf("got %q", msg.FormattedBody)
	}
	if len(msg.Mentions.UserIDs) != 2 {
		t.Fatalf("mentions %v", msg.Mentions.UserIDs)
	}
	plain := &event.MessageEventContent{MsgType: event.MsgText, Body: "nic tu nie ma"}
	withMentions(plain, nil)
	if plain.Format != "" {
		t.Fatal("plain message got formatted")
	}
}
