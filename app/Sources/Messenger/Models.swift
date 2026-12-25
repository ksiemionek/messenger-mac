import Foundation

struct Room: Codable, Identifiable, Hashable {
    var roomId: String
    var name: String
    var avatar: String
    var isDm: Bool
    var dmUserId: String?
    var memberCount: Int
    var lastTs: Int64
    var lastPreview: String
    var lastSender: String
    var lastFromMe: Bool
    var unread: Int
    var markedUnread: Bool
    var mutedUntil: Int64
    var archived: Bool
    var myReadTs: Int64
    /// a message request waiting to be accepted
    var request: Bool?
    /// the emoji when the latest activity is someone's reaction to one of my messages
    var lastReaction: String?

    var id: String { roomId }
    var isRequest: Bool { request == true }
    var isUnread: Bool { unread > 0 || markedUnread }
    var isMuted: Bool { mutedUntil > Int64(Date().timeIntervalSince1970 * 1000) }
    var displayName: String { name.isEmpty ? String(localized: "Rozmowa") : name }
    var lastDate: Date { Date(timeIntervalSince1970: TimeInterval(lastTs) / 1000) }

    var previewLine: String {
        if lastPreview.isEmpty { return "" }
        // like the phone app: "Ala reacted 😍 to your message"
        if let r = lastReaction, !r.isEmpty {
            // the name only in groups; in a one-to-one chat it's the row's title
            let first = isDm ? "" : lastSender.split(separator: " ").first.map(String.init) ?? ""
            return first.isEmpty ? String(localized: "Zareagował(a) \(r) na Twoją wiadomość")
                                 : String(localized: "\(first) zareagował(a) \(r) na Twoją wiadomość")
        }
        if lastFromMe { return String(localized: "Ty: \(loc(lastPreview))") }
        if !isDm, !lastSender.isEmpty {
            let first = lastSender.split(separator: " ").first.map(String.init) ?? lastSender
            return "\(first): \(loc(lastPreview))"
        }
        return loc(lastPreview)
    }
}

struct RoomsResponse: Decodable { var rooms: [Room] }

struct MediaInfo: Codable, Hashable {
    var url: String
    var thumb: String?
    var mime: String?
    var name: String?
    var size: Int?
    var width: Int?
    var height: Int?
    var durationMs: Int?
    var gif: Bool?
}

struct ReplyPreview: Codable, Hashable {
    var eventId: String
    var senderName: String
    var fromMe: Bool
    var preview: String
    var deleted: Bool
}

struct Reaction: Codable, Hashable {
    var key: String
    var count: Int
    var senders: [String]
    var mine: Bool
    var myEventId: String?
    var users: [ReactionUser]?
}

struct ReactionUser: Codable, Hashable {
    var id: String
    var name: String
    var avatar: String
    var mine: Bool
}

struct LinkPreview: Codable, Hashable {
    var url: String
    var title: String?
    var description: String?
    var image: String?
}

struct Message: Codable, Identifiable, Hashable {
    var eventId: String
    var seq: Int64
    var ts: Int64
    var sender: String
    var senderName: String
    var senderAvatar: String
    var fromMe: Bool
    var kind: String
    var body: String
    var media: MediaInfo?
    var viewOnce: ViewOnceInfo?
    var location: String?
    var replyTo: ReplyPreview?
    var reactions: [Reaction]?
    var links: [LinkPreview]?
    var edited: Bool
    var deleted: Bool
    var status: String
    var error: String?

    var id: String { eventId }
    var date: Date { Date(timeIntervalSince1970: TimeInterval(ts) / 1000) }
    /// Messenger's own notes in the timeline ("X removed Y from the group", "X changed the photo").
    var isSystem: Bool {
        kind == "pin" || kind == "notice" && !body.hasPrefix("Failed to transfer") && !body.hasPrefix("Unsupported message")
    }
    var isOnlyEmoji: Bool {
        guard kind == "text", media == nil else { return false }
        // invisible joiners/selectors and spaces some clients add around an emoji don't count
        let t = String(String.UnicodeScalarView(body.unicodeScalars.filter {
            !["\u{200B}", "\u{200C}", "\u{2060}", "\u{FEFF}", "\u{FE0E}"].contains($0)
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.unicodeScalars.allSatisfy { s in
            s == "\u{200D}" || s == "\u{FE0F}" || (s.properties.isEmoji && s.value > 0xFF)
        }
    }
}

struct SearchResult: Decodable, Hashable, Identifiable {
    var roomId: String
    var message: Message
    var id: String { message.eventId }
}

struct SearchResponse: Decodable {
    var results: [SearchResult]
    /// every match in the chat, also the ones in later pages
    var total: Int?
    /// where the next page starts; missing after the last one
    var next: Int?
}

/// "Open this chat and scroll to that message", e.g. after picking a search result.
struct JumpRequest: Equatable {
    var roomID: String
    var eventID: String
    var ts: Int64
}

struct ReadReceipt: Codable, Hashable {
    var userId: String
    var ts: Int64
    var name: String
    var avatar: String
}

struct MessagesResponse: Decodable {
    var messages: [Message]
    var receipts: [ReadReceipt]
    var hasMoreLocal: Bool
}

struct Member: Codable, Hashable, Identifiable {
    var userId: String
    var name: String
    var avatar: String
    var nickname: String?
    var admin: Bool?
    var id: String { userId }
    var isMe: Bool { userId == "@me:local" }
    var isAdmin: Bool { admin == true }
}

struct MembersResponse: Decodable { var members: [Member] }

struct BridgeState: Codable, Hashable {
    var stateEvent: String
    var error: String?
    var message: String?
    var info: [String: JSONStringish]?
}

/// Accepts any scalar JSON value as a string (for the free-form "info" map).
struct JSONStringish: Codable, Hashable {
    var value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let n = try? c.decode(Double.self) { value = String(n) }
        else if let b = try? c.decode(Bool.self) { value = String(b) }
        else { value = "" }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

struct StatusUser: Codable, Hashable {
    var id: String
    var name: String
    var avatar: String
    var mxid: String?
}

struct EngineStatus: Decodable {
    var loggedIn: Bool
    var user: StatusUser?
    var bridgeState: BridgeState?
    var userAgent: String
    var loginInProgress: Bool
    var sessionEnded: Bool?
}

struct ThemeStyle: Codable, Hashable {
    var outgoing: [String]
    var outgoingText: String?
    var incoming: [String]?
    var incomingText: String?
    var background: [String]?
    var backgroundImage: String?
    var composer: String?
    var composerInput: String?
    var composerTint: String?
    var titleBar: String?
    var titleBarText: String?
    var titleBarTint: String?
    var reactionPill: String?
    var secondaryText: String?
}

struct ThemeInfo: Codable, Hashable, Identifiable {
    var fbid: String
    var name: String
    var colors: [String]
    var builtin: Bool?
    var iconUrl: String?
    var light: ThemeStyle?
    var dark: ThemeStyle?
    var id: String { fbid }
}

struct ThemesResponse: Decodable { var themes: [ThemeInfo] }

struct Nickname: Codable, Hashable {
    var userId: String
    var nickname: String
}

struct RoomSettings: Codable, Hashable {
    var themeFbid: String
    var theme: ThemeInfo?
    var customEmoji: String
    var bubbleColor: String?
    var nicknames: [Nickname]
    var pinned: [Message]?
    var canRename: Bool
    var encrypted: Bool
    var profileUrl: String?
    var threadUrl: String?
    // chat management
    var isDm: Bool?
    var dmUserId: String?
    var blocked: Bool?
    var messageRequest: Bool?
    var disappearSeconds: Int64?
    var isAdmin: Bool?
    var admins: [String]?
    var adminsKnown: Bool?
    var canChangePhoto: Bool?
    var canDeleteForMe: Bool?
    var left: Bool?
}
