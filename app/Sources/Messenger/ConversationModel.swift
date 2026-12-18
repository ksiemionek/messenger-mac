import Foundation
import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class ConversationModel {
    let roomID: String
    unowned let app: AppModel

    var messages: [Message] = []
    var receipts: [ReadReceipt] = []
    var members: [Member] = []
    var isLoaded = false
    var loadingOlder = false
    var reachedStart = false
    /// The loaded messages are a stretch of older history (after jumping to an old message), not the
    /// newest ones: newer ones load as the list is scrolled down, or all at once with the arrow button.
    var hasNewer = false
    /// bumps when a "Przypięto wiadomość. Zobacz wszystkie" line is clicked, to open the pinned list
    var pinsRequest = 0
    /// bumps when the loaded messages are swapped for the newest ones, so the list is built again at the bottom
    var listReset = 0
    var loadingNewer = false
    var draft = ""
    var replyTo: Message?
    var editing: Message?
    var sendError: String?
    var settings: RoomSettings?
    var settingsError: String?
    /// bumps when new messages arrive at the bottom so the view can autoscroll
    var bottomVersion = 0

    private var reloadTask: Task<Void, Never>?
    private var receiptsTask: Task<Void, Never>?
    private var typingSent = false
    private var typingTask: Task<Void, Never>?
    private let pageSize = 50
    private var askedForHistory = false

    init(roomID: String, app: AppModel) {
        self.roomID = roomID
        self.app = app
    }

    var path: String { "/api/rooms/\(roomID)" }

    /// Loads the messages if they aren't. A load that fails (the engine busy or still starting) is
    /// tried again for a while rather than left to the next event, which in a quiet chat may never
    /// come: the chat showed up empty until opened a second time.
    func activate() {
        guard !isLoaded, loadTask == nil else { return }
        loadTask = Task { [weak self] in
            for attempt in 0..<20 {
                guard let self, !Task.isCancelled else { return }
                await self.reload()
                if self.isLoaded { break }
                try? await Task.sleep(for: .milliseconds(min(250 * (attempt + 1), 2000)))
            }
            self?.loadTask = nil
        }
    }
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    /// Drops the loaded messages to save memory; `activate()` loads them again.
    func releaseMessages() {
        loadTask?.cancel()
        loadTask = nil
        reloadTask?.cancel()
        receiptsTask?.cancel()
        messages = []
        receipts = []
        isLoaded = false
        reachedStart = false
        hasNewer = false
    }

    func reload() async {
        if hasNewer {
            // a stretch of old history is on screen: new messages come in when it's scrolled down
            if let r = try? await Engine.shared.request("GET", path + "/messages", query: ["limit": "1"], as: MessagesResponse.self) { receipts = r.receipts }
            return
        }
        do {
            let resp = try await Engine.shared.request("GET", path + "/messages", query: ["limit": String(pageSize)], as: MessagesResponse.self)
            let hadMessages = !messages.isEmpty
            let latest = resp.messages.uniqued
            // only the newest page is fetched again; older messages already loaded stay, so a long scroll
            // back (or a jump to an old message) isn't thrown away by the next incoming message
            if let first = latest.first, let i = messages.firstIndex(where: { $0.eventId == first.eventId }) {
                messages = Array(messages[..<i]) + latest
            } else {
                messages = latest
            }
            receipts = resp.receipts
            isLoaded = true
            if !hadMessages { bottomVersion += 1 }
            if members.isEmpty { await loadMembers() }
            if settings == nil { await loadSettings() }
            if messages.count < 15 && !reachedStart { await loadOlder() }
            // an old one-to-one chat opened before its history came: ask Messenger for it once
            if messages.isEmpty && !askedForHistory,
               let room = app.rooms.first(where: { $0.roomId == roomID }), room.isDm, let user = room.dmUserId {
                askedForHistory = true
                _ = try? await Engine.shared.post("/api/chats/dm", ["user_id": user, "existing": true], timeout: 60)
            }
        } catch {
            // engine not ready yet; will retry on next event
        }
    }

    func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    func scheduleReceiptsReload() {
        receiptsTask?.cancel()
        receiptsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            if let resp = try? await Engine.shared.request("GET", self.path + "/messages", query: ["limit": "1"], as: MessagesResponse.self) {
                self.receipts = resp.receipts
            }
        }
    }

    func loadMembers() async {
        if let resp = try? await Engine.shared.request("GET", path + "/members", as: MembersResponse.self) {
            members = resp.members
        }
    }

    func memberName(_ userID: String) -> String {
        nickname(userID) ?? members.first { $0.userId == userID }?.name ?? ""
    }

    func loadOlder() async {
        guard !loadingOlder, !reachedStart else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        func fetchLocal() async -> [Message] {
            var q = ["limit": String(pageSize)]
            if let first = messages.first {
                q["before_ts"] = String(first.ts)
                q["before_seq"] = String(first.seq)
            }
            return (try? await Engine.shared.request("GET", path + "/messages", query: q, as: MessagesResponse.self))?.messages ?? []
        }
        var older = await fetchLocal()
        if older.count < pageSize {
            // ask Messenger for more history
            let resp = try? await Engine.shared.post(path + "/backfill", timeout: 60)
            let more = await fetchLocal()
            if more.count > older.count { older = more }
            if resp?["done"]?.bool == true && more.count < pageSize { reachedStart = more.isEmpty || older.count < pageSize }
            if resp == nil && older.isEmpty { reachedStart = true }
        }
        let existing = Set(messages.map(\.eventId))
        let fresh = older.uniqued.filter { !existing.contains($0.eventId) }
        if fresh.isEmpty, older.count < pageSize { reachedStart = true }
        messages.insert(contentsOf: fresh, at: 0)
    }

    // MARK: - chat settings (synced with Messenger)

    func theme(_ scheme: ColorScheme) -> ChatTheme { ChatTheme.from(settings, scheme: scheme) }
    var quickEmoji: String {
        let e = settings?.customEmoji ?? ""
        return e.isEmpty ? "👍" : e
    }

    func nickname(_ userID: String) -> String? {
        settings?.nicknames.first { $0.userId == userID }?.nickname
    }

    /// Name to show for a sender: their nickname in this chat, else the profile name.
    func displayName(_ userID: String, fallback: String) -> String {
        nickname(userID) ?? fallback
    }

    /// Makes `eventID` one of the loaded messages, for jumping to it (a search result, a pinned message,
    /// a reply). One not loaded yet is shown with a page of messages around it instead of everything since:
    /// loading thousands of rows to reach an old message made the whole app crawl.
    func loadUntil(_ eventID: String, ts: Int64) async -> Bool {
        for _ in 0..<60 where !isLoaded { try? await Task.sleep(for: .milliseconds(50)) }
        if messages.contains(where: { $0.eventId == eventID }) { return true }
        let before = (try? await Engine.shared.request("GET", path + "/messages",
            query: ["limit": "40", "before_ts": String(ts + 1), "before_seq": "0"], as: MessagesResponse.self))?.messages.uniqued ?? []
        guard before.contains(where: { $0.eventId == eventID }), let last = before.last else { return false }
        let after = (try? await Engine.shared.request("GET", path + "/messages",
            query: ["limit": String(pageSize), "after_ts": String(last.ts), "after_seq": String(last.seq)], as: MessagesResponse.self))?.messages.uniqued ?? []
        let ids = Set(before.map(\.eventId))
        messages = before + after.filter { !ids.contains($0.eventId) }
        hasNewer = after.count >= pageSize
        reachedStart = false
        return true
    }

    /// Loads the messages after the loaded stretch of old history, as it's scrolled to its end.
    func loadNewer() async {
        guard hasNewer, !loadingNewer, let last = messages.last else { return }
        loadingNewer = true
        defer { loadingNewer = false }
        guard let newer = (try? await Engine.shared.request("GET", path + "/messages",
            query: ["limit": String(pageSize), "after_ts": String(last.ts), "after_seq": String(last.seq)], as: MessagesResponse.self))?.messages.uniqued
        else { return }
        let ids = Set(messages.map(\.eventId))
        messages.append(contentsOf: newer.filter { !ids.contains($0.eventId) })
        if newer.count < pageSize { hasNewer = false }
    }

    /// Back from old history to the newest messages (the arrow button, or sending something).
    func returnToLatest() async {
        hasNewer = false
        if let resp = try? await Engine.shared.request("GET", path + "/messages", query: ["limit": String(pageSize)], as: MessagesResponse.self) {
            messages = resp.messages.uniqued
            receipts = resp.receipts
            reachedStart = false
            listReset += 1
        }
    }

    /// One page of the messages containing `text`, newest first.
    func search(_ text: String, from offset: Int = 0) async -> SearchResponse? {
        try? await Engine.shared.request("GET", "/api/search", query: ["q": text, "room": roomID, "limit": "100", "offset": String(offset)], as: SearchResponse.self)
    }

    func loadSettings() async {
        if let s = try? await Engine.shared.request("GET", path + "/settings", as: RoomSettings.self) {
            settings = s
        }
    }

    private func settingsAction(_ sub: String, _ body: [String: Any], optimistic: (inout RoomSettings) -> Void) {
        let before = settings
        if var s = settings { optimistic(&s); settings = s }
        settingsError = nil
        Task {
            do {
                try await Engine.shared.post(path + sub, body)
                await loadSettings()
            } catch {
                settings = before
                settingsError = error.localizedDescription
            }
        }
    }

    func isPinned(_ msg: Message) -> Bool {
        settings?.pinned?.contains { $0.eventId == msg.eventId } ?? false
    }

    /// Pins or unpins a message for everyone in the chat, like the phone's "Pin".
    func setPinned(_ msg: Message, _ pin: Bool) {
        settingsAction("/pin", ["event_id": msg.eventId, "pin": pin]) { s in
            var list = s.pinned ?? []
            list.removeAll { $0.eventId == msg.eventId }
            if pin { list.insert(msg, at: 0) }
            s.pinned = list
        }
    }

    func setTheme(_ t: ThemeInfo) {
        settingsAction("/theme", ["fbid": t.fbid]) { $0.themeFbid = t.fbid; $0.theme = t }
    }

    func setQuickEmoji(_ e: String) {
        settingsAction("/emoji", ["emoji": e]) { $0.customEmoji = e }
    }

    func setNickname(_ userID: String, _ nick: String) {
        let n = nick.trimmingCharacters(in: .whitespacesAndNewlines)
        settingsAction("/nickname", ["user_id": userID, "nickname": n]) { s in
            s.nicknames.removeAll { $0.userId == userID }
            if !n.isEmpty { s.nicknames.append(Nickname(userId: userID, nickname: n)) }
        }
    }

    func rename(_ name: String) {
        settingsAction("/rename", ["name": name]) { _ in }
    }

    // MARK: - live updates

    func handleEvent(eventID: String, sender: String?) {
        Task {
            guard let msg = try? await Engine.shared.request("GET", "/api/messages/\(eventID)", as: Message.self) else { return }
            upsert(msg)
            if !msg.fromMe, app.selectedRoomID == roomID, NSApp.isActive {
                app.markRead(roomID)
            }
        }
    }

    private func upsert(_ msg: Message) {
        if let i = messages.firstIndex(where: { $0.eventId == msg.eventId }) {
            messages[i] = msg
            return
        }
        if hasNewer, let last = messages.last, (msg.ts, msg.seq) > (last.ts, last.seq) {
            // newer than the stretch of old history on screen: it comes in with the rest when scrolled
            // down, except my own message, which takes the chat back to the newest messages
            if msg.fromMe { Task { await returnToLatest() } }
            return
        }
        // insert keeping (ts, seq) order; new messages almost always go last
        let idx = messages.lastIndex { ($0.ts, $0.seq) < (msg.ts, msg.seq) }.map { $0 + 1 } ?? 0
        messages.insert(msg, at: idx)
        if idx == messages.count - 1 { bottomVersion += 1 }
    }

    func updateStatus(eventID: String, status: String, error: String?) {
        if let i = messages.firstIndex(where: { $0.eventId == eventID }) {
            messages[i].status = status
            messages[i].error = error
        }
    }

    // MARK: - actions

    /// Attachments waiting in the composer (pasted, dropped or picked), sent with the next Enter.
    var pending: [URL] = []

    func addPending(_ urls: [URL]) {
        for u in urls where !pending.contains(u) { pending.append(u) }
    }

    var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty
    }

    // MARK: - @ mentions

    /// people picked from the @ suggestions since the draft was last sent
    var mentioned: [Member] = []
    var mentionIndex = 0

    /// the "@abc" being typed at the end of the draft, in a group chat
    var mentionQuery: String? {
        guard members.count > 2, let at = draft.lastIndex(of: "@") else { return nil }
        if at > draft.startIndex, !draft[draft.index(before: at)].isWhitespace { return nil }
        let q = draft[draft.index(after: at)...]
        guard q.count <= 30, !q.contains("\n"), q.filter({ $0 == " " }).count <= 2 else { return nil }
        return String(q)
    }

    var mentionSuggestions: [Member] {
        guard let q = mentionQuery else { return [] }
        let me = app.status?.user?.mxid
        let others = members.filter { $0.userId != me && !$0.userId.hasPrefix("@me:") }
        let hits = q.isEmpty ? others : others.filter { mentionName($0).looselyContains(q) }
        return Array(hits.sorted { mentionName($0).localizedCompare(mentionName($1)) == .orderedAscending }.prefix(6))
    }

    func mentionName(_ m: Member) -> String {
        let n = nickname(m.userId) ?? m.name
        return n.isEmpty ? String(localized: "Użytkownik") : n
    }

    func pickMention(_ m: Member) {
        guard let at = draft.lastIndex(of: "@") else { return }
        draft = String(draft[..<at]) + "@" + mentionName(m) + " "
        if !mentioned.contains(m) { mentioned.append(m) }
        mentionIndex = 0
    }

    func send() {
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if UserDefaults.standard.bool(forKey: PrefKey.emoticons) { text = Emoticons.replace(text) }
        if !pending.isEmpty && editing == nil {
            let files = pending
            pending = []
            sendFiles(files)
        }
        guard !text.isEmpty else { return }
        draft = ""
        stopTyping()
        if let editing {
            self.editing = nil
            Task {
                do { try await Engine.shared.post(path + "/edit", ["event_id": editing.eventId, "text": text]) }
                catch { sendError = error.localizedDescription }
            }
            return
        }
        var body: [String: Any] = ["text": text]
        let tagged = mentioned.filter { text.contains("@" + mentionName($0)) }
        if !tagged.isEmpty { body["mentions"] = tagged.map { ["user_id": $0.userId, "name": mentionName($0)] } }
        mentioned = []
        if let replyTo { body["reply_to"] = replyTo.eventId }
        replyTo = nil
        Task {
            do { try await Engine.shared.post(path + "/send", body) }
            catch { sendError = error.localizedDescription }
        }
    }

    func sendLike(_ emoji: String = "👍") {
        Task { try? await Engine.shared.post(path + "/send", ["text": emoji]) }
    }

    func sendFiles(_ urls: [URL]) {
        let reply = replyTo?.eventId
        replyTo = nil
        for url in urls {
            Task {
                do { try await Engine.shared.upload(roomID: roomID, fileURL: url, replyTo: reply) }
                catch { sendError = error.localizedDescription }
            }
        }
    }

    func sendVoice(_ clip: VoiceRecorder.Clip) {
        let reply = replyTo?.eventId
        replyTo = nil
        let waveform = (try? JSONSerialization.data(withJSONObject: clip.waveform)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        Task {
            do {
                try await Engine.shared.upload(roomID: roomID, fileURL: clip.url, replyTo: reply,
                                               extra: ["voice": "1", "duration_ms": String(clip.durationMs), "waveform": waveform])
            } catch { sendError = error.localizedDescription }
            try? FileManager.default.removeItem(at: clip.url)
        }
    }

    /// Sends a sticker or GIF seen earlier, by forwarding the message it came in.
    func sendAgain(eventID: String) {
        Task {
            do { try await Engine.shared.post(path + "/forward", ["event_id": eventID]) }
            catch { sendError = error.localizedDescription }
        }
    }

    func react(_ msg: Message, _ key: String) {
        Task { try? await Engine.shared.post(path + "/react", ["event_id": msg.eventId, "key": key]) }
    }

    func delete(_ msg: Message) {
        Task { try? await Engine.shared.post(path + "/redact", ["event_id": msg.eventId]) }
    }

    func startEditing(_ msg: Message) {
        replyTo = nil
        editing = msg
        draft = msg.body
    }

    func draftChanged() {
        guard !draft.isEmpty else { stopTyping(); return }
        if !typingSent {
            typingSent = true
            Task { try? await Engine.shared.post(path + "/typing", ["typing": true]) }
        }
        typingTask?.cancel()
        typingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.stopTyping()
        }
    }

    private func stopTyping() {
        typingTask?.cancel()
        if typingSent {
            typingSent = false
            Task { try? await Engine.shared.post(path + "/typing", ["typing": false]) }
        }
    }

    /// Receipts to show under a given message: users whose read position is at/after it but before the next one.
    func readers(after index: Int) -> [ReadReceipt] {
        guard index < messages.count else { return [] }
        let msg = messages[index]
        let nextTS = index + 1 < messages.count ? messages[index + 1].ts : Int64.max
        return effectiveReceipts.filter { $0.ts >= msg.ts && $0.ts < nextTS }.sorted { $0.ts < $1.ts }
    }

    /// Everyone but the sender whose read position is at or after this message, earliest reader first
    /// (shown when the message is clicked, like the phone's "Seen by").
    func seenBy(_ index: Int) -> [ReadReceipt] {
        guard index < messages.count else { return [] }
        let msg = messages[index]
        var seen = effectiveReceipts.filter { $0.ts >= msg.ts && $0.userId != msg.sender && !$0.userId.hasPrefix("@me:") }
        // whoever wrote after it has seen it too, receipt or not
        var ids = Set(seen.map(\.userId))
        for m in messages[(index + 1)...] where !m.fromMe && !m.isSystem && m.sender != msg.sender && ids.insert(m.sender).inserted {
            seen.append(ReadReceipt(userId: m.sender, ts: m.ts, name: m.senderName, avatar: m.senderAvatar))
        }
        return seen.sorted { $0.ts < $1.ts }
    }

    @ObservationIgnored private var receiptsCache: (key: String, value: [ReadReceipt])?

    /// Read positions moved forward to each person's own newest message, or the newest one they reacted
    /// to: someone who wrote or reacted has obviously seen everything up to there, so their avatar sits
    /// under it even when Facebook's receipt lags behind.
    private var effectiveReceipts: [ReadReceipt] {
        // reactions land on older messages without changing the last one, so they're part of the key
        // (the newest few are enough: a reaction further back can't move anyone's position)
        let reacted = messages.suffix(60).reduce(into: Hasher()) { $0.combine($1.reactions) }.finalize()
        let key = "\(messages.count)|\(messages.last?.eventId ?? "")|\(receipts.hashValue)|\(reacted)"
        if let c = receiptsCache, c.key == key { return c.value }
        var lastSeen: [String: Int64] = [:]
        var reactors: [String: ReactionUser] = [:]
        for m in messages where !m.deleted {
            lastSeen[m.sender] = max(lastSeen[m.sender] ?? 0, m.ts)
            for r in m.reactions ?? [] {
                for u in r.users ?? [] where !u.mine {
                    lastSeen[u.id] = max(lastSeen[u.id] ?? 0, m.ts)
                    reactors[u.id] = u
                }
            }
        }
        var value = receipts.map { r -> ReadReceipt in
            var r = r
            if let seen = lastSeen[r.userId], seen > r.ts { r.ts = seen }
            return r
        }
        // someone with no receipt at all who reacted has still seen it
        let known = Set(receipts.map(\.userId))
        for (id, u) in reactors where !known.contains(id) && !id.hasPrefix("@me:") {
            value.append(ReadReceipt(userId: id, ts: lastSeen[id] ?? 0, name: u.name, avatar: u.avatar))
        }
        receiptsCache = (key, value)
        return value
    }
}

extension Array where Element == Message {
    /// The engine now and then hands back the same message twice. The list is keyed by event id, and a
    /// repeated id leaves the lazy stack with a blank hole where the row should be; at the bottom of a
    /// chat that hole is all that's on screen, and the chat looked empty until a new message moved it on.
    var uniqued: [Message] {
        var seen = Set<String>()
        return filter { seen.insert($0.eventId).inserted }
    }
}
