import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ConversationView: View {
    let room: Room
    @Bindable var conv: ConversationModel
    @Environment(AppModel.self) private var app
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorScheme) private var scheme
    @State private var dropTargeted = false
    @State private var atBottom = true
    @State private var showInfo = false
    /// whether the chat is narrowed to make room for the info panel
    @State private var infoInset = false
    private let infoWidth: CGFloat = 300
    /// narrowest the messages get; below it bubbles turn into thin columns
    static let minChatWidth: CGFloat = 360
    /// whether the chat can give up room for the info panel and stay at least minChatWidth
    @State private var roomForInfo = true
    @State private var highlighted: String?
    @State private var jumpTarget: String?
    /// message whose send time is shown after clicking it
    @State private var timeShown: String?
    // search in this conversation
    @State private var searching = false
    @State private var searchText = ""
    @State private var searchResults: [Message] = []
    @State private var searchIndex = 0
    @State private var searchBusy = false
    @FocusState private var searchFocused: Bool

    private var theme: ChatTheme { conv.theme(scheme) }

    private var isGroup: Bool { !room.isDm && room.memberCount > 2 }

    var body: some View {
        VStack(spacing: 0) {
            // above the message list: photos near the top of the list reach up under the header, and as a later
            // sibling the list would otherwise take the header's clicks (the info button stopped responding)
            header.zIndex(1)
            // a hard line looks off over a wallpaper; the header colour already separates it
            if !theme.hasBackground { Divider() }
            if searching { searchBar; Divider() }
            VStack(spacing: 0) {
                // the scroll view draws into its top inset, i.e. over the header, unless clipped
                messageList.clipped()
                ComposerView(conv: conv, theme: theme, quickEmoji: conv.quickEmoji)
            }
            .background { ThemeBackground(theme: theme) }
        }
        // the message list is re-laid out once, never per animation frame
        .padding(.trailing, infoInset ? infoWidth + 1 : 0)
        // the theme carries on under the docked info panel, so it shows through the panel's material
        .background(alignment: .trailing) {
            if showInfo && infoInset {
                ThemeBackground(theme: theme).frame(width: infoWidth + 1)
            }
        }
        .overlay(alignment: .trailing) {
            if showInfo {
                HStack(spacing: 0) {
                    if !roomForInfo {
                        // floating over the chat it covers the header's info button; a click beside it closes it
                        Color.clear.contentShape(Rectangle()).onTapGesture(perform: toggleInfo)
                    }
                    Divider()
                    ChatInfoView(room: room, conv: conv,
                                 onOpenImage: { app.viewerImage = $0 },
                                 onJump: { jumpTarget = $0 },
                                 onSearch: openSearch)
                        .frame(width: infoWidth)
                        .frame(maxHeight: .infinity)
                        // lightly see-through: the chat (or its theme) shows blurred behind the panel
                        .background(.regularMaterial)
                }
                .shadow(color: .black.opacity(infoInset ? 0 : 0.18), radius: 8)
                .transition(.move(edge: .trailing))
            }
        }
        .clipped()
        // reach the top edge of the window instead of leaving an empty title bar strip
        .ignoresSafeArea(.container, edges: .top)
        // the split view won't let the chat list (or a narrow window) squeeze the chat below this
        .frame(minWidth: Self.minChatWidth)
        // without room for both, the info panel floats over the chat instead of narrowing it
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.minChatWidth + infoWidth + 1 } action: { fits in
            roomForInfo = fits
            infoInset = fits && showInfo
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.mxBlue, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.mxBlue.opacity(0.06))
                    .overlay(Text("Upuść, aby dodać").font(.title3.bold()).foregroundStyle(Color.mxBlue))
                    .padding(8)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task {
                var urls: [URL] = []
                for p in providers {
                    if let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
                       let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        urls.append(url)
                    }
                }
                if !urls.isEmpty { await MainActor.run { conv.addPending(urls) } }
            }
            return true
        }
        // only while the app is in front: a chat reopened at launch in the background stays unread until looked at
        .onAppear { if room.isUnread && NSApp.isActive { app.markRead(room.roomId) } }
        .task {
            conv.activate()   // messages may have been released to save memory
            await conv.loadSettings()
        }
        // not .task(id:): clearing the request would cancel the very load it started
        .onChange(of: app.pendingJump, initial: true) { _, j in
            guard let j, j.roomID == room.roomId else { return }
            app.pendingJump = nil
            Task { await show(j.eventID, ts: j.ts) }
        }
        .onChange(of: activeState) { _, s in
            if s == .key, room.isUnread { app.markRead(room.roomId) }
        }
    }

    /// Slides the info panel over the chat, and only then narrows the chat (or widens it first when closing),
    /// so the messages don't reflow on every animation frame.
    private func toggleInfo() {
        let anim = Animation.snappy(duration: 0.28)
        if showInfo {
            infoInset = false
            withAnimation(anim) { showInfo = false }
        } else {
            withAnimation(anim, completionCriteria: .logicallyComplete) {
                showInfo = true
            } completion: {
                if showInfo && roomForInfo { infoInset = true }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Avatar(path: room.avatar, name: room.displayName, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(room.displayName).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(theme.titleBarText ?? .primary)
                if isGroup {
                    Text("\(room.memberCount) osób").font(.caption).foregroundStyle(.secondary)
                } else if !app.typingNames(in: room.roomId).isEmpty {
                    Text("pisze…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            // bare icons like the phone app's, 17 pt apart and from the edge
            Button(action: openSearch) {
                Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .medium))
                    .frame(height: 30).contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(PlainIconButtonStyle())
            .padding(.trailing, 7)
            .foregroundStyle(theme.titleBarTint ?? theme.accent)
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .help("Szukaj w rozmowie (⇧⌘F)")
            if room.isMuted {
                Image(systemName: "bell.slash.fill").foregroundStyle(.secondary).help("Powiadomienia wyciszone")
            }
            Button(action: toggleInfo) {
                Image(systemName: "info.circle").font(.system(size: 18, weight: .medium))
                    .frame(height: 30).contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(PlainIconButtonStyle())
            .foregroundStyle(theme.titleBarTint ?? theme.accent)
            .help("Ustawienia czatu")
            // the 18 pt icons have 17 pt above and below them, so the last one ends 17 pt from the edge too
            .padding(.trailing, 9)
        }
        // as tall as the window's title bar strip (52 pt, the traffic lights centred at 26), so it reads as
        // its continuation; the 36 pt avatar then has 8 pt above and below, and the same 8 pt at the side
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(theme.titleBar ?? .clear)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if conv.reachedStart {
                        startHeader
                    } else {
                        HStack { ProgressView().controlSize(.small) }
                            .frame(height: 40)
                            .onAppear {
                                guard conv.isLoaded, !conv.messages.isEmpty else { return }
                                let anchor = conv.messages.first?.eventId
                                Task {
                                    await conv.loadOlder()
                                    if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                                }
                            }
                    }
                    ForEach(Array(conv.messages.enumerated()), id: \.element.eventId) { i, msg in
                        if needsSeparator(i) {
                            Text(TimeFormat.separator(msg.date))
                                .font(.caption).foregroundStyle(theme.hasBackground ? theme.secondaryTextColor : .secondary)
                                .padding(.top, 14).padding(.bottom, 4)
                        }
                        MessageRow(msg: msg, layout: layout(i), isGroupChat: isGroup, conv: conv, theme: theme,
                                   onOpenImage: { app.viewerImage = $0 },
                                   onJump: { target in jump(to: target, proxy: proxy) },
                                   showTime: timeShown == msg.eventId,
                                   onToggleTime: {
                                       withAnimation(.easeOut(duration: 0.18)) {
                                           timeShown = timeShown == msg.eventId ? nil : msg.eventId
                                       }
                                   },
                                   highlighted: highlighted == msg.eventId)
                            .equatable()
                            .id(msg.eventId)
                    }
                    let typers = app.typingNames(in: room.roomId)
                    if !typers.isEmpty {
                        HStack(alignment: .bottom, spacing: 8) {
                            Avatar(path: nil, name: typers.first ?? "", size: 28)
                            TypingDots()
                                .padding(.horizontal, 14).padding(.vertical, 12)
                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            Spacer()
                        }
                        .padding(.leading, 12).padding(.top, 6)
                        .id("typing")
                    }
                    Color.clear.frame(height: 8).id("bottom")
                        .onAppear { atBottom = true }
                        .onDisappear { atBottom = false }
                }
                // the same 18-pt lane as the chat list; messages end where it starts
                .thinScrollBar(lane: MessageRow.trailingLane)
            }
            .defaultScrollAnchor(.bottom)
            .scrollContentBackground(.hidden)
            .onChange(of: conv.bottomVersion) {
                if atBottom || conv.messages.last?.fromMe == true {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onChange(of: jumpTarget) {
                if let t = jumpTarget { jump(to: t, proxy: proxy); jumpTarget = nil }
            }
            .onChange(of: app.typingNames(in: room.roomId).isEmpty) {
                if atBottom { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
            .overlay(alignment: .bottomTrailing) {
                if !atBottom {
                    Button {
                        withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 14, weight: .bold))
                            .frame(width: 24, height: 24)
                    }
                    .glassIconButton()
                    .controlSize(.large)
                    .accessibilityLabel("Przewiń na dół")
                    .padding(16)
                }
            }
            .overlay {
                if !conv.isLoaded {
                    ProgressView()
                }
            }
        }
    }

    private func jump(to eventID: String, proxy: ScrollViewProxy) {
        guard conv.messages.contains(where: { $0.eventId == eventID }) else { return }
        withAnimation { proxy.scrollTo(eventID, anchor: .center) }
        Task {
            // pop the bubble once the scroll has landed, then let it settle back
            try? await Task.sleep(for: .milliseconds(350))
            highlighted = eventID
            try? await Task.sleep(for: .seconds(1.1))
            if highlighted == eventID { highlighted = nil }
        }
    }

    // MARK: search in conversation

    private func openSearch() {
        searching = true
        searchFocused = true
    }

    private func closeSearch() {
        searching = false
        searchText = ""
        searchResults = []
        searchIndex = 0
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Szukaj w rozmowie", text: $searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { step(1) }
                .onExitCommand(perform: closeSearch)
                if !searchText.isEmpty {
                    Button { searchText = ""; searchFocused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            // the same grey capsule as the chat list's search field, no glass
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
            if searchBusy {
                ProgressView().controlSize(.small)
            } else if !searchText.trimmingCharacters(in: .whitespaces).isEmpty, searchText.count >= 2 {
                Text(searchResults.isEmpty ? "Brak wyników" : "\(searchIndex + 1) z \(searchResults.count)")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { step(1) } label: { Image(systemName: "chevron.up") }
                .disabled(searchIndex + 1 >= searchResults.count)
                .help("Starsze")
            Button { step(-1) } label: { Image(systemName: "chevron.down") }
                .disabled(searchIndex == 0 || searchResults.isEmpty)
                .help("Nowsze")
            Button("Gotowe", action: closeSearch)
                .foregroundStyle(theme.titleBarTint ?? theme.accent)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(theme.titleBar ?? .clear)
        .task(id: searchText) {
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard q.count >= 2 else { searchResults = []; searchBusy = false; return }
            searchBusy = true
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let found = await conv.search(q)
            guard !Task.isCancelled else { return }
            searchBusy = false
            searchResults = found
            searchIndex = 0
            if let first = found.first { await show(first.eventId, ts: first.ts) }
        }
    }

    /// +1 goes to the next older match, -1 to the next newer one.
    private func step(_ d: Int) {
        let i = searchIndex + d
        guard searchResults.indices.contains(i) else { return }
        searchIndex = i
        let m = searchResults[i]
        Task { await show(m.eventId, ts: m.ts) }
    }

    /// Loads history back to the message if needed, then scrolls to it and highlights it.
    private func show(_ eventID: String, ts: Int64) async {
        guard await conv.loadUntil(eventID, ts: ts) else { return }
        try? await Task.sleep(for: .milliseconds(60))
        jumpTarget = eventID
    }

    private var startHeader: some View {
        VStack(spacing: 8) {
            Avatar(path: room.avatar, name: room.displayName, size: 72)
            Text(room.displayName).font(.title3.bold())
            Text("Początek rozmowy").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 24)
    }

    private func needsSeparator(_ i: Int) -> Bool {
        guard i > 0 else { return true }
        return conv.messages[i].ts - conv.messages[i - 1].ts > 15 * 60 * 1000
    }

    private func sameGroup(_ a: Message, _ b: Message) -> Bool {
        // an unsent message stays in its sender's run, 2 pt from its neighbours, like in the phone app
        a.sender == b.sender && abs(a.ts - b.ts) < 5 * 60 * 1000
    }

    private func layout(_ i: Int) -> MessageLayout {
        let msgs = conv.messages
        let m = msgs[i]
        let first = i == 0 || needsSeparator(i) || !sameGroup(msgs[i - 1], m)
        let last = i == msgs.count - 1 || needsSeparator(i + 1) || !sameGroup(msgs[i + 1], m)
        let isLastMine = m.fromMe && !msgs[(i + 1)...].contains { $0.fromMe }
        return MessageLayout(
            firstInGroup: first,
            lastInGroup: last,
            showName: isGroup && first,
            showAvatar: last,
            showStatus: isLastMine && i == msgs.count - 1,
            readers: conv.readers(after: i)
        )
    }
}


/// Full-window photo viewer: the photo floats over a Liquid Glass backdrop with its own
/// save and close buttons; clicking beside it or pressing Esc closes it.
struct ImageViewer: View {
    let path: String
    var onClose: () -> Void
    @State private var image: NSImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.25)
                .glassBackground(in: Rectangle())
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
            if let image {
                // fills the window so a pinch zooms the photo across all of it
                ZoomableImage(image: image, onClickOutside: onClose, menu: menuActions)
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            buttons.padding(.top, 14).padding(.trailing, 16)
        }
        .ignoresSafeArea()
        .background {
            // Esc closes the viewer
            Button("", action: onClose).keyboardShortcut(.cancelAction).hidden()
        }
        .task(id: path) {
            guard let url = Engine.shared.mediaURL(path) else { return }
            image = await ImageCache.shared.load(url)
        }
    }

    /// right-click on the photo
    private var menuActions: [(String, () -> Void)] {
        guard let url = Engine.shared.mediaURL(path) else { return [] }
        return [("Kopiuj obraz", { Task { await ImageClipboard.copy(url) } }), ("Zapisz plik…", { save(url) })]
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if let url = Engine.shared.mediaURL(path) {
                iconButton("arrow.down.to.line", help: "Pobierz") { save(url) }
            }
            iconButton("xmark", help: "Zamknij (Esc)", action: onClose)
        }
    }

    private func iconButton(_ icon: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 24, height: 24)
        }
        .glassIconButton()
        .controlSize(.large)
        .help(help)
        .accessibilityLabel(help)
    }

    private func save(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "zdjecie.jpg"
        panel.begin { r in
            guard r == .OK, let dest = panel.url else { return }
            Task { if let (d, _) = try? await URLSession.shared.data(from: url) { try? d.write(to: dest) } }
        }
    }
}

/// Photo fitted into the view with a margin, zoomable with a trackpad pinch or a double-click
/// (up to 8×) and pannable when zoomed. A click beside the photo calls `onClickOutside`.
struct ZoomableImage: NSViewRepresentable {
    let image: NSImage
    var onClickOutside: () -> Void = {}
    /// items of the photo's right-click menu
    var menu: [(String, () -> Void)] = []

    func makeNSView(context: Context) -> FitScrollView {
        let scroll = FitScrollView()
        scroll.allowsMagnification = true
        scroll.minMagnification = 1
        scroll.maxMagnification = 8
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.contentView = CenteringClipView()
        scroll.contentView.drawsBackground = false
        let page = PhotoPage()
        page.imageView.image = image
        page.onClickOutside = onClickOutside
        page.setMenu(menu)
        scroll.documentView = page
        let dbl = NSClickGestureRecognizer(target: scroll, action: #selector(FitScrollView.toggleZoom(_:)))
        dbl.numberOfClicksRequired = 2
        page.imageView.addGestureRecognizer(dbl)
        return scroll
    }

    func updateNSView(_ scroll: FitScrollView, context: Context) {
        guard let page = scroll.documentView as? PhotoPage else { return }
        page.imageView.image = image
        page.onClickOutside = onClickOutside
        page.setMenu(menu)
    }

    final class FitScrollView: NSScrollView {
        // the page always has the visible size at 1×, so magnification zooms the fitted photo
        override func tile() {
            super.tile()
            documentView?.setFrameSize(contentSize)
        }

        @objc func toggleZoom(_ g: NSClickGestureRecognizer) {
            if magnification > 1.01 {
                animator().magnification = 1
            } else if let doc = documentView {
                let p = g.location(in: doc)
                NSAnimationContext.runAnimationGroup { _ in
                    animator().setMagnification(2.5, centeredAt: p)
                }
            }
        }
    }

    /// The scrollable page: the photo sits in the middle with rounded corners and a margin around it.
    final class PhotoPage: NSView {
        let imageView = NSImageView()
        var onClickOutside: () -> Void = {}
        private let margin: CGFloat = 56

        override init(frame: NSRect) {
            super.init(frame: frame)
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.animates = true
            imageView.wantsLayer = true
            imageView.layer?.cornerRadius = 18
            imageView.layer?.cornerCurve = .continuous
            imageView.layer?.masksToBounds = true
            addSubview(imageView)
            addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked(_:))))
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            imageView.frame = photoRect()
        }

        /// natural size, scaled down (never up) to fit inside the margin
        private func photoRect() -> NSRect {
            let box = bounds.insetBy(dx: margin, dy: margin)
            guard let size = imageView.image?.size, size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return box }
            let scale = min(box.width / size.width, box.height / size.height, 1)
            let w = size.width * scale, h = size.height * scale
            return NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h).integral
        }

        @objc private func clicked(_ g: NSClickGestureRecognizer) {
            if !imageView.frame.contains(g.location(in: self)) { onClickOutside() }
        }

        func setMenu(_ items: [(String, () -> Void)]) {
            guard !items.isEmpty else { imageView.menu = nil; return }
            let menu = NSMenu()
            for (title, action) in items { menu.addItem(ClosureMenuItem(title: title, action: action)) }
            imageView.menu = menu
        }
    }

    final class ClosureMenuItem: NSMenuItem {
        private let handler: () -> Void
        init(title: String, action handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func run() { handler() }
    }

    /// keeps the page centred instead of pinned to the corner when it's smaller than the view
    final class CenteringClipView: NSClipView {
        override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
            var rect = super.constrainBoundsRect(proposedBounds)
            guard let doc = documentView else { return rect }
            if rect.width > doc.frame.width { rect.origin.x = (doc.frame.width - rect.width) / 2 }
            if rect.height > doc.frame.height { rect.origin.y = (doc.frame.height - rect.height) / 2 }
            return rect
        }
    }
}

/// Chat wallpaper from the Messenger theme: picture, gradient or nothing.
struct ThemeBackground: View {
    let theme: ChatTheme

    var body: some View {
        ZStack {
            if let bg = theme.background, !bg.isEmpty {
                LinearGradient(colors: bg.count == 1 ? [bg[0], bg[0]] : bg, startPoint: .top, endPoint: .bottom)
            }
            if let img = theme.backgroundImage {
                ThemeImage(path: img)
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

/// Image that stays invisible until loaded (no grey placeholder), for theme art.
struct ThemeImage: View {
    let path: String
    var contentMode: ContentMode = .fill
    @State private var image: NSImage?

    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(width: geo.size.width, height: geo.size.height)
                    // some theme art has a dark line about 0.8% wide down each side, which a wide window
                    // stretches into visible bars; cropping a hair off every edge hides it
                    .scaleEffect(contentMode == .fill ? 1.025 : 1)
                    .clipped()
            }
        }
        .task(id: path) {
            guard let url = Engine.shared.mediaURL(path) else { return }
            image = await ImageCache.shared.load(url, maxPoint: 1400)
        }
    }
}
