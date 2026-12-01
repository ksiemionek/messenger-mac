import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @FocusState private var searchFocused: Bool
    /// dragged narrow: just avatars
    @State private var compact = false

    var body: some View {
        VStack(spacing: 0) {
            if !compact {
                header; searchField
                if app.search.isEmpty && !app.showArchived { tabs }
                UpdateBanner()
            }

            if let label = app.connectionLabel {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    if !compact { Text(LocalizedStringKey(label)).font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.bottom, 6)
                .help(LocalizedStringKey(label))
            }

            list
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < SidebarSnap.fullWidth - 40 } action: { narrow in
            compact = narrow
            // the search field and tabs are hidden then, so a leftover filter couldn't be cleared
            if narrow { app.search = ""; app.unreadOnly = false; app.showRequests = false }
        }
        .background(searchShortcut)
    }

    /// Tabs under the search field, like the phone app's: all chats, unread only, message requests.
    private var tabs: some View {
        HStack(spacing: 6) {
            tab("Wszystkie", on: !app.unreadOnly && !app.showRequests) { app.unreadOnly = false; app.showRequests = false }
            tab("Nieprzeczytane", on: app.unreadOnly) { app.unreadOnly = true }
            if app.requestCount > 0 || app.showRequests {
                tab("Prośby", count: app.requestCount, on: app.showRequests) { app.showRequests = true }
            }
            Spacer(minLength: 0)
        }
        // the chips keep their size; without this their total width became the sidebar's minimum,
        // so it could no longer be dragged down to the avatar-only list
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    private func tab(_ title: LocalizedStringKey, count: Int = 0, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                if count > 0 { Text("\(count)").foregroundStyle(on ? Color.accentColor.opacity(0.8) : .secondary) }
            }
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1).fixedSize()
            .foregroundStyle(on ? Color.accentColor : .primary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(on ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var header: some View {
        HStack(spacing: 6) {
            if app.showArchived {
                Button { app.showArchived = false } label: {
                    Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        .frame(height: 32).contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(PlainIconButtonStyle())
                .help("Wróć do czatów")
            }
            Text(app.showArchived ? "Archiwum" : "Czaty")
                .font(.system(size: 24, weight: .bold))
            Spacer()
            Button { app.composingNew = true } label: {
                // a bare icon like the phone app's, its right edge on the search field's right edge
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 19, weight: .medium))
                    .frame(height: 32)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(PlainIconButtonStyle())
            .help("Nowa wiadomość (⌘N)")
        }
        .padding(.leading, 20).padding(.trailing, 18)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var searchField: some View {
        @Bindable var app = app
        return HStack(spacing: 6) {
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
    }

    /// A plain scroll view rather than a List: a List row gets the system's blue context-menu outline,
    /// which doesn't line up with the row's own rounded highlight.
    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(app.filteredRooms) { room in
                    RoomRow(room: room, typing: !app.typingNames(in: room.roomId).isEmpty,
                            selected: app.selectedRoomID == room.roomId, compact: compact)
                        .onTapGesture { app.selectedRoomID = room.roomId }
                        .contextMenu {
                            if room.isRequest {
                                Button("Akceptuj prośbę") { app.acceptRequest(room.roomId) }
                                Divider()
                            }
                            if room.isUnread {
                                Button("Oznacz jako przeczytane") { app.markRead(room.roomId) }
                            } else {
                                Button("Oznacz jako nieprzeczytane") { app.markUnread(room.roomId) }
                            }
                            Button(room.isMuted ? "Włącz powiadomienia" : "Wycisz powiadomienia") {
                                app.setMuted(room.roomId, !room.isMuted)
                            }
                            Divider()
                            if !room.isDm {
                                Button("Opuść czat…") { app.leaveChat(room) }
                            }
                            Button("Usuń czat…", role: .destructive) { app.deleteChat(room) }
                        }
                }
                if !compact, !app.search.trimmingCharacters(in: .whitespaces).isEmpty, app.search.count >= 2 {
                    HStack(spacing: 6) {
                        Text("Wiadomości").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        if app.searchingMessages { ProgressView().controlSize(.mini) }
                    }
                    .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 2)
                    ForEach(app.messageResults) { r in
                        SearchResultRow(result: r, room: app.rooms.first { $0.roomId == r.roomId })
                            .onTapGesture { app.open(r) }
                    }
                }
                if app.filteredRooms.isEmpty && (app.search.isEmpty || (app.messageResults.isEmpty && !app.searchingMessages)) {
                    VStack(spacing: 8) {
                        if app.rooms.isEmpty {
                            ProgressView()
                            if !compact { Text("Synchronizowanie czatów…").foregroundStyle(.secondary).font(.callout) }
                        } else if !compact {
                            Text(app.showRequests ? "Brak próśb o wiadomość" : app.unreadOnly ? "Brak nieprzeczytanych czatów" : app.showArchived ? "Brak zarchiwizowanych czatów" : "Brak wyników").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                }
            }
            // lined up with the search field; the margin also gives the scroll bar its own lane
            .padding(.horizontal, compact ? 6 : 18)
            .padding(.bottom, 8)
            .thinScrollBar(lane: 18)
        }
        // in the avatar column a scroll bar would take room on one side and push the avatars off-centre
        .scrollIndicators(compact ? .never : .automatic)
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
    var compact = false
    @State private var hovering = false

    var body: some View {
        if compact { compactBody } else { fullBody }
    }

    private var highlight: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(selected ? 0.1 : hovering ? 0.05 : 0))
    }

    /// just the avatar in a round highlight, with a dot for unread chats; the name shows as a tooltip
    private var compactBody: some View {
        Avatar(path: room.avatar, name: room.displayName, size: 48)
            .padding(5)
            .background(Circle().fill(Color.primary.opacity(selected ? 0.12 : hovering ? 0.06 : 0)))
            .overlay(alignment: .topTrailing) {
                if room.isUnread {
                    Circle().fill(Color.mxBlue).frame(width: 13, height: 13)
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                        .offset(x: -3, y: 3)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .help(room.displayName)
    }

    private var fullBody: some View {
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
        .background(highlight)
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
                Text((m.fromMe ? String(localized: "Ty: ") : (room?.isDm == false ? m.senderName.split(separator: " ").first.map { "\($0): " } ?? "" : "")) + m.body)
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

/// "A new version is out" above the chat list, while one is available and not dismissed.
struct UpdateBanner: View {
    private var updater: Updater { .shared }

    var body: some View {
        if let r = updater.available, updater.dismissedVersion != r.version {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 20)).foregroundStyle(Color.mxBlue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Dostępna wersja \(r.version)").font(.system(size: 12.5, weight: .semibold))
                    switch updater.state {
                    case .downloading: Text("Pobieranie…").font(.system(size: 11)).foregroundStyle(.secondary)
                    case .installing: Text("Instalowanie…").font(.system(size: 11)).foregroundStyle(.secondary)
                    case .failed(let e): Text(e).font(.system(size: 11)).foregroundStyle(.red).lineLimit(2)
                    default: Text("Masz \(updater.current)").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if updater.state == .downloading || updater.state == .installing {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Zainstaluj") { updater.install() }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                    Button { updater.dismissedVersion = r.version } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Ukryj")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.12)))
            .padding(.horizontal, 18).padding(.bottom, 8)
        }
    }
}
