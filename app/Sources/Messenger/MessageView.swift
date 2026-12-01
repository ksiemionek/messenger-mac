import SwiftUI
import AppKit

struct MessageLayout: Equatable {
    var firstInGroup: Bool
    var lastInGroup: Bool
    var showName: Bool
    var showAvatar: Bool
    var showStatus: Bool
    var readers: [ReadReceipt]
}

/// Lets the child be at most `max` wide but otherwise hug its content
/// (unlike .frame(maxWidth:), which stretches to the max).
struct MaxWidth: Layout {
    let max: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let w = min(proposal.width ?? max, max)
        return child.sizeThatFits(ProposedViewSize(width: w, height: nil))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// Copies a full-size image from the engine to the clipboard.
enum ImageClipboard {
    /// GIFs also keep their original data so they stay animated where that's supported.
    static func copy(_ url: URL) async {
        guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([image])
        if data.starts(with: Array("GIF8".utf8)) {
            pb.setData(data, forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        }
    }
}

/// Text with clickable links. NSDataDetector is costly to create and run, so it is shared and its results cached.
enum Linkifier {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private final class Box { let value: AttributedString; init(_ v: AttributedString) { value = v } }
    private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 2000; return c }()

    static func attributed(_ text: String) -> AttributedString {
        // links need a dot or a scheme; skip the detector for plain chat lines
        guard text.contains(".") || text.contains(":") else { return AttributedString(text) }
        if let hit = cache.object(forKey: text as NSString) { return hit.value }
        var attr = AttributedString(text)
        if let detector {
            let ns = text as NSString
            for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let url = match.url, let range = Range(match.range, in: text),
                      let lower = AttributedString.Index(range.lowerBound, within: attr),
                      let upper = AttributedString.Index(range.upperBound, within: attr) else { continue }
                attr[lower..<upper].link = url
                attr[lower..<upper].underlineStyle = .single
            }
        }
        cache.setObject(Box(attr), forKey: text as NSString)
        return attr
    }
}

struct MessageRow: View, Equatable {
    /// right margin of my messages: the scroll bar runs down the middle of it
    static let trailingLane: CGFloat = 18

    /// Rows only re-render when their own data changes, not whenever the chat view does
    /// (the callbacks are new closures every time, so they're left out of the comparison).
    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.msg == b.msg && a.layout == b.layout && a.isGroupChat == b.isGroupChat
            && a.showTime == b.showTime && a.highlighted == b.highlighted && a.conv === b.conv && a.theme == b.theme
    }

    let msg: Message
    let layout: MessageLayout
    let isGroupChat: Bool
    let conv: ConversationModel
    let theme: ChatTheme
    var onOpenImage: (String) -> Void
    var onJump: (String) -> Void
    /// show the send time above the message (toggled by clicking it)
    var showTime = false
    var onToggleTime: () -> Void = {}
    /// briefly brightened and enlarged after jumping to it (e.g. from a reply)
    var highlighted = false

    @Environment(\.colorScheme) private var scheme
    @AppStorage(PrefKey.textScale) private var textScale = 1.0
    @State private var hovering = false
    @State private var showPicker = false

    private var incomingColor: Color { theme.incomingSolid(scheme) }
    private var metaColor: Color { theme.hasBackground ? theme.secondaryTextColor : .secondary }
    private var side: HorizontalAlignment { msg.fromMe ? .trailing : .leading }
    private var hasReactions: Bool { msg.reactions?.isEmpty == false }

    @ViewBuilder var body: some View {
        if msg.isSystem { systemLine } else { bubbleBody }
    }

    /// A note from Messenger itself, centred and grey, like on the phone.
    private var systemLine: some View {
        VStack(spacing: 2) {
            if showTime {
                Text(TimeFormat.separator(msg.date))
                    .font(.caption).foregroundStyle(metaColor)
                    .padding(.top, 6)
            }
            Text(msg.body)
                .font(.system(size: 12 * textScale))
                .foregroundStyle(metaColor)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
                .simultaneousGesture(TapGesture().onEnded { onToggleTime() })
            footer
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private var bubbleBody: some View {
        VStack(alignment: side, spacing: 2) {
            if showTime {
                Text(msg.edited ? String(localized: "Wiadomość edytowana · \(TimeFormat.separator(msg.date))") : TimeFormat.separator(msg.date))
                    .font(.caption)
                    .foregroundStyle(metaColor)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10).padding(.bottom, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if layout.showName && !msg.fromMe {
                Text(conv.displayName(msg.sender, fallback: msg.senderName))
                    .font(.caption).foregroundStyle(metaColor)
                    .padding(.leading, 12 + 28 + 8 + 4)
                    .padding(.top, 6)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if msg.fromMe { Spacer(minLength: 80) }
                if !msg.fromMe { avatarSlot.padding(.leading, 12).padding(.bottom, hasReactions ? 16 : 0) }
                VStack(alignment: side, spacing: 3) {
                    if let reply = msg.replyTo { replyQuote(reply) }
                    HStack(alignment: .center, spacing: 6) {
                        if msg.fromMe { actions }
                        MaxWidth(max: 520) { content }
                            .scaleEffect(highlighted ? 1.08 : 1, anchor: msg.fromMe ? .trailing : .leading)
                            .brightness(highlighted ? 0.16 : 0)
                            .animation(.spring(response: 0.32, dampingFraction: 0.55), value: highlighted)
                            .simultaneousGesture(TapGesture().onEnded { onToggleTime() })
                            .overlay(alignment: msg.fromMe ? .bottomLeading : .bottomTrailing) { reactionsBadge }
                            .contextMenu { menuItems }
                            .padding(.bottom, hasReactions ? 16 : 0)
                        if !msg.fromMe { actions }
                    }
                }
                if !msg.fromMe { Spacer(minLength: 80) }
            }
            .padding(.trailing, msg.fromMe ? Self.trailingLane : 0)
            footer
        }
        // like the phone app: about 10 pt between people, 2 pt between one person's bubbles
        .padding(.top, layout.firstInGroup ? 10 : 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var avatarSlot: some View {
        if layout.showAvatar {
            Avatar(path: msg.senderAvatar, name: msg.senderName, size: 28)
        } else {
            Color.clear.frame(width: 28, height: 28)
        }
    }

    // MARK: content

    @ViewBuilder private var content: some View {
        if msg.deleted {
            Text(msg.fromMe ? "Usunąłeś wiadomość" : "\(firstName) usunął(a) wiadomość")
                .italic()
                .font(.system(size: 14 * textScale))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .overlay(bubbleShape.stroke(Color.secondary.opacity(0.4), lineWidth: 1))
        } else if msg.kind == "notice" && msg.body.hasPrefix("Failed to transfer") {
            FailedMediaView(msg: msg, conv: conv, shape: bubbleShape, textScale: textScale)
        } else if msg.isOnlyEmoji {
            Text(msg.body).font(.system(size: 40 * textScale))
        } else {
            VStack(alignment: side, spacing: 2) {
                if let media = msg.media { mediaView(media) }
                if msg.kind == "location" { locationView }
                if !msg.body.isEmpty || msg.kind == "text" { textBubble }
                if let link = msg.links?.first, !link.url.isEmpty { linkCard(link) }
            }
        }
    }

    private var firstName: String {
        let n = conv.displayName(msg.sender, fallback: msg.senderName)
        return n.split(separator: " ").first.map(String.init) ?? n
    }

    private var bubbleShape: UnevenRoundedRectangle {
        let big: CGFloat = 18, small: CGFloat = 5
        if msg.fromMe {
            return UnevenRoundedRectangle(topLeadingRadius: big, bottomLeadingRadius: big,
                                          bottomTrailingRadius: layout.lastInGroup ? big : small,
                                          topTrailingRadius: layout.firstInGroup || msg.replyTo != nil ? big : small)
        }
        return UnevenRoundedRectangle(topLeadingRadius: layout.firstInGroup || msg.replyTo != nil ? big : small,
                                      bottomLeadingRadius: layout.lastInGroup ? big : small,
                                      bottomTrailingRadius: big, topTrailingRadius: big)
    }

    private var textBubble: some View {
        Text(linkified(msg.body))
            .font(.system(size: 14.5 * textScale))
            .italic(msg.kind == "emote")
            .foregroundStyle(msg.fromMe ? theme.outgoingText : theme.incomingTextColor)
            .tint(msg.fromMe ? theme.outgoingText : theme.accent)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background {
                if msg.fromMe {
                    ViewportGradient(colors: theme.colors, shape: bubbleShape)
                } else if let inc = theme.incoming, inc.count > 1 {
                    ViewportGradient(colors: inc, shape: bubbleShape)
                } else {
                    bubbleShape.fill(theme.incomingFill(scheme))
                }
            }
            .opacity(msg.status == "sending" ? 0.7 : 1)
    }

    private func linkified(_ text: String) -> AttributedString { Linkifier.attributed(text) }

    private func mediaSize(_ m: MediaInfo, maxW: CGFloat = 300, maxH: CGFloat = 340) -> CGSize {
        let w = CGFloat(m.width ?? 0), h = CGFloat(m.height ?? 0)
        guard w > 0, h > 0 else { return CGSize(width: 240, height: 240) }
        let scale = min(maxW / w, maxH / h, 1)
        return CGSize(width: max(w * scale, 60), height: max(h * scale, 60))
    }

    @ViewBuilder private func mediaView(_ m: MediaInfo) -> some View {
        let url = Engine.shared.mediaURL(m.url)
        switch msg.kind {
        case "sticker":
            RemoteImage(path: m.url, contentMode: .fit, maxPoint: 130).frame(width: 130, height: 130)
        case "image":
            let size = mediaSize(m)
            Group {
                if m.gif == true || m.mime == "image/gif", let url {
                    AnimatedImage(url: url)
                } else {
                    RemoteImage(path: m.url, maxPoint: max(size.width, size.height))
                }
            }
            // shrinks with the chat (e.g. when the info panel opens) instead of overflowing it
            .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
            .frame(maxWidth: size.width)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .onTapGesture { onOpenImage(m.url) }
        case "video":
            let size = mediaSize(m)
            if let url {
                Group {
                    if m.gif == true { LoopingVideo(url: url) } else { VideoPlayerView(url: url) }
                }
                .aspectRatio(size.width / max(size.height, 1), contentMode: .fit)
                .frame(maxWidth: size.width)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
        case "audio":
            if let url { VoiceMessageView(url: url, durationMs: m.durationMs, fromMe: msg.fromMe, background: incomingColor, theme: theme) }
        default:
            FileBubble(media: m, fromMe: msg.fromMe, background: incomingColor, theme: theme)
        }
    }

    private var locationView: some View {
        Button {
            if let loc = msg.location, let coords = loc.split(separator: ":").last?.split(separator: ";").first {
                let parts = coords.split(separator: ",")
                if parts.count >= 2, let u = URL(string: "https://maps.apple.com/?ll=\(parts[0]),\(parts[1])") {
                    NSWorkspace.shared.open(u)
                }
            }
        } label: {
            Label("Lokalizacja – otwórz w Mapach", systemImage: "mappin.and.ellipse")
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(bubbleShape.fill(incomingColor))
        }
        .buttonStyle(.plain)
    }

    private static func sameSite(_ text: String, _ host: String, _ url: String) -> Bool {
        func bare(_ s: String) -> String {
            var t = s.lowercased()
            for p in ["https://", "http://", "www."] where t.hasPrefix(p) { t.removeFirst(p.count) }
            while t.hasSuffix("/") { t.removeLast() }
            return t
        }
        let d = bare(text)
        return d == bare(host) || d == bare(url)
    }

    private func linkCard(_ link: LinkPreview) -> some View {
        Button {
            if let u = URL(string: link.url) { NSWorkspace.shared.open(u) }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let img = link.image, !img.isEmpty {
                    RemoteImage(path: img, maxPoint: 400).frame(maxWidth: .infinity).frame(height: 140).clipped()
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let t = link.title, !t.isEmpty { Text(t).font(.callout.bold()).lineLimit(2) }
                    let host = URL(string: link.url)?.host ?? link.url
                    // some sites give just their address as the description; it would show twice
                    if let d = link.description?.trimmingCharacters(in: .whitespaces), !d.isEmpty, !Self.sameSite(d, host, link.url) {
                        Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(host).font(.caption2).foregroundStyle(.secondary)
                }
                .padding(10)
            }
            .frame(maxWidth: 280, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(incomingColor))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    // MARK: reply quote

    /// Like the Messenger phone app: "↩ Ala odpowiedział(a) Ci" and the quoted message in a muted bubble
    /// that tucks under the top of the reply.
    private func replyQuote(_ r: ReplyPreview) -> some View {
        // tucked a full corner radius under the reply, with a square corner on the aligned side, so
        // the quote fills the space beside the reply's rounded top corner
        let tuck: CGFloat = 18
        let shape = UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: msg.fromMe ? 18 : 0,
                                           bottomTrailingRadius: msg.fromMe ? 0 : 18, topTrailingRadius: 18,
                                           style: .continuous)
        return VStack(alignment: side, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .font(.system(size: 10 * textScale))
                    .foregroundStyle(theme.quoteText(scheme))
                Text(replyLabel(r))
                    .font(.system(size: 12 * textScale))
                    .foregroundStyle(metaColor)
            }
            .padding(.horizontal, 6)
            Button { onJump(r.eventId) } label: {
                MaxWidth(max: 420) {
                    Text(loc(r.preview))
                        .font(.system(size: 14.5 * textScale))
                        .lineLimit(3)
                        .foregroundStyle(theme.quoteText(scheme))
                        .italic(r.deleted)
                        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4 + tuck)
                        .background(shape.fill(theme.quoteFill(scheme)))
                }
            }
            .buttonStyle(.plain)
            .help("Pokaż oryginalną wiadomość")
        }
        .padding(.top, 4)
        // the reply bubble below overlaps the quote's bottom
        .padding(.bottom, -tuck)
    }

    private func replyLabel(_ r: ReplyPreview) -> String {
        let me = msg.fromMe
        if me && r.fromMe { return String(localized: "Odpowiedziałeś sobie") }
        if me { return String(localized: "Odpowiedziałeś: \(r.senderName)") }
        if r.fromMe { return String(localized: "\(firstName) odpowiedział(a) Ci") }
        return String(localized: "\(firstName) odpowiedział(a): \(r.senderName)")
    }

    @ViewBuilder private var reactionsBadge: some View {
        if let reactions = msg.reactions, !reactions.isEmpty {
            HStack(spacing: 1) {
                ForEach(reactions.prefix(3), id: \.key) { r in Text(r.key).font(.system(size: 12)) }
                let total = reactions.reduce(0) { $0 + $1.count }
                if total > 1 { Text("\(total)").font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 2) }
            }
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Capsule().fill(theme.reactionPill ?? (scheme == .dark ? Color(white: 0.17) : .white)).shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5))
            .offset(x: msg.fromMe ? -4 : 4, y: 15)
            .help(reactions.map { "\($0.key) \($0.senders.joined(separator: ", "))" }.joined(separator: "\n"))
            .onTapGesture {
                if let mine = reactions.first(where: \.mine) { conv.react(msg, mine.key) }
            }
        }
    }

    // MARK: actions

    private var actions: some View {
        let visible = (hovering || showPicker) && !msg.deleted
        return HStack(spacing: 2) {
            Button { showPicker.toggle() } label: { ActionCircle { FilledSmiley().frame(width: 15, height: 15) } }
                .help("Reaguj")
                .floatingPanel(isPresented: $showPicker) {
                    EmojiPickerView(mode: .reaction, current: msg.reactions?.first(where: \.mine)?.key, floating: true) { key in
                        showPicker = false
                        conv.react(msg, key)
                    }
                }
            Button { conv.editing = nil; conv.replyTo = msg } label: { actionIcon("arrowshape.turn.up.left.fill") }
                .help("Odpowiedz")
            // a Menu is an AppKit pop-up button that SwiftUI re-syncs on every layout pass (costly with one
            // per row, e.g. while the sidebar animates), so only the hovered row gets the real thing
            if visible {
                // the menu's label is drawn by AppKit, which keeps only an image, so the circle goes around it
                ActionCircle {
                    Menu { menuItems } label: { Image(nsImage: ActionDots.image) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .help("Więcej")
            } else {
                ActionCircle { Image(nsImage: ActionDots.image) }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.bottom, hasReactions ? 16 : 0)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }

    private func actionIcon(_ name: String) -> some View {
        ActionCircle { Image(systemName: name).font(.system(size: 13, weight: .medium)) }
    }

    @ViewBuilder private var menuItems: some View {
        if !msg.deleted {
            Menu("Reaguj") {
                ForEach(Prefs.split(UserDefaults.standard.string(forKey: PrefKey.quickReactions) ?? ""), id: \.self) { k in
                    Button(k) { conv.react(msg, k) }
                }
            }
            Button("Odpowiedz") { conv.editing = nil; conv.replyTo = msg }
            if msg.status != "sending" && msg.status != "failed" && msg.kind != "location" {
                Button("Przekaż…") { conv.app.forwarding = msg }
            }
            if !msg.body.isEmpty {
                Button("Kopiuj") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(msg.body, forType: .string)
                }
            }
            if let m = msg.media, let url = Engine.shared.mediaURL(m.url), msg.kind == "image" || msg.kind == "sticker" {
                Button("Kopiuj obraz") { Task { await ImageClipboard.copy(url) } }
            }
            if let m = msg.media, let url = Engine.shared.mediaURL(m.url) {
                Button("Zapisz plik…") { saveMedia(url, name: m.name ?? "plik") }
            }
            if msg.fromMe && msg.kind == "text" {
                Button("Edytuj") { conv.startEditing(msg) }
            }
            if msg.fromMe || conv.settings?.canDeleteForMe == true { Divider() }
            if msg.fromMe {
                Button("Cofnij wysłanie (usuń u wszystkich)", role: .destructive) { conv.delete(msg) }
            }
            if conv.settings?.canDeleteForMe == true && msg.status != "sending" && msg.status != "failed" {
                Button("Usuń u siebie", role: .destructive) { conv.deleteForMe(msg) }
            }
        }
    }

    // MARK: footer

    @ViewBuilder private var footer: some View {
        let edited = msg.edited && !msg.deleted
        let failed = msg.status == "failed"
        if edited || failed || layout.showStatus || !layout.readers.isEmpty {
            HStack(spacing: 4) {
                if msg.fromMe { Spacer() }
                if edited { Text("Edytowano").font(.caption2).foregroundStyle(metaColor) }
                if failed {
                    Label(msg.error.map { "Nie wysłano: \(loc($0))" } ?? "Nie wysłano", systemImage: "exclamationmark.circle.fill")
                        .font(.caption2).foregroundStyle(.red).lineLimit(1)
                } else if layout.showStatus && layout.readers.isEmpty {
                    Text(msg.status == "sending" ? "Wysyłanie…" : "Wysłano").font(.caption2).foregroundStyle(metaColor)
                }
                // read receipts always sit at the right edge, like in Messenger, whoever sent the message
                if !msg.fromMe { Spacer() }
                ForEach(layout.readers.prefix(5), id: \.userId) { r in
                    Avatar(path: r.avatar, name: r.name, size: 14).help("Wyświetlone przez: \(r.name)")
                }
            }
            .padding(.leading, msg.fromMe ? 0 : 48)
            .padding(.trailing, MessageRow.trailingLane)
            .padding(.top, 1)
        }
    }

    private func saveMedia(_ url: URL, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.begin { resp in
            guard resp == .OK, let dest = panel.url else { return }
            Task {
                if let (data, _) = try? await URLSession.shared.data(from: url) {
                    try? data.write(to: dest)
                }
            }
        }
    }
}

struct AnimatedImage: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.animates = true
        v.imageScaling = .scaleProportionallyUpOrDown
        v.canDrawSubviewsIntoLayer = true
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        Task { @MainActor in v.image = await ImageCache.shared.load(url) }
        return v
    }
    func updateNSView(_ nsView: NSImageView, context: Context) {}
}

struct VoiceMessageView: View {
    let url: URL
    let durationMs: Int?
    let fromMe: Bool
    let background: Color
    let theme: ChatTheme
    private var playback: AudioPlayback { AudioPlayback.shared }

    var body: some View {
        let playing = playback.playingURL == url
        HStack(spacing: 10) {
            Button { playback.toggle(url) } label: {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 26))
            }
            .buttonStyle(.plain)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill((fromMe ? theme.outgoingText : Color.secondary).opacity(0.35))
                    Capsule().fill(fromMe ? theme.outgoingText : theme.accent)
                        .frame(width: geo.size.width * (playing ? playback.progress : 0))
                }
            }
            .frame(width: 140, height: 4)
            Text(durationText).font(.caption.monospacedDigit())
        }
        .foregroundStyle(fromMe ? theme.outgoingText : theme.incomingTextColor)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background {
            if fromMe { ViewportGradient(colors: theme.colors, shape: Capsule()) } else { Capsule().fill(background) }
        }
    }

    private var durationText: String {
        guard let ms = durationMs, ms > 0 else { return "" }
        let s = ms / 1000
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct FileBubble: View {
    let media: MediaInfo
    let fromMe: Bool
    let background: Color
    let theme: ChatTheme

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "doc.fill").font(.system(size: 22))
                VStack(alignment: .leading, spacing: 1) {
                    Text(media.name ?? String(localized: "Plik")).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    if let size = media.size, size > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).font(.caption)
                            .opacity(0.8)
                    }
                }
            }
            .foregroundStyle(fromMe ? theme.outgoingText : theme.incomingTextColor)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background {
                if fromMe { ViewportGradient(colors: theme.colors, shape: RoundedRectangle(cornerRadius: 18)) } else { RoundedRectangle(cornerRadius: 18).fill(background) }
            }
        }
        .buttonStyle(.plain)
    }

    private func open() {
        guard let url = Engine.shared.mediaURL(media.url) else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let name = media.name ?? "plik"
            var dest = downloads.appendingPathComponent(name)
            var n = 1
            while FileManager.default.fileExists(atPath: dest.path) {
                let base = name as NSString
                dest = downloads.appendingPathComponent("\(base.deletingPathExtension) (\(n)).\(base.pathExtension)")
                n += 1
            }
            try? data.write(to: dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        }
    }
}

/// Bubble fill whose gradient spans the visible chat area instead of each bubble, so like in Messenger
/// one colour sweep sits behind all messages and bubbles change colour as they scroll through it.
struct ViewportGradient<S: Shape>: View {
    let colors: [Color]
    let shape: S

    var body: some View {
        if colors.count < 2 {
            shape.fill(colors.first ?? .mxBlue)
        } else {
            GeometryReader { geo in
                let viewport = geo.bounds(of: .scrollView) ?? CGRect(origin: .zero, size: geo.size)
                LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
                    .frame(width: geo.size.width, height: max(viewport.height, geo.size.height))
                    .offset(y: viewport.minY)
            }
            .clipShape(shape)
        }
    }
}

/// Stand-in for an attachment the engine couldn't download; lets the user fetch it again from Messenger.
struct FailedMediaView: View {
    let msg: Message
    let conv: ConversationModel
    let shape: UnevenRoundedRectangle
    let textScale: Double
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Nie udało się pobrać załącznika", systemImage: "paperclip")
                .font(.system(size: 14 * textScale))
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await retry() }
            } label: {
                HStack(spacing: 5) {
                    if loading { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise") }
                    Text(loading ? "Pobieranie…" : "Pobierz ponownie")
                }
                .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .disabled(loading)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(shape.stroke(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    private func retry() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            // on success the engine replaces the message and the timeline reloads it
            _ = try await Engine.shared.post(conv.path + "/refetch", ["event_id": msg.eventId], timeout: 90)
        } catch {
            self.error = String(localized: "Messenger nie oddał tego załącznika (\(error.localizedDescription)). Na telefonie powinien być widoczny.")
        }
    }
}

/// A hover action's round button: the circle is always there and lights up under the pointer.
private struct ActionCircle<Label: View>: View {
    @ViewBuilder var label: Label
    @State private var hovered = false

    var body: some View {
        label
            .frame(width: 26, height: 26)
            .background(Circle().fill(Color.secondary.opacity(hovered ? 0.28 : 0.12)))
            .contentShape(Circle())
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

/// Three dots in a row, like Messenger's "more" button: an image, since a menu's label can't draw shapes.
private enum ActionDots {
    static let image: NSImage = {
        let d: CGFloat = 3.4, gap: CGFloat = 2.6
        let img = NSImage(size: NSSize(width: d * 3 + gap * 2, height: d), flipped: false) { _ in
            // the menu would tint a template image in the label colour; this matches the other icons' .secondary
            NSColor.secondaryLabelColor.setFill()
            for i in 0..<3 { NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * (d + gap), y: 0, width: d, height: d)).fill() }
            return true
        }
        return img
    }()
}
