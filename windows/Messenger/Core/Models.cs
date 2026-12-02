using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Messenger.Core;

public sealed class Room
{
    public string RoomId { get; set; } = "";
    public string Name { get; set; } = "";
    public string Avatar { get; set; } = "";
    public bool IsDm { get; set; }
    public string? DmUserId { get; set; }
    public int MemberCount { get; set; }
    public long LastTs { get; set; }
    public string LastPreview { get; set; } = "";
    public string LastSender { get; set; } = "";
    /// the emoji when the latest activity is someone's reaction to one of my messages
    public string? LastReaction { get; set; }
    public bool LastFromMe { get; set; }
    public int Unread { get; set; }
    public bool MarkedUnread { get; set; }
    public long MutedUntil { get; set; }
    public bool Archived { get; set; }
    public long MyReadTs { get; set; }
    /// a message request waiting to be accepted
    public bool? Request { get; set; }

    [JsonIgnore] public bool IsRequest => Request == true;
    [JsonIgnore] public bool IsUnread => Unread > 0 || MarkedUnread;
    [JsonIgnore] public bool IsMuted => MutedUntil > DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
    [JsonIgnore] public string DisplayName => string.IsNullOrEmpty(Name) ? Loc.T("Rozmowa") : Name;
    [JsonIgnore] public DateTime LastDate => DateTimeOffset.FromUnixTimeMilliseconds(LastTs).LocalDateTime;

    [JsonIgnore]
    public string PreviewLine
    {
        get
        {
            if (string.IsNullOrEmpty(LastPreview)) return "";
            // like the phone app: "Ala reacted 😍 to your message"
            if (!string.IsNullOrEmpty(LastReaction))
            {
                // the name only in groups; in a one-to-one chat it's the row's title
                var name = IsDm ? "" : LastSender.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? "";
                return name.Length == 0 ? Loc.F("Zareagował(a) %@ na Twoją wiadomość", LastReaction)
                                        : Loc.F("%@ zareagował(a) %@ na Twoją wiadomość", name, LastReaction);
            }
            if (LastFromMe) return Loc.F("Ty: %@", Loc.T(LastPreview));
            if (!IsDm && !string.IsNullOrEmpty(LastSender))
            {
                var first = LastSender.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? LastSender;
                return $"{first}: {Loc.T(LastPreview)}";
            }
            return Loc.T(LastPreview);
        }
    }

    /// same content: the list redraws a row only when something shown in it changed
    public bool SameAs(Room o) =>
        RoomId == o.RoomId && Name == o.Name && Avatar == o.Avatar && LastTs == o.LastTs && LastPreview == o.LastPreview
        && LastSender == o.LastSender && LastFromMe == o.LastFromMe && Unread == o.Unread && MarkedUnread == o.MarkedUnread
        && MutedUntil == o.MutedUntil && Archived == o.Archived && Request == o.Request && IsDm == o.IsDm && MemberCount == o.MemberCount;
}

public sealed class RoomsResponse { public List<Room> Rooms { get; set; } = new(); }

public sealed record MediaInfo
{
    public string Url { get; set; } = "";
    public string? Thumb { get; set; }
    public string? Mime { get; set; }
    public string? Name { get; set; }
    public long? Size { get; set; }
    public int? Width { get; set; }
    public int? Height { get; set; }
    public int? DurationMs { get; set; }
    public bool? Gif { get; set; }
}

public sealed record ReplyPreview
{
    public string EventId { get; set; } = "";
    public string SenderName { get; set; } = "";
    public bool FromMe { get; set; }
    public string Preview { get; set; } = "";
    public bool Deleted { get; set; }
}

public sealed record ReactionUser
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Avatar { get; set; } = "";
    public bool Mine { get; set; }
}

public sealed record Reaction
{
    public string Key { get; set; } = "";
    public int Count { get; set; }
    public List<string> Senders { get; set; } = new();
    public bool Mine { get; set; }
    public string? MyEventId { get; set; }
    public List<ReactionUser>? Users { get; set; }
}

public sealed record LinkPreview
{
    public string Url { get; set; } = "";
    public string? Title { get; set; }
    public string? Description { get; set; }
    public string? Image { get; set; }
}

public sealed class Message
{
    public string EventId { get; set; } = "";
    public long Seq { get; set; }
    public long Ts { get; set; }
    public string Sender { get; set; } = "";
    public string SenderName { get; set; } = "";
    public string SenderAvatar { get; set; } = "";
    public bool FromMe { get; set; }
    public string Kind { get; set; } = "text";
    public string Body { get; set; } = "";
    public MediaInfo? Media { get; set; }
    public string? Location { get; set; }
    public ReplyPreview? ReplyTo { get; set; }
    public List<Reaction>? Reactions { get; set; }
    public List<LinkPreview>? Links { get; set; }
    public bool Edited { get; set; }
    public bool Deleted { get; set; }
    public string Status { get; set; } = "sent";
    public string? Error { get; set; }

    [JsonIgnore] public DateTime Date => DateTimeOffset.FromUnixTimeMilliseconds(Ts).LocalDateTime;

    /// Messenger's own notes in the timeline ("X removed Y from the group", "X changed the photo").
    [JsonIgnore]
    public bool IsSystem => Kind == "notice" && !Body.StartsWith("Failed to transfer") && !Body.StartsWith("Unsupported message");

    [JsonIgnore]
    public bool IsOnlyEmoji
    {
        get
        {
            if (Kind != "text" || Media != null || ReplyTo != null) return false;
            var t = Body.Trim();
            if (t.Length == 0) return false;
            var graphemes = new StringInfo(t).LengthInTextElements;
            if (graphemes > 3) return false;
            foreach (var r in t.EnumerateRunes())
            {
                if (r.Value == 0x200D || r.Value == 0xFE0F) continue;
                if (!Emoji.IsEmojiRune(r)) return false;
            }
            return true;
        }
    }

    public string Fingerprint() => JsonSerializer.Serialize(this, Engine.Json);
}

public sealed class SearchResult
{
    public string RoomId { get; set; } = "";
    public Message Message { get; set; } = new();
}

public sealed class SearchResponse { public List<SearchResult> Results { get; set; } = new(); }

public sealed record JumpRequest(string RoomId, string EventId, long Ts);

public sealed record ReadReceipt
{
    public string UserId { get; set; } = "";
    public long Ts { get; set; }
    public string Name { get; set; } = "";
    public string Avatar { get; set; } = "";
}

public sealed class MessagesResponse
{
    public List<Message> Messages { get; set; } = new();
    public List<ReadReceipt> Receipts { get; set; } = new();
    public bool HasMoreLocal { get; set; }
}

public sealed record Member
{
    public string UserId { get; set; } = "";
    public string Name { get; set; } = "";
    public string Avatar { get; set; } = "";
    public string? Nickname { get; set; }
    public bool? Admin { get; set; }
    [JsonIgnore] public bool IsMe => UserId == "@me:local";
    [JsonIgnore] public bool IsAdmin => Admin == true;
}

public sealed class MembersResponse { public List<Member> Members { get; set; } = new(); }

public sealed class BridgeState
{
    public string StateEvent { get; set; } = "";
    public string? Error { get; set; }
    public string? Message { get; set; }
}

public sealed class StatusUser
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Avatar { get; set; } = "";
    public string? Mxid { get; set; }
}

public sealed class EngineStatus
{
    public bool LoggedIn { get; set; }
    public StatusUser? User { get; set; }
    public BridgeState? BridgeState { get; set; }
    public string UserAgent { get; set; } = "";
    public bool LoginInProgress { get; set; }
    public bool? SessionEnded { get; set; }
}

public sealed record ThemeStyle
{
    public List<string> Outgoing { get; set; } = new();
    public string? OutgoingText { get; set; }
    public List<string>? Incoming { get; set; }
    public string? IncomingText { get; set; }
    public List<string>? Background { get; set; }
    public string? BackgroundImage { get; set; }
    public string? Composer { get; set; }
    public string? ComposerInput { get; set; }
    public string? ComposerTint { get; set; }
    public string? TitleBar { get; set; }
    public string? TitleBarText { get; set; }
    public string? TitleBarTint { get; set; }
    public string? ReactionPill { get; set; }
    public string? SecondaryText { get; set; }
}

public sealed record ThemeInfo
{
    public string Fbid { get; set; } = "";
    public string Name { get; set; } = "";
    public List<string> Colors { get; set; } = new();
    public bool? Builtin { get; set; }
    public string? IconUrl { get; set; }
    public ThemeStyle? Light { get; set; }
    public ThemeStyle? Dark { get; set; }
}

public sealed class ThemesResponse { public List<ThemeInfo> Themes { get; set; } = new(); }

public sealed record Nickname
{
    public string UserId { get; set; } = "";
    [JsonPropertyName("nickname")] public string Nick { get; set; } = "";
}

public sealed class RoomSettings
{
    public string ThemeFbid { get; set; } = "";
    public ThemeInfo? Theme { get; set; }
    public string CustomEmoji { get; set; } = "";
    public string? BubbleColor { get; set; }
    public List<Nickname> Nicknames { get; set; } = new();
    public bool CanRename { get; set; }
    public bool Encrypted { get; set; }
    public string? ProfileUrl { get; set; }
    public string? ThreadUrl { get; set; }
    public bool? IsDm { get; set; }
    public string? DmUserId { get; set; }
    public bool? Blocked { get; set; }
    public bool? MessageRequest { get; set; }
    public long? DisappearSeconds { get; set; }
    public bool? IsAdmin { get; set; }
    public List<string>? Admins { get; set; }
    public bool? AdminsKnown { get; set; }
    public bool? CanChangePhoto { get; set; }
    public bool? CanDeleteForMe { get; set; }
    public bool? Left { get; set; }

    public RoomSettings Clone() => JsonSerializer.Deserialize<RoomSettings>(JsonSerializer.Serialize(this, Engine.Json), Engine.Json)!;
}
