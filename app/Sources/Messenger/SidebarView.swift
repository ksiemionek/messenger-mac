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
            .padding(.horizontal, 16)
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
            .padding(.horizontal, 12)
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
                if app.filteredRooms.isEmpty {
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
