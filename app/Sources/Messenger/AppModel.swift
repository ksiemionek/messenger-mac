import Foundation
import AppKit
import Observation

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case starting
        case needsLogin
        case pin
        case ready
        case failed(String)
    }

    var phase: Phase = .starting
    var status: EngineStatus?
    var rooms: [Room] = []
    var selectedRoomID: String? {
        didSet {
            if let id = selectedRoomID {
                conversation(for: id).activate()
                trimConversations(keeping: id)
            }
            // reopened on the next launch
            if selectedRoomID != oldValue { UserDefaults.standard.set(selectedRoomID, forKey: PrefKey.lastRoom) }
        }
    }
    /// the chat that was open when the app quit is opened again once the chat list first loads
    @ObservationIgnored private var restoredLastRoom = false
    var search = "" { didSet { if search != oldValue { scheduleMessageSearch() } } }
    /// messages matching `search`, newest first, from all chats
    var messageResults: [SearchResult] = []
    var searchingMessages = false
    /// people on Messenger matching `search`, for chats not on this Mac yet (older ones aren't synced)
    var peopleResults: [Person] = []
    @ObservationIgnored private var messageSearchTask: Task<Void, Never>?
    /// set when a search result is opened; the conversation scrolls to it once shown
    var pendingJump: JumpRequest?
    /// photo shown full-window over the app (media path), nil when closed
    var viewerImage: String?
    /// the view-once photo or video on screen
    var viewingOnce: Message?
    var showArchived = false { didSet { if showArchived { showRequests = false; unreadOnly = false } } }
    /// message picked for "Przekaż…"; shows the forward sheet while set
    var forwarding: Message?
    /// shows the "Nowa wiadomość" sheet
    var composingNew = false
    /// people to start the new-chat sheet with ("create a group with…")
    var composePreset: [Person] = []
    /// the chat list shows message requests instead of the inbox
    var showRequests = false { didSet { if showRequests { showArchived = false; unreadOnly = false } } }
    /// the "Nieprzeczytane" tab: only chats with unread messages
    var unreadOnly = false { didSet { if unreadOnly { showRequests = false } } }
    var loginError: String?
    var loginBusy = false
    /// Facebook ended the session; the login screen explains that chats are kept
    var sessionExpired = false
    /// room → (user → expiry)
    var typing: [String: [String: (name: String, until: Date)]] = [:]
    var wsConnected = false

    private var conversations: [String: ConversationModel] = [:]
    /// most recently opened chats first; only these keep their messages in memory
    @ObservationIgnored private var recentRooms: [String] = []
    private let keptConversations = 6
    private var listenTask: Task<Void, Never>?
    private var roomsReloadTask: Task<Void, Never>?

    var selectedRoom: Room? { rooms.first { $0.roomId == selectedRoomID } }

    /// Chats hidden from the list (room → time of their last message then). Only on this Mac; a newer
    /// message, from anyone, brings the chat back. Search still finds them.
    var hiddenChats: [String: Int64] = (UserDefaults.standard.dictionary(forKey: PrefKey.hiddenChats) as? [String: Int64]) ?? [:] {
        didSet { UserDefaults.standard.set(hiddenChats, forKey: PrefKey.hiddenChats) }
    }

    func isHidden(_ room: Room) -> Bool {
        guard let at = hiddenChats[room.roomId] else { return false }
        return room.lastTs <= at
    }

    func hideChat(_ room: Room) {
        hiddenChats[room.roomId] = room.lastTs
        if selectedRoomID == room.roomId { selectedRoomID = nil }
        updateBadge()
    }

    /// forgets hidden chats that have had a new message since
    private func pruneHidden() {
        let stale = hiddenChats.filter { id, at in rooms.first { $0.roomId == id }.map { $0.lastTs > at } ?? false }
        if !stale.isEmpty { for id in stale.keys { hiddenChats[id] = nil } }
    }

    var filteredRooms: [Room] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return rooms.filter { room in
            if !q.isEmpty { return room.displayName.lowercased().contains(q) || room.lastPreview.lowercased().contains(q) }
            if showRequests { return room.isRequest }
            if isHidden(room) && room.roomId != selectedRoomID { return false }
            if unreadOnly && !showArchived && !room.isUnread && room.roomId != selectedRoomID { return false }
            return room.archived == showArchived && !room.isRequest
        }
    }

    private func scheduleMessageSearch() {
        messageSearchTask?.cancel()
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else {
            messageResults = []
            peopleResults = []
            searchingMessages = false
            return
        }
        searchingMessages = true
        messageSearchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let resp = try? await Engine.shared.request("GET", "/api/search", query: ["q": q, "limit": "60"], as: SearchResponse.self)
            guard !Task.isCancelled else { return }
            messageResults = resp?.results ?? []
            searchingMessages = false
            let people = (try? await searchPeople(q)) ?? []
            guard !Task.isCancelled else { return }
            // the ones whose chat already shows in the list above are left out
            let shown = Set(filteredRooms.compactMap(\.dmUserId))
            peopleResults = people.filter { !shown.contains($0.mxid) && !shown.contains($0.id) }
        }
    }

    func open(_ result: SearchResult) {
        pendingJump = JumpRequest(roomID: result.roomId, eventID: result.message.eventId, ts: result.message.ts)
        selectedRoomID = result.roomId
    }

    var connectionLabel: String? {
        guard let s = status?.bridgeState?.stateEvent else { return nil }
        switch s {
        case "CONNECTED", "BACKFILLING": return nil
        case "CONNECTING": return "Łączenie…"
        case "TRANSIENT_DISCONNECT": return "Brak połączenia – ponawiam…"
        case "BAD_CREDENTIALS": return "Sesja wygasła – zaloguj się ponownie"
        case "UNKNOWN_ERROR": return "Problem z połączeniem"
        default: return nil
        }
    }

    /// Called when the window is closed: the app keeps running for notifications,
    /// so drop everything that's only needed for display and hand the memory back to the system.
    func trimMemory() {
        for c in conversations.values { c.releaseMessages() }
        recentRooms.removeAll()
        ImageCache.shared.removeAll()
        scheduleMemoryRelief()
    }

    @ObservationIgnored private var reliefTask: Task<Void, Never>?

    /// SwiftUI churns through a lot of short-lived allocations; the freed pages stay counted against the
    /// app until malloc is asked to give them back. Do that a few seconds after things settle.
    func scheduleMemoryRelief() {
        reliefTask?.cancel()
        reliefTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }

    /// Frees the message lists of chats not opened recently. Drafts, pending attachments and
    /// settings stay; the messages reload from the local database when the chat is opened again.
    private func trimConversations(keeping roomID: String) {
        defer { scheduleMemoryRelief() }
        recentRooms.removeAll { $0 == roomID }
        recentRooms.insert(roomID, at: 0)
        guard recentRooms.count > keptConversations else { return }
        for id in recentRooms.dropFirst(keptConversations) {
            conversations[id]?.releaseMessages()
        }
        recentRooms.removeLast(recentRooms.count - keptConversations)
    }

    func conversation(for roomID: String) -> ConversationModel {
        if let c = conversations[roomID] { return c }
        let c = ConversationModel(roomID: roomID, app: self)
        conversations[roomID] = c
        return c
    }

    // MARK: - lifecycle

    static let shared = AppModel()
    @ObservationIgnored private var bootStarted = false

    /// Starts the engine once, from whichever comes first: app launch or the window appearing.
    func startIfNeeded() {
        guard !bootStarted else { return }
        bootStarted = true
        Task { await boot() }
    }

    func boot() async {
        phase = .starting
        do {
            _ = try await Engine.shared.start()
            try await refreshStatus()
            if status?.loggedIn == true && status?.sessionEnded == true {
                await sessionDidEnd()
            } else if status?.loggedIn == true {
                phase = .ready
                await reloadRooms()
            } else {
                phase = .needsLogin
            }
            startListening()
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func refreshStatus() async throws {
        status = try await Engine.shared.request("GET", "/api/status", as: EngineStatus.self)
    }

    private func startListening() {
        listenTask?.cancel()
        listenTask = Task { [weak self] in
            for await (type, data) in Engine.shared.events() {
                guard let self else { return }
                self.handle(type: type, data: data)
            }
        }
    }

    // MARK: - login

    func submitCookies(_ cookies: [String: String]) async {
        loginBusy = true
        loginError = nil
        defer { loginBusy = false }
        do {
            let resp = try await Engine.shared.post("/api/login/cookies", ["cookies": cookies], timeout: 120)
            await handleLoginResponse(resp)
        } catch {
            loginError = error.localizedDescription
        }
    }

    func submitPIN(_ pin: String) async {
        loginBusy = true
        loginError = nil
        defer { loginBusy = false }
        do {
            let resp = try await Engine.shared.post("/api/login/pin", ["pin": pin], timeout: 180)
            await handleLoginResponse(resp)
        } catch {
            loginError = error.localizedDescription
        }
    }

    private func handleLoginResponse(_ resp: JSONValue) async {
        switch resp["type"]?.string {
        case "complete":
            sessionExpired = false
            try? await refreshStatus()
            phase = .ready
            await reloadRooms()
        case "pin":
            phase = .pin
        default:
            loginError = String(localized: "Nieoczekiwana odpowiedź logowania")
        }
    }

    /// Facebook ended this app's session (e.g. it was logged out from another device):
    /// go back to the login screen, keeping chats, so the user can sign in again.
    func sessionDidEnd() async {
        guard !sessionExpired else { return }
        sessionExpired = true
        // the web view still holds the dead session cookies; without clearing them it would resubmit them
        await LoginWebView.clearWebsiteData(keepDevice: true)
        phase = .needsLogin
    }

    func logout() async {
        _ = try? await Engine.shared.post("/api/logout")
        rooms = []
        conversations = [:]
        selectedRoomID = nil
        try? await refreshStatus()
        await LoginWebView.clearWebsiteData()
        phase = .needsLogin
        updateBadge()
    }

    // MARK: - rooms

    func reloadRooms() async {
        guard let resp = try? await Engine.shared.request("GET", "/api/rooms", as: RoomsResponse.self) else { return }
        rooms = resp.rooms.sorted { $0.lastTs > $1.lastTs }
        updateBadge()
        if !restoredLastRoom && !rooms.isEmpty {
            restoredLastRoom = true
            if selectedRoomID == nil, let last = UserDefaults.standard.string(forKey: PrefKey.lastRoom),
               rooms.contains(where: { $0.roomId == last }) {
                selectedRoomID = last
            }
        }
    }

    func scheduleRoomsReload(delay: Duration = .milliseconds(250)) {
        roomsReloadTask?.cancel()
        roomsReloadTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.reloadRooms()
        }
    }

    func updateBadge() {
        pruneHidden()
        let n = rooms.filter { $0.isUnread && !$0.isMuted && !$0.archived && !$0.isRequest && !isHidden($0) }.count
        NSApp.dockTile.badgeLabel = n > 0 && UserDefaults.standard.bool(forKey: PrefKey.notifBadge) ? String(n) : nil
    }

    /// The chat is open in a window that has the focus. Behind another app, minimised or closed it isn't being
    /// looked at, so what arrives stays unread.
    func isLooking(at roomID: String) -> Bool {
        NSApp.isActive && NSApp.keyWindow != nil && selectedRoomID == roomID
    }

    func markRead(_ roomID: String) {
        if let i = rooms.firstIndex(where: { $0.roomId == roomID }), rooms[i].isUnread {
            rooms[i].unread = 0
            rooms[i].markedUnread = false
            updateBadge()
        }
        Task { _ = try? await Engine.shared.post("/api/rooms/\(roomID)/read") }
    }

    func markUnread(_ roomID: String) {
        if let i = rooms.firstIndex(where: { $0.roomId == roomID }) {
            rooms[i].markedUnread = true
            updateBadge()
        }
        Task { _ = try? await Engine.shared.post("/api/rooms/\(roomID)/unread") }
    }

    func setMuted(_ roomID: String, _ muted: Bool, minutes: Int = 0) {
        Task {
            _ = try? await Engine.shared.post("/api/rooms/\(roomID)/mute", ["muted": muted, "minutes": minutes])
            await reloadRooms()
        }
    }

    var themes: [ThemeInfo] = []

    func loadThemes() async {
        if let r = try? await Engine.shared.request("GET", "/api/themes", as: ThemesResponse.self) {
            themes = r.themes
        }
    }

    func typingNames(in roomID: String) -> [String] {
        let now = Date()
        return (typing[roomID] ?? [:]).values.filter { $0.until > now }.map(\.name)
    }

    // MARK: - live events

    private func handle(type: String, data: [String: Any]) {
        let roomID = data["room_id"] as? String
        switch type {
        case "ws_connected":
            wsConnected = true
            Task {
                try? await refreshStatus()
                // it may have been announced before anyone was listening
                if status?.sessionEnded == true, phase == .ready { await sessionDidEnd(); return }
                await reloadRooms()
                for c in conversations.values where c.isLoaded { await c.reload() }
            }
        case "event":
            guard let roomID, let eventID = data["event_id"] as? String else { return }
            scheduleRoomsReload()
            if let c = conversations[roomID], c.isLoaded {
                c.handleEvent(eventID: eventID, sender: data["sender"] as? String)
            }
            if let sender = data["sender"] as? String {
                typing[roomID]?[sender] = nil
            }
            let visible = isLooking(at: roomID)
            let reaction = data["reaction"] as? String
            // a reaction to my message in the chat being looked at is seen right away (muted or not)
            if reaction != nil, visible { markRead(roomID) }
            if data["notify"] as? Bool == true {
                if !visible {
                    Notifier.shared.post(
                        roomID: roomID,
                        roomName: data["room_name"] as? String ?? "",
                        isDM: data["is_dm"] as? Bool ?? true,
                        sender: data["sender_name"] as? String ?? "",
                        preview: reaction.map { String(localized: "Zareagował(a) \($0) na Twoją wiadomość") } ?? data["preview"] as? String ?? ""
                    )
                }
            }
        case "room_changed":
            scheduleRoomsReload()
            if let roomID, data["backfill"] as? Bool == true, let c = conversations[roomID], c.isLoaded {
                c.scheduleReload()
            }
        case "room_settings":
            scheduleRoomsReload()
            if let roomID, let c = conversations[roomID] {
                Task { await c.loadSettings() }
                if c.isLoaded { c.scheduleReload() }
                Task { await c.loadMembers() }
            }
        case "themes_changed":
            Task { await loadThemes() }
        case "room_deleted":
            scheduleRoomsReload()
        case "profile":
            scheduleRoomsReload(delay: .seconds(1))
        case "message_status":
            if let roomID, let eventID = data["event_id"] as? String {
                conversations[roomID]?.updateStatus(eventID: eventID, status: data["status"] as? String ?? "sent", error: data["error"] as? String)
            }
        case "receipt":
            guard let roomID else { return }
            if data["user_id"] as? String == "@me:local" {
                scheduleRoomsReload()
            } else {
                conversations[roomID]?.scheduleReceiptsReload()
            }
        case "typing":
            guard let roomID, let user = data["user_id"] as? String, user != "@me:local" else { return }
            let isTyping = data["typing"] as? Bool ?? false
            if isTyping {
                let ms = (data["timeout_ms"] as? Double) ?? 15000
                let name = conversations[roomID]?.memberName(user) ?? ""
                typing[roomID, default: [:]][user] = (name, Date().addingTimeInterval(ms / 1000))
                Task {
                    try? await Task.sleep(for: .milliseconds(Int(ms) + 200))
                    if let entry = self.typing[roomID]?[user], entry.until <= Date() { self.typing[roomID]?[user] = nil }
                }
            } else {
                typing[roomID]?[user] = nil
            }
        case "bridge_state":
            Task {
                try? await refreshStatus()
                if status?.sessionEnded == true, phase == .ready { await sessionDidEnd() }
            }
        case "logged_out":
            phase = .needsLogin
        default:
            break
        }
    }
}
