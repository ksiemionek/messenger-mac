import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @FocusState private var searchFocused: Bool
    /// dragged narrow: just avatars
    @State private var compact = false
    /// the filter chips are being dragged sideways
    @State private var chipsDragged = false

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
            // while the divider slides between the two widths: the header fades and the names give way
            // to bare avatars, which stay put
            withAnimation(.easeOut(duration: 0.18)) { compact = narrow }
            // the search field and tabs are hidden then, so a leftover filter couldn't be cleared
            if narrow { app.search = ""; app.unreadOnly = false; app.showRequests = false }
        }
        .background(searchShortcut)
    }

    /// Tabs under the search field, like the phone app's: all chats, unread only, message requests.
    /// When they don't fit they scroll sideways (trackpad, or dragged with the mouse) and fade out at
    /// the edge that has more, instead of being cut off.
    private var tabs: some View {
        ChipStrip(dragged: $chipsDragged) {
            tab("Wszystkie", on: !app.unreadOnly && !app.showRequests) { app.unreadOnly = false; app.showRequests = false }
            tab("Nieprzeczytane", on: app.unreadOnly) { app.unreadOnly = true }
            if app.requestCount > 0 || app.showRequests {
                tab("Prośby", count: app.requestCount, on: app.showRequests) { app.showRequests = true }
            }
        }
        .padding(.bottom, 6)
    }

    private func tab(_ title: LocalizedStringKey, count: Int = 0, on: Bool, action: @escaping () -> Void) -> some View {
        // a drag across the chips scrolls them; letting go over one mustn't also pick it
        Button { if !chipsDragged { action() } } label: {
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
                ComposeGlyph()
                    .frame(width: 19, height: 19)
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
        .padding(.bottom, 6)
    }

    /// A plain scroll view rather than a List: a List row gets the system's blue context-menu outline,
    /// which doesn't line up with the row's own rounded highlight.
    private var list: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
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
                            Button("Ukryj czat") { app.hideChat(room) }
                                .help("Czat wróci na listę po nowej wiadomości")
                            Divider()
                            if !room.isDm {
                                Button("Opuść czat…") { app.leaveChat(room) }
                            }
                            Button("Usuń czat…", role: .destructive) { app.deleteChat(room) }
                        }
                }
                if !compact, !app.peopleResults.isEmpty, app.search.count >= 2 {
                    Text("Osoby").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 2)
                    ForEach(app.peopleResults) { p in
                        Button {
                            Task { try? await app.openDM(with: p, existing: true) }
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(path: p.avatar, name: p.name, size: 40)
                                Text(p.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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
                if app.filteredRooms.isEmpty && (app.search.isEmpty || (app.messageResults.isEmpty && app.peopleResults.isEmpty && !app.searchingMessages)) {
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
            // lined up with the search field
            .padding(.horizontal, compact ? 6 : 18)
            // with no search field above, the narrow strip starts right under the title bar: the same
            // 6 pt gap keeps the first highlight off its edge
            .padding(.top, compact ? 6 : 0)
            .padding(.bottom, 8)
            .noScrollBar()
        }
        // the open chat jumping to the top (a message sent or received in it) takes the list up with it,
        // so it doesn't vanish above a scrolled list
        .onChange(of: app.filteredRooms.first?.roomId) { old, new in
            guard let new, old != new, new == app.selectedRoomID else { return }
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(new, anchor: .top) }
        }
        }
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
            // pinned where it sits centred in the avatar strip (18 + 5 pt from the edge with the list's 6 pt
            // inset), rather than centred in whatever width the sidebar has while it slides, so it doesn't drift
            .padding(.leading, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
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
                    default: EmptyView()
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
                            .frame(width: 22, height: 22).contentShape(Rectangle())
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


/// A row of chips that scrolls sideways when it doesn't fit: with the trackpad, the mouse wheel, or
/// by dragging it with the mouse. The edge with more chips past it fades out.
struct ChipStrip<Content: View>: View {
    @Binding var dragged: Bool
    @ViewBuilder var content: Content
    @State private var position = ScrollPosition(edge: .leading)
    @State private var offset: CGFloat = 0
    @State private var maxOffset: CGFloat = 0
    @State private var dragStart: CGFloat?

    private static var inset: CGFloat { 18 }
    private static var fade: CGFloat { 22 }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { content }
        }
        .contentMargins(.horizontal, Self.inset, for: .scrollContent)
        .scrollPosition($position)
        .onScrollGeometryChange(for: [CGFloat].self) { geo in
            [geo.contentOffset.x + geo.contentInsets.leading,
             max(0, geo.contentSize.width + geo.contentInsets.leading + geo.contentInsets.trailing - geo.containerSize.width)]
        } action: { _, v in
            offset = v[0]
            maxOffset = v[1]
        }
        .scrollDisabled(maxOffset <= 0)
        .mask(edgeFade)
        .simultaneousGesture(
            DragGesture(minimumDistance: 4)
                .onChanged { g in
                    guard maxOffset > 0 else { return }
                    if dragStart == nil { dragStart = offset; dragged = true }
                    let x = min(max((dragStart ?? 0) - g.translation.width, 0), maxOffset)
                    position.scrollTo(x: x - Self.inset)
                }
                .onEnded { _ in
                    dragStart = nil
                    // the button under the pointer sees the mouse-up after this; clear the flag after it
                    DispatchQueue.main.async { dragged = false }
                }
        )
        .animation(.easeOut(duration: 0.15), value: offset > 1)
        .animation(.easeOut(duration: 0.15), value: offset < maxOffset - 1)
    }

    /// opaque in the middle, fading to clear at an edge only while there's more to scroll that way
    private var edgeFade: some View {
        let left = offset > 1, right = offset < maxOffset - 1
        return HStack(spacing: 0) {
            LinearGradient(colors: [left ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fade)
            Color.black
            LinearGradient(colors: [.black, right ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: Self.fade)
        }
    }
}
