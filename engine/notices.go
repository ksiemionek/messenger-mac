package main

import (
	"strconv"

	"go.mau.fi/whatsmeow/proto/waArmadilloApplication"
	admin "go.mau.fi/whatsmeow/proto/waArmadilloMiTransportAdminMessage"
)

// notice words an event in a chat. The present tense keeps clear of the person's gender.
type notice struct {
	sender, self string
	name         func(id string) string
}

func (n notice) person(id string) string {
	if id == n.self {
		return "Ty"
	} else if name := n.name(id); name != "" {
		return name
	}
	return "Ktoś"
}

// says is "Zmieniasz <rest>" for me and "Anna zmienia <rest>" for others.
func (n notice) says(me, other, rest string) string {
	if n.sender == n.self {
		return me + " " + rest + "."
	}
	return n.person(n.sender) + " " + other + " " + rest + "."
}

func (n notice) nickname(target, nick string) string {
	what, whose := "nick", " ("+n.person(target)+")"
	switch target {
	case n.sender:
		what, whose = "swój nick", ""
	case n.self:
		what, whose = "Twój nick", ""
	}
	if nick == "" {
		return n.says("Usuwasz", "usuwa", what+whose)
	}
	return n.says("Zmieniasz", "zmienia", what+" na „"+nick+"”"+whose)
}

func (n notice) people(ids []string) string {
	out := ""
	for i, id := range ids {
		if i > 0 {
			out += ", "
		}
		out += n.person(id)
	}
	return out
}

func (n notice) members(added bool, ids []string) string {
	if !added && len(ids) == 1 && ids[0] == n.sender {
		return n.says("Opuszczasz", "opuszcza", "grupę")
	} else if added {
		return n.says("Dodajesz", "dodaje", "do grupy: "+n.people(ids))
	}
	return n.says("Usuwasz", "usuwa", "z grupy: "+n.people(ids))
}

func (n notice) named(what, name string) string {
	if name != "" {
		what += " na „" + name + "”"
	}
	return n.says("Zmieniasz", "zmienia", what)
}

func (n notice) emoji(emoji string) string {
	return n.says("Ustawiasz", "ustawia", "szybką reakcję "+emoji)
}

func fbid(id int64) string { return strconv.FormatInt(id, 10) }

func adminMessageText(msg *admin.MiTransportAdminMessage, sender, self string, name func(string) string) string {
	n := notice{sender, self, name}
	pin := func(pinned bool) string {
		if pinned {
			return n.says("Przypinasz", "przypina", "wiadomość")
		}
		return n.says("Odpinasz", "odpina", "wiadomość")
	}
	switch c := msg.GetContent().(type) {
	case *admin.MiTransportAdminMessage_NicknameChanged_:
		return n.nickname(c.NicknameChanged.GetTargetUserID(), c.NicknameChanged.GetNickname())
	case *admin.MiTransportAdminMessage_XmatThreadNickname_:
		return n.nickname(fbid(c.XmatThreadNickname.GetParticipantID()), c.XmatThreadNickname.GetNickname())
	case *admin.MiTransportAdminMessage_ChatThemeChanged_:
		return n.named("motyw", c.ChatThemeChanged.GetThemeName())
	case *admin.MiTransportAdminMessage_XmatThemeColor_:
		return n.named("motyw", c.XmatThemeColor.GetThemeNameWithSubtitle())
	case *admin.MiTransportAdminMessage_QuickReactionChanged_:
		return n.emoji(c.QuickReactionChanged.GetEmojiName())
	case *admin.MiTransportAdminMessage_XmatThreadQuickReaction_:
		return n.emoji(c.XmatThreadQuickReaction.GetThreadQuickReactionEmoji())
	case *admin.MiTransportAdminMessage_MessagePinned_:
		return pin(c.MessagePinned.GetAction() != admin.MiTransportAdminMessage_MessagePinned_UNPINNED)
	case *admin.MiTransportAdminMessage_XmatPinMessageV2_:
		return pin(true)
	case *admin.MiTransportAdminMessage_XmatUnpinMessageV2_:
		return pin(false)
	case *admin.MiTransportAdminMessage_GroupNameChanged_:
		return n.named("nazwę grupy", c.GroupNameChanged.GetGroupName())
	case *admin.MiTransportAdminMessage_XmatChangeThreadName_:
		return n.named("nazwę grupy", c.XmatChangeThreadName.GetNewThreadName())
	case *admin.MiTransportAdminMessage_GroupImageChanged_,
		*admin.MiTransportAdminMessage_IconChanged_,
		*admin.MiTransportAdminMessage_XmatThreadIcon_:
		return n.named("zdjęcie grupy", "")
	case *admin.MiTransportAdminMessage_GroupParticipantChanged_:
		added := c.GroupParticipantChanged.GetAction() != admin.MiTransportAdminMessage_GroupParticipantChanged_REMOVED
		return n.members(added, c.GroupParticipantChanged.GetTargetUserID())
	case *admin.MiTransportAdminMessage_XmatAddParticipants_:
		var ids []string
		for _, id := range c.XmatAddParticipants.GetParticipantsAdded() {
			ids = append(ids, fbid(id))
		}
		return n.members(true, ids)
	case *admin.MiTransportAdminMessage_XmatRemoveParticipant_:
		return n.members(false, []string{fbid(c.XmatRemoveParticipant.GetRemovedParticipantFbid())})
	case *admin.MiTransportAdminMessage_XmatGroupThreadCreated_:
		return n.says("Tworzysz", "tworzy", "grupę")
	case *admin.MiTransportAdminMessage_GroupAdminChanged_, *admin.MiTransportAdminMessage_XmatChangeThreadAdmins_:
		return n.named("administratorów grupy", "")
	case *admin.MiTransportAdminMessage_DisappearingSettingChanged_, *admin.MiTransportAdminMessage_XmatDisappearingSetting_:
		return n.named("ustawienia znikających wiadomości", "")
	case *admin.MiTransportAdminMessage_XmatMagicWords_:
		return n.named("efekty słów", "")
	case *admin.MiTransportAdminMessage_XmatLinkCta:
		if text := c.XmatLinkCta.GetLinkCtaXmatPrimaryText(); text != "" {
			return text
		}
	}
	return n.named("ustawienia czatu", "")
}

// viewOnceActionText is empty when the photo was only opened, which is not shown.
func viewOnceActionText(action waArmadilloApplication.Armadillo_Content_RavenActionNotifMessage_ActionType, sender, self string, name func(string) string) string {
	if action != waArmadilloApplication.Armadillo_Content_RavenActionNotifMessage_SCREENSHOT {
		return ""
	}
	return notice{sender, self, name}.says("Robisz", "robi", "zrzut ekranu")
}
