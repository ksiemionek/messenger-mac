import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            HStack {
                Text(app.showArchived ? "Archiwum" : "Czaty")
                    .font(.system(size: 24, weight: .bold))
                Spacer()
                Menu {
                    Toggle("Pokaż archiwum", isOn: $app.showArchived)
                    Divider()
                    Button("Wyloguj") { Task { await app.logout() } }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 17))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.leading, 20).padding(.trailing, 18)
            .padding(.top, 8)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Szukaj w Messengerze", text: $app.search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                if !app.search.isEmpty {
                    Button { app.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
            .padding(.horizontal, 18)
            .padding(.bottom, 8)

            if let label = app.connectionLabel {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(label).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.bottom, 6)
            }

            // selection is drawn by the row itself: the system one turns accent-blue whenever the list has focus
            List {
                ForEach(app.filteredRooms) { room in
                    RoomRow(room: room, typing: !app.typingNames(in: room.roomId).isEmpty,
                            selected: app.selectedRoomID == room.roomId)
                        .onTapGesture { app.selectedRoomID = room.roomId }
                        .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                        .listRowSeparator(.hidden)
                        .contextMenu {
                            if room.isUnread {
                                Button("Oznacz jako przeczytane") { app.markRead(room.roomId) }
                            } else {
                                Button("Oznacz jako nieprzeczytane") { app.markUnread(room.roomId) }
                            }
                            Button(room.isMuted ? "Włącz powiadomienia" : "Wycisz powiadomienia") {
                                app.setMuted(room.roomId, !room.isMuted)
                            }
                        }
                }
                if !app.search.trimmingCharacters(in: .whitespaces).isEmpty, app.search.count >= 2 {
                    Section {
                        ForEach(app.messageResults) { r in
                            SearchResultRow(result: r, room: app.rooms.first { $0.roomId == r.roomId })
                                .onTapGesture { app.open(r) }
                                .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                                .listRowSeparator(.hidden)
                        }
                    } header: {
                        HStack {
                            Text("Wiadomości")
                            if app.searchingMessages { ProgressView().controlSize(.mini) }
                        }
                    }
                }
                if app.filteredRooms.isEmpty && (app.search.isEmpty || (app.messageResults.isEmpty && !app.searchingMessages)) {
                    VStack(spacing: 8) {
                        if app.rooms.isEmpty {
                            ProgressView()
                            Text("Synchronizowanie czatów…").foregroundStyle(.secondary).font(.callout)
                        } else {
                            Text("Brak wyników").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .background(searchShortcut)
    }

    private var searchShortcut: some View {
        Button("") { searchFocused = true }
            .keyboardShortcut("f", modifiers: .command)
            .hidden()
    }
}

struct RoomRow: View {
    let room: Room
    let typing: Bool
    var selected = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 11) {
            Avatar(path: room.avatar, name: room.displayName, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(room.displayName)
                    .font(.system(size: 14, weight: room.isUnread ? .bold : .medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if typing {
                        Text("pisze…").italic()
                    } else {
                        Text(room.previewLine).lineLimit(1)
                        if !room.previewLine.isEmpty {
                            Text("·")
                            Text(TimeFormat.short(room.lastDate)).fixedSize()
                        }
                    }
                }
                .font(.system(size: 12.5, weight: room.isUnread ? .semibold : .regular))
                .foregroundStyle(room.isUnread ? .primary : .secondary)
            }
            Spacer(minLength: 4)
            if room.isMuted {
                Image(systemName: "bell.slash.fill").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if room.isUnread {
                Circle().fill(Color.mxBlue).frame(width: 11, height: 11)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(selected ? 0.1 : hovering ? 0.05 : 0))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// A message found by the sidebar search: chat, sender and the matching text.
struct SearchResultRow: View {
    let result: SearchResult
    let room: Room?
    @State private var hovering = false

    var body: some View {
        let m = result.message
        HStack(spacing: 11) {
            Avatar(path: room?.avatar, name: room?.displayName ?? m.senderName, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(room?.displayName ?? m.senderName).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(TimeFormat.short(m.date)).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize()
                }
                Text((m.fromMe ? "Ty: " : (room?.isDm == false ? m.senderName.split(separator: " ").first.map { "\($0): " } ?? "" : "")) + m.body)
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.05 : 0))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
