import SwiftUI

/// A person found on Messenger, to start a chat or group with.
struct Person: Decodable, Hashable, Identifiable {
    var id: String
    var mxid: String
    var name: String
    var avatar: String
    var roomId: String?
}

private struct PeopleResponse: Decodable { var results: [Person] }

extension AppModel {
    func forward(_ msg: Message, to roomID: String) async throws {
        try await Engine.shared.post("/api/rooms/\(roomID)/forward", ["event_id": msg.eventId])
    }

    func searchPeople(_ q: String) async throws -> [Person] {
        try await Engine.shared.request("GET", "/api/people", query: ["q": q], as: PeopleResponse.self).results
    }

    /// Opens the chat with `person`, creating it on Messenger if needed, and selects it.
    /// `existing`: a chat found by search, fetched without being created (and bumped) on Messenger.
    func openDM(with person: Person, existing: Bool = false) async throws {
        if let existing = rooms.first(where: { $0.isDm && ($0.dmUserId == person.mxid || $0.dmUserId == person.id) }) {
            selectedRoomID = existing.roomId
            return
        }
        let resp = try await Engine.shared.post("/api/chats/dm", ["user_id": person.mxid.isEmpty ? person.id : person.mxid, "existing": existing], timeout: 60)
        guard let roomID = resp["room_id"]?.string else { return }
        await openNewRoom(roomID)
    }

    func createGroup(with people: [Person], name: String) async throws {
        let ids = people.map { $0.mxid.isEmpty ? $0.id : $0.mxid }
        let resp = try await Engine.shared.post("/api/chats/group", ["user_ids": ids, "name": name], timeout: 90)
        guard let roomID = resp["room_id"]?.string else { return }
        await openNewRoom(roomID)
    }

    /// A chat that was just created may take a moment to show up in the list.
    private func openNewRoom(_ roomID: String) async {
        for _ in 0..<20 {
            await reloadRooms()
            if rooms.contains(where: { $0.roomId == roomID }) { break }
            try? await Task.sleep(for: .milliseconds(300))
        }
        showArchived = false
        showRequests = false
        search = ""
        selectedRoomID = roomID
    }
}

extension String {
    /// case- and accent-insensitive "contains", with ł treated as l
    func looselyContains(_ q: String) -> Bool {
        let fold: (String) -> String = { $0.replacingOccurrences(of: "ł", with: "l").replacingOccurrences(of: "Ł", with: "L") }
        return fold(self).range(of: fold(q), options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

// MARK: - forwarding

struct ForwardSheet: View {
    let message: Message
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var sent: Set<String> = []
    @State private var sending: Set<String> = []
    @State private var error: String?

    private var rooms: [Room] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return app.rooms.filter { q.isEmpty ? !$0.archived : $0.displayName.looselyContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Przekaż").font(.system(size: 17, weight: .bold))
                Spacer()
                Button("Gotowe") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)

            preview.padding(.horizontal, 18).padding(.bottom, 10)

            SearchCapsule(text: $query, prompt: "Szukaj czatów")
                .padding(.horizontal, 18).padding(.bottom, 8)

            if let error {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 18).padding(.bottom, 6)
            }

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rooms) { room in
                        HStack(spacing: 11) {
                            Avatar(path: room.avatar, name: room.displayName, size: 40)
                            Text(room.displayName).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            Spacer()
                            sendButton(room)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
            }
        }
        .frame(width: 420, height: 520)
    }

    private var preview: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.right.fill").foregroundStyle(.secondary)
            Text(previewText).lineLimit(2).foregroundStyle(.secondary).font(.callout)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.1)))
    }

    private var previewText: String {
        if !message.body.isEmpty && message.media == nil { return message.body }
        switch message.kind {
        case "image": return String(localized: "📷 Zdjęcie")
        case "video": return String(localized: "🎬 Film")
        case "audio": return String(localized: "🎤 Wiadomość głosowa")
        case "sticker": return String(localized: "Naklejka")
        default: return message.media?.name ?? (message.body.isEmpty ? String(localized: "Załącznik") : message.body)
        }
    }

    @ViewBuilder private func sendButton(_ room: Room) -> some View {
        if sent.contains(room.roomId) {
            Text("Wysłano").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                .frame(minWidth: 72)
        } else {
            Button {
                sending.insert(room.roomId)
                Task {
                    do {
                        try await app.forward(message, to: room.roomId)
                        sent.insert(room.roomId)
                    } catch {
                        self.error = error.localizedDescription
                    }
                    sending.remove(room.roomId)
                }
            } label: {
                if sending.contains(room.roomId) {
                    ProgressView().controlSize(.small).frame(minWidth: 56)
                } else {
                    Text("Wyślij").frame(minWidth: 56)
                }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(sending.contains(room.roomId))
        }
    }
}

// MARK: - new chat / group

struct NewChatSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var picked: [Person] = []
    @State private var found: [Person] = []
    @State private var searching = false
    @State private var groupName = ""
    @State private var busy = false
    @State private var error: String?
    @State private var searchTask: Task<Void, Never>?

    /// people you already have a chat with, matched instantly while the Messenger search runs
    private var known: [Person] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            return app.rooms.filter { $0.isDm && !$0.archived }.prefix(12).map(person)
        }
        return app.rooms.filter { $0.isDm && $0.displayName.looselyContains(q) }.prefix(8).map(person)
    }

    private func person(_ room: Room) -> Person {
        Person(id: room.dmUserId ?? "", mxid: room.dmUserId ?? "", name: room.displayName, avatar: room.avatar, roomId: room.roomId)
    }

    private var results: [Person] {
        var seen = Set<String>()
        return (known + found).filter { !$0.mxid.isEmpty && seen.insert($0.mxid).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Nowa wiadomość").font(.system(size: 17, weight: .bold))
                Spacer()
                Button("Anuluj") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)

            if !picked.isEmpty { chips.padding(.horizontal, 18).padding(.bottom, 8) }

            SearchCapsule(text: $query, prompt: picked.isEmpty ? "Do: wpisz imię i nazwisko" : "Dodaj kolejną osobę")
                .padding(.horizontal, 18).padding(.bottom, 8)
                .onChange(of: query) { scheduleSearch() }

            if picked.count >= 2 {
                TextField("Nazwa grupy (opcjonalnie)", text: $groupName)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 18).padding(.bottom, 8)
            }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 18).padding(.bottom, 6)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(results) { p in
                        let on = picked.contains { $0.mxid == p.mxid }
                        HStack(spacing: 11) {
                            Avatar(path: p.avatar, name: p.name, size: 40)
                            Text(p.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            Spacer()
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18))
                                .foregroundStyle(on ? Color.accentColor : .secondary)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .contentShape(Rectangle())
                        .onTapGesture { toggle(p) }
                    }
                    if searching {
                        HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }.padding(.top, 8)
                    } else if results.isEmpty && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("Nikogo nie znaleziono").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 20)
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
            }

            HStack {
                Spacer()
                Button(action: start) {
                    if busy { ProgressView().controlSize(.small).frame(minWidth: 110) }
                    else { Text(picked.count >= 2 ? "Utwórz grupę" : "Napisz").frame(minWidth: 110) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty || busy)
            }
            .padding(14)
        }
        .frame(width: 420, height: 540)
        .onAppear { if picked.isEmpty { picked = app.composePreset } }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(picked) { p in
                    HStack(spacing: 4) {
                        Text(p.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        Button { toggle(p) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                }
            }
        }
    }

    private func toggle(_ p: Person) {
        if let i = picked.firstIndex(where: { $0.mxid == p.mxid }) { picked.remove(at: i) } else { picked.append(p) }
        error = nil
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { found = []; searching = false; return }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            searching = true
            defer { searching = false }
            do {
                let r = try await app.searchPeople(q)
                if !Task.isCancelled { found = r }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func start() {
        busy = true
        error = nil
        Task {
            do {
                if picked.count == 1 { try await app.openDM(with: picked[0]) }
                else { try await app.createGroup(with: picked, name: groupName.trimmingCharacters(in: .whitespaces)) }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// The rounded search field used in the sheets, matching the one above the chat list.
struct SearchCapsule: View {
    @Binding var text: String
    let prompt: LocalizedStringKey
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
        .onAppear { focused = true }
    }
}
