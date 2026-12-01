import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Chat management: deleting and leaving chats, message requests, blocking, group members and admins,
// the group photo, and deleting a message only for yourself.

/// Asks before something that can't be undone. Returns true when the user confirmed.
@MainActor
func confirmDestructive(_ title: String.LocalizationValue, _ message: String.LocalizationValue,
                        button: String.LocalizationValue) -> Bool {
    let alert = NSAlert()
    alert.messageText = String(localized: title)
    alert.informativeText = String(localized: message)
    alert.alertStyle = .warning
    let ok = alert.addButton(withTitle: String(localized: button))
    ok.hasDestructiveAction = true
    alert.addButton(withTitle: String(localized: "Anuluj")).keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertFirstButtonReturn
}

/// Looks up the translation of text that isn't a literal in the code, e.g. a message from the engine.
func loc(_ s: String) -> String { Bundle.main.localizedString(forKey: s, value: s, table: nil) }

@MainActor
func showError(_ title: String.LocalizationValue, _ error: Error) {
    let alert = NSAlert()
    alert.messageText = String(localized: title)
    // the engine's own messages are Polish; translated when the app runs in another language
    alert.informativeText = loc(error.localizedDescription)
    alert.runModal()
}

extension AppModel {
    var requestCount: Int { rooms.filter(\.isRequest).count }

    /// Deletes the chat (after asking); in a group you stay a member, like in Messenger.
    func deleteChat(_ room: Room) {
        guard confirmDestructive("Usunąć czat „\(room.displayName)”?",
                                 "Cała rozmowa zniknie z twojej skrzynki, także w Messengerze na telefonie. Tego nie da się cofnąć.",
                                 button: "Usuń czat") else { return }
        Task {
            do {
                try await Engine.shared.post("/api/rooms/\(room.roomId)/delete", timeout: 60)
                rooms.removeAll { $0.roomId == room.roomId }
                if selectedRoomID == room.roomId { selectedRoomID = nil }
                updateBadge()
            } catch {
                showError("Nie udało się usunąć czatu", error)
            }
        }
    }

    func leaveChat(_ room: Room) {
        guard confirmDestructive("Opuścić czat „\(room.displayName)”?",
                                 "Nie będziesz już otrzymywać wiadomości z tej grupy. Pozostałe osoby zobaczą, że ją opuszczasz.",
                                 button: "Opuść czat") else { return }
        Task {
            do { try await Engine.shared.post("/api/rooms/\(room.roomId)/leave", timeout: 60) }
            catch { showError("Nie udało się opuścić czatu", error) }
        }
    }

    func acceptRequest(_ roomID: String) {
        if let i = rooms.firstIndex(where: { $0.roomId == roomID }) { rooms[i].request = false }
        Task {
            do { try await Engine.shared.post("/api/rooms/\(roomID)/accept") }
            catch {
                await reloadRooms()
                showError("Nie udało się zaakceptować prośby", error)
            }
        }
    }

    /// Blocks or unblocks someone on Messenger. `userID` nil means the other person in a 1:1 chat.
    func setBlocked(room: Room, userID: String?, name: String, _ block: Bool) {
        if block {
            guard confirmDestructive("Zablokować: \(name)?",
                                     "Ta osoba nie będzie mogła pisać do ciebie ani do ciebie dzwonić w Messengerze. Możesz ją później odblokować.",
                                     button: "Zablokuj") else { return }
        }
        Task {
            var body: [String: Any] = ["block": block]
            if let userID { body["user_id"] = userID }
            do {
                try await Engine.shared.post("/api/rooms/\(room.roomId)/block", body)
            } catch {
                showError(block ? "Nie udało się zablokować" : "Nie udało się odblokować", error)
            }
        }
    }
}

extension ConversationModel {
    /// Runs a management call, then refreshes what it may have changed.
    func manage(_ sub: String, _ body: [String: Any] = [:], failure: String.LocalizationValue) async -> Bool {
        do {
            try await Engine.shared.post(path + sub, body, timeout: 60)
            await loadSettings()
            await loadMembers()
            return true
        } catch {
            showError(failure, error)
            return false
        }
    }

    func addMembers(_ people: [Person]) async -> Bool {
        await manage("/members/add", ["user_ids": people.map(\.mxid)], failure: "Nie udało się dodać osób")
    }

    func removeMember(_ m: Member, name: String) {
        guard confirmDestructive("Usunąć z grupy: \(name)?", "Ta osoba nie będzie już widzieć nowych wiadomości w tej grupie.",
                                 button: "Usuń z grupy") else { return }
        Task { _ = await manage("/members/remove", ["user_id": m.userId], failure: "Nie udało się usunąć osoby z grupy") }
    }

    func setAdmin(_ m: Member, _ admin: Bool) {
        Task {
            _ = await manage("/admin", ["user_id": m.userId, "admin": admin],
                             failure: admin ? "Nie udało się mianować administratora" : "Nie udało się odebrać uprawnień")
        }
    }

    func chooseGroupPhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Wybierz nowe zdjęcie grupy")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await Engine.shared.uploadFile(path + "/photo", fileURL: url)
            } catch {
                showError("Nie udało się zmienić zdjęcia", error)
            }
        }
    }

    func deleteForMe(_ msg: Message) {
        guard confirmDestructive("Usunąć wiadomość u siebie?",
                                 "Wiadomość zniknie tylko u ciebie; inne osoby nadal będą ją widzieć.",
                                 button: "Usuń u siebie") else { return }
        Task {
            do { try await Engine.shared.post(path + "/delete_for_me", ["event_id": msg.eventId]) }
            catch { showError("Nie udało się usunąć wiadomości", error) }
        }
    }
}

/// Picks people to add to a group, like the new-chat sheet.
struct AddMembersSheet: View {
    let conv: ConversationModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var picked: [Person] = []
    @State private var found: [Person] = []
    @State private var searching = false
    @State private var busy = false
    @State private var searchTask: Task<Void, Never>?

    private var memberIDs: Set<String> { Set(conv.members.map(\.userId)) }

    private var results: [Person] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let known = app.rooms.filter { $0.isDm && !$0.isRequest && (q.isEmpty ? !$0.archived : $0.displayName.looselyContains(q)) }
            .prefix(q.isEmpty ? 12 : 8)
            .map { Person(id: $0.dmUserId ?? "", mxid: $0.dmUserId ?? "", name: $0.displayName, avatar: $0.avatar, roomId: $0.roomId) }
        var seen = Set<String>()
        return (known + found).filter { !$0.mxid.isEmpty && !memberIDs.contains($0.mxid) && seen.insert($0.mxid).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Dodaj osoby").font(.system(size: 17, weight: .bold))
                Spacer()
                Button("Anuluj") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)

            if !picked.isEmpty {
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
                .padding(.horizontal, 18).padding(.bottom, 8)
            }

            SearchCapsule(text: $query, prompt: "Szukaj osób")
                .padding(.horizontal, 18).padding(.bottom, 8)
                .onChange(of: query) { scheduleSearch() }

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
                Text("Nowe osoby zobaczą historię czatu.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    busy = true
                    Task {
                        if await conv.addMembers(picked) { dismiss() }
                        busy = false
                    }
                } label: {
                    if busy { ProgressView().controlSize(.small).frame(minWidth: 80) } else { Text("Dodaj").frame(minWidth: 80) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty || busy)
            }
            .padding(14)
        }
        .frame(width: 420, height: 520)
    }

    private func toggle(_ p: Person) {
        if let i = picked.firstIndex(where: { $0.mxid == p.mxid }) { picked.remove(at: i) } else { picked.append(p) }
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
            if let r = try? await app.searchPeople(q), !Task.isCancelled { found = r }
        }
    }
}
