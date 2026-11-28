import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ConversationView: View {
    let room: Room
    @Bindable var conv: ConversationModel
    @Environment(AppModel.self) private var app
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorScheme) private var scheme
    @State private var viewerImage: String?
    @State private var dropTargeted = false
    @State private var atBottom = true
    @State private var showInfo = false
    /// whether the chat is narrowed to make room for the info panel
    @State private var infoInset = false
    private let infoWidth: CGFloat = 300
    @State private var highlighted: String?
    @State private var jumpTarget: String?
    /// message whose send time is shown after clicking it
    @State private var timeShown: String?

    private var theme: ChatTheme { conv.theme(scheme) }

    private var isGroup: Bool { !room.isDm && room.memberCount > 2 }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            VStack(spacing: 0) {
                messageList
                ComposerView(conv: conv, theme: theme, quickEmoji: conv.quickEmoji)
            }
            .background { ThemeBackground(theme: theme) }
        }
        // the message list is re-laid out once, never per animation frame
        .padding(.trailing, infoInset ? infoWidth + 1 : 0)
        .overlay(alignment: .trailing) {
            if showInfo {
                HStack(spacing: 0) {
                    Divider()
                    ChatInfoView(room: room, conv: conv,
                                 onOpenImage: { viewerImage = $0 },
                                 onJump: { jumpTarget = $0 })
                        .frame(width: infoWidth)
                        .frame(maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
                .shadow(color: .black.opacity(infoInset ? 0 : 0.18), radius: 8)
                .transition(.move(edge: .trailing))
            }
        }
        .clipped()
        // reach the top edge of the window instead of leaving an empty title bar strip
        .ignoresSafeArea(.container, edges: .top)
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
        .sheet(item: Binding(get: { viewerImage.map { ImageRef(path: $0) } }, set: { viewerImage = $0?.path })) { ref in
            ImageViewer(path: ref.path)
        }
        .onAppear { if room.isUnread { app.markRead(room.roomId) } }
        .task {
            conv.activate()   // messages may have been released to save memory
            await conv.loadSettings()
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
                if showInfo { infoInset = true }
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
            if room.isMuted {
                Image(systemName: "bell.slash.fill").foregroundStyle(.secondary).help("Powiadomienia wyciszone")
            }
            Button(action: toggleInfo) {
                Image(systemName: showInfo ? "info.circle.fill" : "info.circle").font(.system(size: 18))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(theme.titleBarTint ?? theme.accent)
            .help("Ustawienia czatu")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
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
                                   onOpenImage: { viewerImage = $0 },
                                   onJump: { target in jump(to: target, proxy: proxy) },
                                   showTime: timeShown == msg.eventId,
                                   onToggleTime: {
                                       withAnimation(.easeOut(duration: 0.18)) {
                                           timeShown = timeShown == msg.eventId ? nil : msg.eventId
                                       }
                                   })
                            .equatable()
                            .background(highlighted == msg.eventId ? theme.accent.opacity(0.12) : .clear)
                            .animation(.easeOut(duration: 0.6), value: highlighted)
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
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(.regularMaterial).shadow(radius: 2))
                    }
                    .buttonStyle(.plain)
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
        highlighted = eventID
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if highlighted == eventID { highlighted = nil }
        }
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
        a.sender == b.sender && abs(a.ts - b.ts) < 5 * 60 * 1000 && !a.deleted == !b.deleted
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

private struct ImageRef: Identifiable { let path: String; var id: String { path } }

struct ImageViewer: View {
    let path: String
    @Environment(\.dismiss) private var dismiss
    @State private var image: NSImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            if let image {
                ZoomableImage(image: image)
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 10) {
                if let url = Engine.shared.mediaURL(path) {
                    circleButton("arrow.down.to.line", help: "Pobierz") { save(url) }
                }
                circleButton("xmark", help: "Zamknij") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
        }
        .frame(minWidth: 500, idealWidth: 900, maxWidth: .infinity, minHeight: 400, idealHeight: 700, maxHeight: .infinity)
        .task(id: path) {
            guard let url = Engine.shared.mediaURL(path) else { return }
            image = await ImageCache.shared.load(url)
        }
    }

    private func circleButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(.black.opacity(0.55)))
                .overlay(Circle().strokeBorder(.white.opacity(0.15)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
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

/// Image fitted to the view that zooms with pinch / double-click (up to 8×) and pans when zoomed.
struct ZoomableImage: NSViewRepresentable {
    let image: NSImage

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
        let iv = NSImageView()
        iv.image = image
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.animates = true
        scroll.documentView = iv
        let dbl = NSClickGestureRecognizer(target: scroll, action: #selector(FitScrollView.toggleZoom(_:)))
        dbl.numberOfClicksRequired = 2
        iv.addGestureRecognizer(dbl)
        return scroll
    }

    func updateNSView(_ scroll: FitScrollView, context: Context) {
        (scroll.documentView as? NSImageView)?.image = image
    }

    final class FitScrollView: NSScrollView {
        // the image view always has the visible size at 1×, so magnification zooms the fitted image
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

    /// keeps the image centred instead of pinned to the corner when it's smaller than the view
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
                    .clipped()
            }
        }
        .task(id: path) {
            guard let url = Engine.shared.mediaURL(path) else { return }
            image = await ImageCache.shared.load(url, maxPoint: 1400)
        }
    }
}
