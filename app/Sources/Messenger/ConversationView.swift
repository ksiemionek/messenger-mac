import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ConversationView: View {
    let room: Room
    @Bindable var conv: ConversationModel
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @State private var dropTargeted = false
    @State private var atBottom = true
    /// bumped to scroll to the bottom again a few times while a new message's row settles
    @State private var followTick = 0
    /// a new message is settling at the bottom: the list holds to the bottom whatever it measures meanwhile
    @State private var following = false
    /// the user has scrolled this chat themselves since opening it
    @State private var userScrolled = false
    @State private var scrollPhase: ScrollPhase = .idle
    /// last scroll geometry, kept for the blank-chat report (⌥⌘D)
    /// the scroll-to-bottom button; follows atBottom only after a short wait, so it doesn't flash while
    /// a new message pushes the bottom out of view for the moment it takes the list to scroll after it
    @State private var showJump = false
    /// rows the lazy list has on screen, kept outside SwiftUI's state so counting them redraws nothing
    @State private var drawnRows = RowTally()
    /// bumped to throw the message list away and build it again
    @State private var listGeneration = 0
    @State private var listRepairs = 0
    @State private var showInfo = false
    /// whether the chat is narrowed to make room for the info panel
    @State private var infoInset = false
    /// how far the info panel is in (0 = gone, 1 = fully in); stepped frame by frame by `infoSlide`
    @State private var infoProgress: CGFloat = 0
    @State private var infoSlide = FrameTween()
    private let infoWidth: CGFloat = 300
    /// narrowest the messages get; below it bubbles turn into thin columns
    static let minChatWidth: CGFloat = 360
    /// false: the info panel always floats over the chat rather than narrowing it
    @State private var roomForInfo = false
    @State private var highlighted: String?
    @State private var jumpTarget: String?
    @State private var showPins = false
    /// message whose send time is shown after clicking it
    @State private var timeShown: String?
    // search in this conversation
    @State private var searching = false
    @State private var searchText = ""
    @State private var searchResults: [Message] = []
    /// the text the results are for, all its matches, and where the ones not loaded yet start
    @State private var searchedText = ""
    @State private var searchTotal = 0
    @State private var searchNext: Int?
    @State private var searchLoadingMore = false
    @State private var searchIndex = 0
    @State private var searchBusy = false
    /// the list of matches under the search field, like the phone's search results
    @State private var showSearchList = false
    /// height of the header (and search bar); the messages scroll under it
    @State private var headerHeight: CGFloat = 52
    /// height of the composer's glass (attachments, reply banner) over the bottom of the list
    @State private var accessoryHeight: CGFloat = 0
    @FocusState private var searchFocused: Bool

    private var theme: ChatTheme { conv.theme(scheme) }

    private var isGroup: Bool { !room.isDm && room.memberCount > 2 }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                // runs up under the header, which is see-through glass; the top margin keeps the first
                // messages clear of it
                messageList
                    .contentMargins(.top, headerHeight, for: .scrollContent)
                    .contentMargins(.top, headerHeight, for: .scrollIndicators)
                    .contentMargins(.bottom, accessoryHeight, for: .scrollContent)
                    .contentMargins(.bottom, accessoryHeight, for: .scrollIndicators)
                    .clipped()
                    // the messages end at the reply banner's line, which stands on the chat's own background
                    // like the bar under it, as on the phone
                    .mask { VStack(spacing: 0) { Rectangle(); Color.clear.frame(height: accessoryHeight) } }
                ComposerView(conv: conv, theme: theme, quickEmoji: conv.quickEmoji,
                             onAccessoryHeight: { accessoryHeight = $0 })
            }
            .background { ThemeBackground(theme: theme, barFades: true) }
            .overlay(alignment: .top) {
                if searching && showSearchList && !searchResults.isEmpty {
                    searchList.padding(.top, headerHeight)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: searching && showSearchList && !searchResults.isEmpty)
            // above the message list (a later sibling), so it keeps its clicks
            VStack(spacing: 0) {
                // no line under it, like the phone app: the glass alone separates it
                header
                if searching { searchBar; Divider() }
            }
            .background { headerGlass }
            .overlay(alignment: .top) {
                // hangs under the header like the phone's pinned bar; not part of the header's height, so the
                // messages don't move when a pin comes or goes
                if !searching, let pins = conv.settings?.pinned, !pins.isEmpty {
                    PinnedBar(pins: pins, onPick: { m in
                        Task { await show(m.eventId, ts: m.ts) }
                    }, onShowAll: {
                        withAnimation(.easeOut(duration: 0.2)) { showPins = true }
                    })
                    .offset(y: headerHeight)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
        }
        // narrowed (in one step) for the docked info panel when both fit
        // whole points, so the list isn't re-laid out for sub-point changes
        .padding(.trailing, infoInset ? (infoProgress * (infoWidth + 1)).rounded() : 0)
        // the theme carries on under the docked info panel, so it shows through the panel's material
        .background(alignment: .trailing) {
            if infoProgress > 0 && infoInset {
                ThemeBackground(theme: theme, barFades: true).frame(width: infoWidth + 1)
            }
        }
        // like the phone app in dark mode: a black chat (behind the header too) rather than the window's grey,
        // when the theme has no background of its own
        .background { if scheme == .dark && !theme.hasBackground { Color.black.ignoresSafeArea() } }
        .overlay(alignment: .trailing) {
            if infoProgress > 0 {
                HStack(spacing: 0) {
                    if !roomForInfo {
                        // floating over the chat it covers the header's info button; a click beside it closes it
                        Color.clear.contentShape(Rectangle()).onTapGesture(perform: toggleInfo)
                    }
                    // a faint dark edge rather than the system divider, which shows as a white line over a theme
                    Rectangle().fill(Color.black.opacity(0.25)).frame(width: 1)
                    ChatInfoView(room: room, conv: conv,
                                 onOpenImage: { app.viewerImage = $0 },
                                 onJump: { jumpTarget = $0 },
                                 onSearch: openSearch)
                        .frame(width: infoWidth)
                        .frame(maxHeight: .infinity)
                        // see-through: the chat (or its theme) shows blurred behind the panel; black glass in dark mode
                        .background { PanelGlass(dark: scheme == .dark) }
                }
                .shadow(color: .black.opacity(infoInset ? 0 : 0.18), radius: 8)
                // slides in step with the chat's narrowing (same progress, same frame)
                .offset(x: ((1 - infoProgress) * (infoWidth + 1)).rounded())
            }
        }
        // all pinned messages, over this chat only (not the chat list), on a light blur like the photo viewer
        .overlay {
            if showPins {
                PinnedList(pins: conv.settings?.pinned ?? [], onClose: closePins) { m in
                    closePins()
                    Task { await show(m.eventId, ts: m.ts) }
                }
                .transition(.opacity)
            }
        }
        .clipped()
        // reach the top edge of the window instead of leaving an empty title bar strip
        .ignoresSafeArea(.container, edges: .top)
        // the split view won't let the chat list (or a narrow window) squeeze the chat below this
        .frame(minWidth: Self.minChatWidth)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.mxBlue, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.mxBlue.opacity(0.06))
                    .overlay(Text("Upuść, aby dodać").font(.title3.bold()).foregroundStyle(Color.mxBlue))
                    .padding(8)
            }
        }
        .onDrop(of: [.fileURL, .image, .movie], isTargeted: $dropTargeted) { providers in
            Task {
                var urls: [URL] = []
                for p in providers {
                    if let url = await Self.droppedFile(p) { urls.append(url) }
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
        // coming back to the window reads what arrived meanwhile. The window can get the focus before the app
        // counts as active, so both are listened to
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in readIfLooking() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in readIfLooking() }
        // the count can come in just after the window got the focus. Only the count: a chat marked as unread
        // by hand stays that way
        .onChange(of: room.unread) { _, n in
            if n > 0, app.isLooking(at: room.roomId) { app.markRead(room.roomId) }
        }
    }

    private func readIfLooking() {
        if room.isUnread, app.isLooking(at: room.roomId) { app.markRead(room.roomId) }
    }

    /// A file dropped from Finder comes as its URL. One dragged out of Photos (or a browser) is only promised:
    /// the app writes it to a temporary file that disappears afterwards, so it's copied somewhere of our own.
    private static func droppedFile(_ p: NSItemProvider) async -> URL? {
        if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
           let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil),
           FileManager.default.isReadableFile(atPath: url.path) {
            return url
        }
        guard let type = p.registeredTypeIdentifiers.compactMap(UTType.init)
            .first(where: { $0.conforms(to: .image) || $0.conforms(to: .movie) }) else { return nil }
        return await withCheckedContinuation { cont in
            _ = p.loadFileRepresentation(forTypeIdentifier: type.identifier) { src, _ in
                guard let src else { cont.resume(returning: nil); return }
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("messenger-photos", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var name = src.lastPathComponent
                if name.isEmpty { name = "Zdjęcie.\(type.preferredFilenameExtension ?? "jpg")" }
                let dst = dir.appendingPathComponent(name)
                cont.resume(returning: (try? FileManager.default.copyItem(at: src, to: dst)) != nil ? dst : nil)
            }
        }
    }

    /// Slides the info panel in or out while the chat narrows (or widens) with it. Both are driven from one
    /// progress value stepped every frame, not a SwiftUI animation: the message list can't follow an
    /// animated width (its rows jump to the final width and then shake), but it lays out fine at each
    /// real width along the way.
    private func toggleInfo() {
        showInfo.toggle()
        infoSlide.run(from: infoProgress, to: showInfo ? 1 : 0, duration: 0.28) { infoProgress = $0 }
    }

    /// Behind the header: the theme's own title-bar colour, or glass the scrolled-up messages show
    /// through (black glass in dark mode, like the phone app).
    @ViewBuilder private var headerGlass: some View {
        if let bar = theme.titleBar {
            bar
        } else {
            PanelGlass(dark: scheme == .dark)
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
                                .font(.caption).foregroundStyle(theme.metaText(scheme))
                                .padding(.top, 14).padding(.bottom, 4)
                        }
                        MessageRow(msg: msg, layout: layout(i), isGroupChat: isGroup, conv: conv, theme: theme,
                                   onOpenImage: { app.viewerImage = $0 },
                                   onJump: { target in jump(to: target, proxy: proxy) },
                                   showTime: timeShown == msg.eventId,
                                   onToggleTime: { toggleTime(msg.eventId) },
                                   highlighted: highlighted == msg.eventId,
                                   seenBy: timeShown == msg.eventId && !msg.isSystem ? conv.seenBy(i) : nil,
                                   // everyone but me, and but the sender too when it isn't me
                                   seenTotal: max((conv.members.isEmpty ? room.memberCount : conv.members.count) - (msg.fromMe ? 1 : 2), 1),
                                   timeAbove: needsSeparator(i))
                            .equatable()
                            .id(msg.eventId)
                            .onAppear { drawnRows.ids.insert(msg.eventId) }
                            .onDisappear { drawnRows.ids.remove(msg.eventId) }
                    }
                    let typers = app.typingNames(in: room.roomId)
                    if !typers.isEmpty {
                        HStack(alignment: .bottom, spacing: 8) {
                            Avatar(path: nil, name: typers.first ?? "", size: MessageRow.avatarSize)
                            TypingDots()
                                .padding(.horizontal, 14).padding(.vertical, 12)
                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            Spacer()
                        }
                        .padding(.leading, MessageRow.avatarLeading).padding(.top, 6)
                        .id("typing")
                    }
                    if conv.hasNewer {
                        HStack { ProgressView().controlSize(.small) }
                            .frame(height: 40)
                            .onAppear { Task { await conv.loadNewer() } }
                    }
                    Color.clear.frame(height: 8).id("bottom")
                }
                // no scroll bar: the list scrolls by wheel and trackpad, and messages reach nearer the edge
                .noScrollBar()
            }
            // Built again once the messages are in: a list that appeared empty and then got a whole chat at
            // once settled where the lazy stack had drawn nothing, and stayed blank until scrolled. Built with
            // the messages already there, as when a chat is opened a second time, it starts at the bottom.
            .id("\(listGeneration)-\(conv.isLoaded)")
            .defaultScrollAnchor(.bottom)
            // Now and then a chat opened with its messages loaded but none on screen: the list sat in blank
            // space the lazy stack hadn't drawn, until another chat was opened and this one again. Not
            // reproduced, so this notices it instead: nothing drawn shortly after loading takes the list to
            // the bottom, and if that doesn't help it's built again, like reopening the chat does.
            .task(id: "\(conv.isLoaded)-\(listGeneration)") {
                guard conv.isLoaded else { return }
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                guard !conv.messages.isEmpty, drawnRows.ids.isEmpty else { return }
                var tx = Transaction(); tx.disablesAnimations = true
                withTransaction(tx) { proxy.scrollTo("bottom", anchor: .bottom) }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard !conv.messages.isEmpty, drawnRows.ids.isEmpty, listRepairs < 3 else { return }
                drawnRows.ids.removeAll()
                listRepairs += 1
                listGeneration += 1
            }
            // The blank chat still came back with rows counted as drawn, so on opening the list is also
            // taken to the bottom a few more times while it settles, unless the user has started scrolling;
            // that's what sending a message did, which brought the chat back.
            .task(id: "open-\(conv.isLoaded)-\(listGeneration)") {
                guard conv.isLoaded else { return }
                for ms in [60, 200, 450, 900, 1800] {
                    do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }
                    guard !userScrolled, !conv.messages.isEmpty else { return }
                    var tx = Transaction(); tx.disablesAnimations = true
                    withTransaction(tx) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onScrollPhaseChange { _, phase in
                scrollPhase = phase
                if phase == .interacting || phase == .decelerating || phase == .tracking { userScrolled = true }
            }
            // a list resting at the bottom stays there as messages come in, rows grow or the composer's
            // glass appears, without scrolling to catch up; scrolled up to read, it stays put
            .defaultScrollAnchor(atBottom || following ? .bottom : nil, for: .sizeChanges)
            .scrollContentBackground(.hidden)
            // At the bottom by where the list is scrolled to (within a little slack), not by whether the last
            // row is on screen: a lazy list reports rows coming and going late and out of order while new
            // messages are inserted, which brought the scroll-to-bottom button up after sending two in a row.
            .onScrollGeometryChange(for: BottomState.self) { g in
                // the end of a stretch of old history isn't the bottom: the newest messages are further on
                BottomState(bottom: !conv.hasNewer && g.contentOffset.y + g.containerSize.height >= g.contentSize.height - g.contentInsets.bottom - 60,
                            height: g.contentSize.height)
            } action: { old, new in
                // Only scrolling takes the list off the bottom, not the content growing under it (a click
                // unfolding a message's time, a reaction landing): that left it "not at the bottom" for a
                // moment, which let go of the bottom anchor so the composer covered the message.
                if new.bottom || scrollPhase != .idle || old.height == new.height { atBottom = new.bottom }
                // resting at the bottom and the content grew or shrank (a message landing or confirmed, its
                // neighbours' corners easing, a reaction): back to the bottom in the same pass, so it never
                // shows the list slipping under the composer and snapping back
                else if atBottom && !new.bottom && old.height != new.height {
                    var tx = Transaction(); tx.disablesAnimations = true
                    withTransaction(tx) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onChange(of: conv.bottomVersion) {
                // straight to the new message, like the phone app, rather than scrolling down to it
                if atBottom || conv.messages.last?.fromMe == true {
                    var tx = Transaction(); tx.disablesAnimations = true
                    withTransaction(tx) { proxy.scrollTo("bottom", anchor: .bottom) }
                    atBottom = true
                    following = true
                    followTick += 1
                }
            }
            // The lazy list places a new row by an estimated height and only then measures it (and the typing
            // dots go away, the seen line moves), so the first scroll could stop a little short and leave the
            // new message cut off. Scrolling again as the layout settles lands on the real bottom.
            .task(id: followTick) {
                guard followTick > 0 else { return }
                defer { following = false }
                // held at the bottom every frame while the rows around it settle (the new row measured, its
                // neighbours' corners and gaps easing, a clicked message folding away), so everything moves
                // together instead of slipping under the composer and snapping back
                let start = Date()
                while Date().timeIntervalSince(start) < 0.7 {
                    // the user scrolling away meanwhile ends it
                    guard scrollPhase == .idle || scrollPhase == .animating else { return }
                    var tx = Transaction(); tx.disablesAnimations = true
                    withTransaction(tx) { proxy.scrollTo("bottom", anchor: .bottom) }
                    atBottom = true
                    do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
                }
            }
            .onChange(of: conv.listReset) {
                // back from old history: a list built afresh starts at the bottom, where scrolling the old
                // one there left it blank
                drawnRows.ids.removeAll()
                userScrolled = false
                atBottom = true
                listGeneration += 1
            }
            .onChange(of: conv.pinsRequest) {
                withAnimation(.easeOut(duration: 0.2)) { showPins = true }
            }
            .onChange(of: jumpTarget) {
                if let t = jumpTarget { jump(to: t, proxy: proxy); jumpTarget = nil }
            }
            .onChange(of: app.typingNames(in: room.roomId).isEmpty) {
                if atBottom { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }; followTick += 1 }
            }
            .task(id: atBottom) {
                if atBottom { showJump = false; return }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                showJump = true
            }
            .overlay(alignment: .bottomTrailing) {
                if showJump {
                    Button {
                        if conv.hasNewer {
                            Task { await conv.returnToLatest() }
                        } else {
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                    } label: {
                        // a solid round button like the phone app's, not Liquid Glass
                        Image(systemName: "arrow.down")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(theme.iconTint)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(scheme == .dark ? Color(white: 0.17) : .white))
                            .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PlainIconButtonStyle())
                    .accessibilityLabel("Przewiń na dół")
                    .padding(16)
                    .padding(.bottom, accessoryHeight)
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

    private func closePins() {
        withAnimation(.easeOut(duration: 0.18)) { showPins = false }
    }

    // MARK: search in conversation

    private func openSearch() {
        searching = true
        searchFocused = true
    }

    private func closeSearch() {
        searching = false
        searchText = ""
        setResults(nil, for: "")
        searchIndex = 0
        showSearchList = false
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
                Text(searchResults.isEmpty ? "Brak wyników" : "\(searchIndex + 1) z \(searchTotal)")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { showSearchList.toggle() } label: { Image(systemName: "list.bullet") }
                .disabled(searchResults.isEmpty)
                .help(showSearchList ? "Ukryj wyniki" : "Pokaż wszystkie wyniki")
            Button { step(1) } label: { Image(systemName: "chevron.up") }
                .disabled(searchIndex + 1 >= searchTotal)
                .help("Starsze")
            Button { step(-1) } label: { Image(systemName: "chevron.down") }
                .disabled(searchIndex == 0 || searchResults.isEmpty)
                .help("Nowsze")
            Button("Gotowe", action: closeSearch)
                .foregroundStyle(theme.titleBarTint ?? theme.accent)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 6)
        // no background of its own: the header's (theme colour or glass) is already behind it, and a colour
        // here ran up under the title bar and covered the header
        .task(id: searchText) {
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard q.count >= 2 else { setResults(nil, for: ""); searchBusy = false; return }
            searchBusy = true
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let found = await conv.search(q)
            guard !Task.isCancelled else { return }
            searchBusy = false
            setResults(found, for: q)
            searchIndex = 0
            // the matches as a list first; picking one (or the arrows / Return) goes to it in the chat
            showSearchList = !searchResults.isEmpty
        }
    }

    private func setResults(_ page: SearchResponse?, for text: String) {
        searchResults = page?.results.map(\.message) ?? []
        searchedText = text
        searchLoadingMore = false
        searchNext = page?.next
        searchTotal = searchNext == nil ? searchResults.count : page?.total ?? searchResults.count
    }

    /// Adds the next page of older matches, if there is one.
    private func loadMoreResults() async {
        guard let from = searchNext, !searchLoadingMore else { return }
        let text = searchedText
        searchLoadingMore = true
        defer { searchLoadingMore = false }
        let page = await conv.search(text, from: from)
        // another search started meanwhile
        guard let page, text == searchedText, from == searchNext else { return }
        // a message that came in between pages moves the rest down by one, so one match can come twice
        let known = Set(searchResults.map(\.eventId))
        searchResults += page.results.map(\.message).filter { !known.contains($0.eventId) }
        searchNext = page.next
        searchTotal = page.next == nil ? searchResults.count : max(page.total ?? 0, searchResults.count)
    }

    /// Every match: who wrote it, the text with the match in bold, and when.
    private var searchList: some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(searchResults.enumerated()), id: \.element.eventId) { i, m in
                    Button { pick(i) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Avatar(path: m.senderAvatar, name: m.senderName, size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.fromMe ? String(localized: "Ty") : conv.displayName(m.sender, fallback: m.senderName))
                                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                (Text(Self.bolded(Self.snippet(m.body, q), q)) + Text(" · " + TimeFormat.short(m.date)).foregroundColor(.secondary))
                                    .font(.system(size: 12.5)).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowButtonStyle())
                }
                if searchNext != nil {
                    // a new id for each page, so reaching the end of that page loads the one after it
                    ProgressView().controlSize(.small).padding(8)
                        .id("more-\(searchResults.count)")
                        .task { await loadMoreResults() }
                }
            }
            .padding(6)
        }
        .frame(maxHeight: 340)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func pick(_ i: Int) {
        searchIndex = i
        showSearchList = false
        let m = searchResults[i]
        Task { await show(m.eventId, ts: m.ts) }
    }

    /// the part of a long message around the first match
    private static func snippet(_ body: String, _ q: String) -> String {
        let flat = body.replacingOccurrences(of: "\n", with: " ")
        guard flat.count > 90, let r = flat.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return flat }
        let start = flat.index(r.lowerBound, offsetBy: -30, limitedBy: flat.startIndex) ?? flat.startIndex
        return (start == flat.startIndex ? "" : "…") + flat[start...]
    }

    private static func bolded(_ text: String, _ q: String) -> AttributedString {
        var out = AttributedString(text)
        guard !q.isEmpty else { return out }
        var from = text.startIndex
        while let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
            if let a = AttributedString.Index(r.lowerBound, within: out), let b = AttributedString.Index(r.upperBound, within: out) {
                out[a..<b].font = .system(size: 12.5, weight: .bold)
            }
            from = r.upperBound
        }
        return out
    }

    /// +1 goes to the next older match, -1 to the next newer one.
    private func step(_ d: Int) {
        if showSearchList, d == 1, searchIndex == 0, !searchResults.isEmpty {
            // Return on a fresh list opens the newest match
            pick(0)
            return
        }
        showSearchList = false
        let i = searchIndex + d
        Task {
            // the list may be loading that same page already
            while searchLoadingMore { try? await Task.sleep(for: .milliseconds(30)) }
            if i >= searchResults.count { await loadMoreResults() }
            guard searching, searchIndex + d == i, searchResults.indices.contains(i) else { return }
            searchIndex = i
            let m = searchResults[i]
            await show(m.eventId, ts: m.ts)
        }
    }

    /// Loads history back to the message if needed, then scrolls to it and highlights it.
    private func show(_ eventID: String, ts: Int64) async {
        guard await conv.loadUntil(eventID, ts: ts) else { return }
        atBottom = false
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

    /// Shows or hides a message's time and "seen by". The row itself unfolds them frame by frame (see
    /// MessageRow.reveal): a SwiftUI animation would grow it downwards first and let the list catch up
    /// with its bottom only at the end, which looked like a jump.
    private func toggleTime(_ id: String) {
        var tx = Transaction(); tx.disablesAnimations = true
        withTransaction(tx) { timeShown = timeShown == id ? nil : id }
    }

    private func sameGroup(_ a: Message, _ b: Message) -> Bool {
        // an unsent message stays in its sender's run, 2 pt from its neighbours, like in the phone app
        a.sender == b.sender && abs(a.ts - b.ts) < 5 * 60 * 1000
    }

    private func layout(_ i: Int) -> MessageLayout {
        let msgs = conv.messages
        let m = msgs[i]
        // a clicked message stands on its own, like on the phone: fully rounded, apart from its
        // neighbours, which round off and stand apart too
        let clicked = timeShown == m.eventId
        // someone's read-receipt picture under a message splits the run there too, like on the phone: a
        // message sent after it stands apart until they read on and the picture moves down, then they join
        let readers = conv.readers(after: i)
        let readAbove = i > 0 && !conv.readers(after: i - 1).isEmpty
        let first = i == 0 || needsSeparator(i) || !sameGroup(msgs[i - 1], m) || clicked || timeShown == msgs[i - 1].eventId
            || readAbove
        let named = isGroup && first
        // a reply stands apart from the message before it, whose bottom corners round off, as on the phone
        let opensReply = m.replyTo != nil
        let last = i == msgs.count - 1 || needsSeparator(i + 1) || !sameGroup(msgs[i + 1], m) || clicked
            || timeShown == msgs[i + 1].eventId || !readers.isEmpty
        return MessageLayout(
            firstInGroup: first || opensReply,
            lastInGroup: last || (i + 1 < msgs.count && msgs[i + 1].replyTo != nil),
            showName: named,
            showAvatar: last,
            // only under the very last message, when it's mine
            showStatus: m.fromMe && i == msgs.count - 1,
            readers: readers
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
        // plain frosted glass, like the other panels, rather than Liquid Glass
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(.ultraThinMaterial))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(PlainIconButtonStyle())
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
    /// the chat's own background fades into the bars; a preview (the theme picker) shows the picture as it is
    var barFades = false
    var body: some View {
        ZStack {
            if let bg = theme.background, !bg.isEmpty {
                LinearGradient(colors: bg.count == 1 ? [bg[0], bg[0]] : bg, startPoint: .top, endPoint: .bottom)
            }
            if let img = theme.backgroundImage {
                ThemeImage(path: img, edgeFades: barFades)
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
    /// For a chat's background. Theme art is square and fades into a plain colour along its top and bottom;
    /// a wide window scales it up and crops those fades away. So fades read off the picture are always drawn
    /// over it, sized by the window's height (moving with the picture as it gets taller) and only stretched
    /// sideways as it gets wider.
    var edgeFades = false
    @State private var image: NSImage?
    @State private var fades: EdgeFades?

    static let overscan: CGFloat = 1.025

    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(width: geo.size.width, height: geo.size.height)
                    // some theme art has a dark line about 0.8% wide down each side, which a wide window
                    // stretches into visible bars; cropping a hair off every edge hides it
                    .scaleEffect(contentMode == .fill ? Self.overscan : 1)
                    .clipped()
                    .overlay {
                        if edgeFades, let fades {
                            fades.view(height: geo.size.height)
                        }
                    }
            }
        }
        .task(id: path) {
            guard let url = Engine.shared.mediaURL(path) else { return }
            image = await ImageCache.shared.load(url, maxPoint: 1400)
            if edgeFades, let image {
                fades = EdgeFades(image)
                if let fades { EdgeFades.bottomColors[path] = fades.bottom.color }
            }
        }
    }
}

/// A theme picture's top and bottom fades as gradients in points at the usual window size: for each row
/// near an edge, how close it is to the edge's own colour, averaged across the picture.
struct EdgeFades {
    let top: Side
    let bottom: Side

    /// The colour each theme picture fades into at its bottom, by path: what the bar under the messages
    /// shows, so the reply banner above it can take the same solid colour.
    @MainActor static var bottomColors: [String: Color] {
        get { EdgeColorStore.shared.colors }
        set { EdgeColorStore.shared.colors = newValue }
    }


    init?(_ image: NSImage) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rows = 256, cols = 48
        var px = [UInt8](repeating: 0, count: rows * cols * 4)
        guard let ctx = CGContext(data: &px, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: cols * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        // the first row in memory is the picture's top
        func pixel(_ r: Int, _ c: Int) -> (Double, Double, Double) {
            let i = (r * cols + c) * 4
            return (Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
        }
        func rowMean(_ r: Int) -> (Double, Double, Double) {
            var t = (0.0, 0.0, 0.0)
            for c in 0..<cols { let p = pixel(r, c); t.0 += p.0; t.1 += p.1; t.2 += p.2 }
            return (t.0 / Double(cols), t.1 / Double(cols), t.2 / Double(cols))
        }
        let rgb = (0..<rows).map(rowMean)
        /// how far a row is from the edge colour where it's furthest (its 90th percentile), so a row counts
        /// as plain only when hardly anything on it isn't
        func spread(_ r: Int, from e: (Double, Double, Double)) -> Double {
            let d = (0..<cols).map { c -> Double in let p = pixel(r, c); return abs(p.0 - e.0) + abs(p.1 - e.1) + abs(p.2 - e.2) }.sorted()
            return d[cols * 9 / 10]
        }
        func side(_ order: [Int]) -> Side {
            let e = rgb[order[0]]
            let band = order.prefix(rows * 45 / 100)                     // fades stay within 45% of the picture
            let d = band.map { spread($0, from: e) }
            let far = max(d.max() ?? 1, 1)
            var alpha: [Double] = []
            var low = 1.0
            for v in d { low = min(low, 1 - min(1, v / far)); alpha.append(low) }   // never rises again inward
            let plain = alpha.firstIndex(where: { $0 < 0.9 }) ?? 0
            let gone = alpha.firstIndex(where: { $0 < 0.05 }) ?? alpha.count
            return Side(color: Color(.sRGB, red: e.0 / 255, green: e.1 / 255, blue: e.2 / 255),
                        plain: CGFloat(plain) / CGFloat(rows), gone: CGFloat(max(gone, plain + 1)) / CGFloat(rows))
        }
        top = side(Array(0..<rows))
        bottom = side(Array((0..<rows).reversed()))
    }

    /// One edge's fade, in shares of the picture's height from its edge: plain up to `plain`, gone by `gone`.
    struct Side { let color: Color; let plain: CGFloat; let gone: CGFloat }


    /// Both fades over a background `height` tall, placed from its middle, where the picture is centred, and
    /// sized by the height alone: a taller window moves them out with the picture, a wider one leaves them be.
    /// the plain band this much narrower than the picture's own, as a share of its height (chosen by eye)
    static let thin: CGFloat = 0.063
    /// and the fade reaching this much further
    static let extend: CGFloat = 0.082
    /// the S curve raised to this power: the fade starts gently and keeps most of the picture showing
    static let curve = 3.0

    func view(height: CGFloat) -> some View {
        func gradient(_ s: Side, fromTop: Bool) -> LinearGradient {
            // the picture's height as the window's height sets it; its width (which in a wide window scales the
            // picture up further) is left out, so widening only stretches the fades sideways
            let pic = height * ThemeImage.overscan
            // distances from the middle where it's plain and where it's gone
            let plainAt = pic / 2 - pic * max(0, s.plain - Self.thin)
            let goneAt = pic / 2 - pic * (s.gone + Self.extend)
            let n = 96
            let stops = (0...n).map { i -> Gradient.Stop in
                let y = height * CGFloat(i) / CGFloat(n)                 // from the top
                let fromMiddle = fromTop ? height / 2 - y : y - height / 2
                let t = plainAt > goneAt ? (fromMiddle - goneAt) / (plainAt - goneAt) : (fromMiddle >= plainAt ? 1 : 0)
                let c = Double(min(1, max(0, t)))
                return .init(color: s.color.opacity(pow(c * c * (3 - 2 * c), Self.curve)), location: CGFloat(i) / CGFloat(n))
            }
            return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
        }
        return ZStack { gradient(top, fromTop: true); gradient(bottom, fromTop: false) }
    }
}


/// Frosted glass for the header and the info panel: blurs what's behind it, darkened to near-black in
/// dark mode so it reads as black glass over the black chat.
struct PanelGlass: View {
    let dark: Bool
    var body: some View {
        ZStack {
            Rectangle().fill(dark ? .ultraThinMaterial : .regularMaterial)
            // the dark material is a grey haze; "plus darker" with near-white takes that grey off
            // (black stays black) while brighter things under the glass still glow through
            if dark { Color(white: 0.9).blendMode(.plusDarker) }
        }
        .compositingGroup()
    }
}

/// Steps a value from one number to another over a short time, once per screen refresh (ease-out
/// cubic), setting it without any SwiftUI animation so each frame is an ordinary layout. Paced by the
/// display link rather than a timer, so updates land evenly, one per frame drawn.
@MainActor final class FrameTween: NSObject {
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.28
    private var from: CGFloat = 0
    private var to: CGFloat = 0
    private var set: (CGFloat) -> Void = { _ in }

    func run(from: CGFloat, to: CGFloat, duration: CFTimeInterval, set: @escaping (CGFloat) -> Void) {
        link?.invalidate()
        self.from = from; self.to = to; self.duration = duration; self.set = set
        start = CACurrentMediaTime()
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { apply(1); return }
        let l = screen.displayLink(target: self, selector: #selector(step(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func step(_ l: CADisplayLink) {
        // aim at the moment this frame reaches the screen
        let p = min(1, (l.targetTimestamp - start) / duration)
        apply(p)
        if p >= 1 { l.invalidate(); link = nil }
    }

    private func apply(_ p: Double) {
        let eased = 1 - pow(1 - p, 3)
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) { set(from + (to - from) * eased) }
    }
}


/// Which message rows are on screen; a plain class so updating it doesn't redraw the conversation.
final class RowTally {
    var ids = Set<String>()
}

struct BottomState: Equatable { var bottom: Bool; var height: CGFloat }

@MainActor @Observable final class EdgeColorStore {
    static let shared = EdgeColorStore()
    var colors: [String: Color] = [:]
}

/// The chat's newest pinned message under the header, on grey glass like the phone app. A click jumps to
/// it; the chevron opens the list of all of them.
struct PinnedBar: View {
    let pins: [Message]
    let onPick: (Message) -> Void
    let onShowAll: () -> Void

    var body: some View {
        if let m = pins.first {
            HStack(spacing: 12) {
                Button { onPick(m) } label: {
                    HStack(spacing: 12) {
                        thumb(m)
                        Text(label(m)).font(.system(size: 14)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(m.senderName)
                Button(action: onShowAll) {
                    Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(pins.count > 1 ? "Pokaż wszystkie przypięte (\(pins.count))" : "Przypięte wiadomości")
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(.white)
            .background {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Color(white: 0.35).opacity(0.35)
                }
            }
            .environment(\.colorScheme, .dark)
        }
    }

    @ViewBuilder private func thumb(_ m: Message) -> some View {
        if let media = m.media, m.kind == "image" || m.kind == "video" || m.kind == "sticker" {
            RemoteImage(path: media.thumb ?? media.url, maxPoint: 72)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 7))
        } else {
            Image(systemName: "pin.fill").font(.system(size: 14))
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.12)))
        }
    }

    private func label(_ m: Message) -> String { pinLabel(m) }
}

func pinLabel(_ m: Message) -> String {
    let body = m.body.trimmingCharacters(in: .whitespacesAndNewlines)
    if !body.isEmpty { return body }
    switch m.kind {
    case "image": return String(localized: "Obraz")
    case "video": return String(localized: "Film")
    case "audio": return String(localized: "Wiadomość głosowa")
    case "file": return m.media?.name ?? String(localized: "Plik")
    case "sticker": return String(localized: "Naklejka")
    case "location": return String(localized: "Lokalizacja")
    default: return String(localized: "Wiadomość")
    }
}

/// All pinned messages, like the phone's "Pinned messages" sheet: each with its sender, the message itself
/// (photo or bubble), the day it was sent and a chevron. Shown over the chat on a light blur; clicking beside
/// the list or pressing Esc closes it, clicking a message jumps to it.
struct PinnedList: View {
    @Environment(\.colorScheme) private var scheme
    let pins: [Message]
    let onClose: () -> Void
    let onPick: (Message) -> Void

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("dd MMM")
        return f
    }()
    private static let dayYear: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("dd MMM yyyy")
        return f
    }()

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.5)
                .glassBackground(in: Rectangle())
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
            VStack(spacing: 0) {
                ZStack {
                    Text("Przypięte wiadomości").font(.system(size: 17, weight: .semibold))
                    HStack {
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color.primary.opacity(0.1)))
                        }
                        .buttonStyle(.plain)
                        .help("Zamknij")
                    }
                }
                .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 12)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(pins) { m in
                            row(m)
                            if m.id != pins.last?.id { Divider().padding(.leading, 60) }
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.automatic)
            }
            .frame(maxWidth: 560)
            // glass over a darker backdrop, lifted a little so it stands apart from the blurred chat behind it
            .background {
                let lift = 0.12
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(.regularMaterial)
                    RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(scheme == .dark ? lift : lift * 2))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.25), radius: 20, y: 6)
            .padding(.horizontal, 24).padding(.top, 70).padding(.bottom, 40)
        }
        .background {
            Button("", action: onClose).keyboardShortcut(.cancelAction).hidden()
        }
    }

    private func row(_ m: Message) -> some View {
        Button { onPick(m) } label: { rowContent(m) }.buttonStyle(.plain)
    }

    private func rowContent(_ m: Message) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            Avatar(path: m.senderAvatar, name: m.senderName, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(m.senderName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Text(dayText(m.date)).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    content(m)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func content(_ m: Message) -> some View {
        if let media = m.media, m.kind == "image" || m.kind == "video" || m.kind == "sticker" {
            let w = CGFloat(media.width ?? 1), h = CGFloat(media.height ?? 1)
            let scale = min(260 / max(w, 1), 220 / max(h, 1))
            RemoteImage(path: media.thumb ?? media.url, maxPoint: 260)
                .frame(width: max(60, w * scale), height: max(60, h * scale))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay {
                    if m.kind == "video" {
                        Image(systemName: "play.fill").font(.title2).foregroundStyle(.white).shadow(radius: 3)
                    }
                }
        } else {
            Text(pinLabel(m))
                .font(.system(size: 14))
                .lineLimit(6)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.secondary.opacity(0.18)))
                .frame(maxWidth: 380, alignment: .leading)
        }
    }

    private func dayText(_ d: Date) -> String {
        Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? Self.day.string(from: d) : Self.dayYear.string(from: d)
    }
}
