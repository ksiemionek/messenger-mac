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

/// Stacks a message's parts (media, text, link preview) like a VStack, but widens the parts marked
/// `stretchInBubble()` to the widest other part, so a link preview lines up with the text above it
/// and the reaction pill sits on its corner.
struct BubbleStack: Layout {
    let trailing: Bool
    var spacing: CGFloat = 2

    private func widths(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (CGFloat, [CGFloat]) {
        let each = subviews.map { sub -> CGFloat in
            if sub[StretchInBubble.self] {
                let natural = sub.sizeThatFits(.unspecified).width
                return min(natural, proposal.width ?? natural)
            }
            return sub.sizeThatFits(proposal).width
        }
        return (each.max() ?? 0, each)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (w, _) = widths(proposal, subviews)
        var h: CGFloat = 0
        for (i, sub) in subviews.enumerated() {
            let p = sub[StretchInBubble.self] ? ProposedViewSize(width: w, height: nil) : ProposedViewSize(width: proposal.width, height: nil)
            h += sub.sizeThatFits(p).height + (i > 0 ? spacing : 0)
        }
        return CGSize(width: w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (w, _) = widths(proposal, subviews)
        var y = bounds.minY
        for sub in subviews {
            let p = sub[StretchInBubble.self] ? ProposedViewSize(width: w, height: nil) : ProposedViewSize(width: proposal.width, height: nil)
            let size = sub.sizeThatFits(p)
            let x = trailing ? bounds.maxX - size.width : bounds.minX
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
            y += size.height + spacing
        }
    }
}

private struct StretchInBubble: LayoutValueKey { static let defaultValue = false }

extension View {
    func stretchInBubble() -> some View { layoutValue(key: StretchInBubble.self, value: true) }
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

/// The links in a text. NSDataDetector is costly to create and run, so it is shared and its results cached.
enum Linkifier {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// the first web address in `text`
    static func firstURL(_ text: String) -> URL? {
        detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
    }
    private final class Box { let value: [(NSRange, URL)]; init(_ v: [(NSRange, URL)]) { value = v } }
    private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 2000; return c }()

    static func links(_ text: String) -> [(NSRange, URL)] {
        // links need a dot or a scheme; skip the detector for plain chat lines
        guard text.contains(".") || text.contains(":") else { return [] }
        if let hit = cache.object(forKey: text as NSString) { return hit.value }
        let found = (detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).compactMap { m in m.url.map { (m.range, $0) } }
        cache.setObject(Box(found), forKey: text as NSString)
        return found
    }
}

struct MessageRow: View, Equatable {
    /// space between the window's right edge and my bubbles
    static let sideMargin: CGFloat = 8
    /// the sender's avatar beside their messages: about three quarters of a one-line bubble's height, like
    /// the phone app, and centred over the composer's plus (24.5 pt in) as it is there
    static let avatarSize: CGFloat = 24
    static let avatarLeading: CGFloat = 24.5 - avatarSize / 2

    /// Rows only re-render when their own data changes, not whenever the chat view does
    /// (the callbacks are new closures every time, so they're left out of the comparison).
    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.msg == b.msg && a.layout == b.layout && a.isGroupChat == b.isGroupChat
            && a.showTime == b.showTime && a.seenBy == b.seenBy && a.timeAbove == b.timeAbove && a.highlighted == b.highlighted && a.conv === b.conv && a.theme == b.theme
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
    /// who has seen this message of mine, shown under it while it's clicked (nil: not shown)
    var seenBy: [ReadReceipt]? = nil
    /// how many people besides me are in the chat, to say "everyone"
    var seenTotal = 1
    /// a time separator already sits right above it, so clicking doesn't add a second one
    var timeAbove = false

    @Environment(\.colorScheme) private var scheme
    @AppStorage(PrefKey.textScale) private var textScale = 1.0
    @State private var hovering = false
    @State private var showPicker = false
    @State private var showReactors = false
    /// the reaction pill's width, for the gap cut around it out of the bubble
    @State private var pillWidth: CGFloat = 0
    /// how far the clicked-message extras (time, "seen by") are unfolded, 0...1; stepped every frame
    /// rather than animated, so each step is a real size change the list keeps its bottom through
    @State private var reveal: CGFloat = 0
    /// how joined this bubble is to the one above / below (1 joined, 0 apart), stepped frame by frame when
    /// a click splits a run or puts it back, so corners round off and gaps open smoothly; nil until changed
    @State private var joinTop: CGFloat?
    @State private var joinBottom: CGFloat?
    @State private var topTask: Task<Void, Never>?
    @State private var bottomTask: Task<Void, Never>?
    @State private var revealTask: Task<Void, Never>?
    /// "seen by" as last shown, kept while it folds away
    @State private var shownSeen: [ReadReceipt]?
    /// a single click waiting to see whether a second one makes it a double click
    @State private var pendingClick: Task<Void, Never>?
    /// when a link in this message was last opened: that click isn't also a click on the message
    @State private var linkOpenedAt = Date.distantPast
    @State private var lastClickAt: TimeInterval = 0
    /// room under a bubble for its reaction pill, which overlaps the bubble's bottom edge by 5 pt
    static let reactionRoom: CGFloat = 15
    /// the reaction pill's height
    static let pillHeight: CGFloat = 20
    /// space between a reaction pill and the bubble it sits on
    static let reactionGap: CGFloat = 2.5
    /// How a click unfolds, measured off the phone app: about 0.3 s, quick at first and settling gently.
    static let clickDuration: Double = 0.3
    static func clickEase(_ t: Double) -> Double { 1 - pow(1 - t, 3) }
    /// most pictures in a row of readers before the rest becomes "+N"
    static let maxSeenAvatars = 8

    private var incomingColor: Color { theme.incomingSolid(scheme) }
    private var metaColor: Color { theme.metaText(scheme) }
    private var side: HorizontalAlignment { msg.fromMe ? .trailing : .leading }
    private var hasReactions: Bool { msg.reactions?.isEmpty == false }
    /// Reactions sit on a bubble's right-hand corner, just inside its edge, on everyone's messages alike.
    private var reactionX: CGFloat { -2 }

    @ViewBuilder var body: some View {
        if msg.isSystem { systemLine } else { bubbleBody }
    }

    /// A note from Messenger itself, centred and grey, like on the phone.
    private var systemLine: some View {
        VStack(spacing: 2) {
            if showTime && !timeAbove {
                Text(TimeFormat.separator(msg.date))
                    .font(.caption).foregroundStyle(metaColor)
                    .padding(.top, 6)
            }
            if msg.kind == "pin" {
                // like the phone: "Przypięto wiadomość. Zobacz wszystkie", the link opening the pinned list
                Button { conv.pinsRequest += 1 } label: {
                    (Text(LocalizedStringKey(msg.body)) + Text(" ") + Text("Zobacz wszystkie").fontWeight(.semibold).foregroundColor(theme.accent))
                        .font(.system(size: 12 * textScale))
                        .foregroundStyle(metaColor)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .buttonStyle(.plain)
            } else {
                Text(msg.body)
                    .font(.system(size: 12 * textScale))
                    .foregroundStyle(metaColor)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                    .simultaneousGesture(TapGesture().onEnded { onToggleTime() })
            }
            footer
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private var bubbleBody: some View {
        VStack(alignment: side, spacing: 2) {
            if reveal > 0 && !timeAbove {
                Text(msg.edited ? String(localized: "Wiadomość edytowana · \(TimeFormat.separator(msg.date))") : TimeFormat.separator(msg.date))
                    .font(.caption)
                    .foregroundStyle(metaColor)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10).padding(.bottom, 4)
                    .unfolded(reveal)
            }
            if layout.showName && !msg.fromMe {
                Text(conv.displayName(msg.sender, fallback: msg.senderName))
                    .font(.caption).foregroundStyle(metaColor)
                    .padding(.leading, Self.avatarLeading + Self.avatarSize + 8 + 4)
                    .padding(.top, 6)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if msg.fromMe { Spacer(minLength: 80) }
                if !msg.fromMe { avatarSlot.padding(.leading, Self.avatarLeading).padding(.bottom, hasReactions ? Self.reactionRoom : 0) }
                VStack(alignment: side, spacing: 3) {
                    if let reply = msg.replyTo { replyQuote(reply) }
                    HStack(alignment: .center, spacing: 6) {
                        if msg.fromMe { actions }
                        MaxWidth(max: 440) { content }
                            // a thin gap of the chat's own background around the reaction pill, as on the phone:
                            // the pill's outline, a little larger, cut out of the bubble under it
                            .mask {
                                Rectangle().overlay(alignment: .bottomTrailing) {
                                    if hasReactions && pillWidth > 0 {
                                        let g = Self.reactionGap
                                        Capsule()
                                            .frame(width: pillWidth + 2 * g, height: Self.pillHeight + 2 * g)
                                            .offset(x: reactionX + g, y: Self.reactionRoom + g)
                                            .blendMode(.destinationOut)
                                    }
                                }
                                .compositingGroup()
                            }
                            .scaleEffect(highlighted ? 1.08 : 1, anchor: msg.fromMe ? .trailing : .leading)
                            // a clicked message of mine dims a little while its time and "seen by" show; someone else's
                            // stays as it is, like on the phone
                            .brightness(highlighted ? 0.16 : (msg.fromMe ? -0.08 * reveal : 0))
                            .animation(.spring(response: 0.32, dampingFraction: 0.55), value: highlighted)
                            .simultaneousGesture(TapGesture().onEnded { bubbleClicked(NSApp.currentEvent?.clickCount ?? 1) })
                            .overlay(alignment: .bottomTrailing) { reactionsBadge }
                            .contextMenu { menuItems }
                            .padding(.bottom, hasReactions ? Self.reactionRoom : 0)
                        if !msg.fromMe { actions }
                    }
                }
                if !msg.fromMe { Spacer(minLength: 80) }
            }
            .padding(.trailing, msg.fromMe ? Self.sideMargin : 0)
            // like the phone app: the words go between the bubble and its receipts
            // nothing to add when nobody else has seen it (the last one of mine already says "Sent"); an empty
            // line would only push that word away
            if reveal > 0, let seen = seenBy ?? shownSeen, !seen.isEmpty || (msg.fromMe && !layout.showStatus) {
                seenLine(seen).unfolded(reveal)
            }
            footer
        }
        .onChange(of: showTime, initial: true) { _, shown in unfold(shown) }
        // remember where each starts, so the first change after the row appears eases from there too
        .onChange(of: layout.firstInGroup, initial: true) { _, first in
            guard let from = joinTop else { joinTop = first ? 0 : 1; return }
            topTask?.cancel()
            topTask = ease(from: from, to: first ? 0 : 1) { joinTop = $0 }
        }
        .onChange(of: layout.lastInGroup, initial: true) { _, last in
            guard let from = joinBottom else { joinBottom = last ? 0 : 1; return }
            bottomTask?.cancel()
            bottomTask = ease(from: from, to: last ? 0 : 1) { joinBottom = $0 }
        }
        .onChange(of: seenBy) { _, s in if let s { shownSeen = s } }
        // like the phone app: about 10 pt between people, 2 pt between one person's bubbles
        .padding(.top, 2 + 8 * (1 - topJoin))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var avatarSlot: some View {
        if layout.showAvatar {
            Avatar(path: msg.senderAvatar, name: msg.senderName, size: Self.avatarSize)
        } else {
            Color.clear.frame(width: Self.avatarSize, height: Self.avatarSize)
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
        } else if msg.kind == "view_once", let once = msg.viewOnce {
            ViewOnceTile(msg: msg, info: once, shape: bubbleShape, textScale: textScale,
                         fill: theme.incomingFill(scheme), text: theme.incomingTextColor)
        } else if msg.isOnlyEmoji {
            // smaller the more there are, like the phone
            let n = msg.body.filter { !$0.isWhitespace }.count
            Text(msg.body).font(.system(size: (n <= 3 ? 40 : n <= 6 ? 32 : 26) * textScale))
        } else {
            BubbleStack(trailing: msg.fromMe) {
                if let media = msg.media { mediaView(media) }
                if msg.viewOnce != nil {
                    Label("Jednorazowe", systemImage: "1.circle").font(.caption2).foregroundStyle(.secondary)
                }
                if msg.kind == "location" { locationView }
                if !msg.body.isEmpty || msg.kind == "text" { textBubble }
                if let link = msg.links?.first, !link.url.isEmpty { linkCard(link).stretchInBubble() }
            }
        }
    }

    private var firstName: String {
        let n = conv.displayName(msg.sender, fallback: msg.senderName)
        return n.split(separator: " ").first.map(String.init) ?? n
    }

    private var topJoin: CGFloat { joinTop ?? (layout.firstInGroup ? 0 : 1) }
    private var bottomJoin: CGFloat { joinBottom ?? (layout.lastInGroup ? 0 : 1) }

    /// Steps a join value in step with the time unfolding (see `unfold`).
    private func ease(from: CGFloat, to: CGFloat, set: @escaping (CGFloat) -> Void) -> Task<Void, Never>? {
        guard from != to else { set(to); return nil }
        return Task { @MainActor in
            let start = Date(), duration = MessageRow.clickDuration
            while !Task.isCancelled {
                let t = min(Date().timeIntervalSince(start) / duration, 1)
                let eased = MessageRow.clickEase(t)
                set(from + (to - from) * eased)
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private var bubbleShape: UnevenRoundedRectangle {
        let big: CGFloat = 18, small: CGFloat = 5
        let top = msg.replyTo != nil ? big : small + (big - small) * (1 - topJoin)
        let bottom = small + (big - small) * (1 - bottomJoin)
        if msg.fromMe {
            return UnevenRoundedRectangle(topLeadingRadius: big, bottomLeadingRadius: big,
                                          bottomTrailingRadius: bottom, topTrailingRadius: top)
        }
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                      bottomTrailingRadius: big, topTrailingRadius: big)
    }

    private var textBubble: some View {
        SelectableText(text: msg.body, size: 14.5 * textScale, italic: msg.kind == "emote",
                       color: msg.fromMe ? theme.outgoingText : theme.incomingTextColor,
                       linkColor: msg.fromMe ? theme.outgoingText : theme.accent,
                       onClick: { bubbleClicked($0) }, onOpenLink: { linkOpenedAt = Date() })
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

    private func mediaSize(_ m: MediaInfo, maxW: CGFloat = 300, maxH: CGFloat = 340) -> CGSize {
        let w = CGFloat(m.width ?? 0), h = CGFloat(m.height ?? 0)
        guard w > 0, h > 0 else { return CGSize(width: 240, height: 240) }
        // fits within maxW × maxH; a small picture is grown towards 60 pt on its short side, as far as the
        // limits allow, always keeping its shape: a strip of text stays a strip rather than being cropped
        let fit = min(maxW / w, maxH / h, 1)
        let scale = min(max(fit, 60 / min(w, h)), maxW / w, maxH / h)
        return CGSize(width: w * scale, height: h * scale)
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
            // a thin strip gets gentler corners, so its ends aren't rounded away
            .clipShape(RoundedRectangle(cornerRadius: min(16, min(size.width, size.height) / 3)))
            .onTapGesture { onOpenImage(m.url) }
        case "video":
            let size = mediaSize(m)
            if let url {
                Group {
                    if m.gif == true { LoopingVideo(url: url) } else { VideoPlayerView(url: url, durationMs: m.durationMs) }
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
            linkOpenedAt = Date()
            if let u = URL(string: link.url) { NSWorkspace.shared.open(u) }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let img = link.image, !img.isEmpty {
                    Color.clear.aspectRatio(2, contentMode: .fit)
                        .overlay { RemoteImage(path: img, maxPoint: 520) }
                        .clipped()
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
            // as wide as the text above it (at least 280), so the two read as one message
            .frame(minWidth: 220, idealWidth: 280, maxWidth: .infinity, alignment: .leading)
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
                MaxWidth(max: 380) {
                    Text(loc(r.preview))
                        // a size below the messages' 14.5, as on the phone; 9 pt above the text and 6 pt below
                        // it to the reply's edge (the user's pick of the drawn variants)
                        .font(.system(size: 13.5 * textScale))
                        .lineLimit(3)
                        .foregroundStyle(theme.quoteText(scheme))
                        .italic(r.deleted)
                        .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 6 + tuck)
                        .background(shape.fill(theme.quoteFill(scheme)))
                }
            }
            .buttonStyle(.plain)
            .help("Pokaż oryginalną wiadomość")
        }
        .padding(.top, 4)
        // the reply bubble below overlaps the quote's bottom; the extra 3 cancels the stack's spacing
        // between the quote and the reply, so the gap under the quote's text really is the padding above
        .padding(.bottom, -(tuck + 3))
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
            let total = reactions.reduce(0) { $0 + $1.count }
            Button { showReactors.toggle() } label: {
                HStack(spacing: 1) {
                    ForEach(reactions.prefix(3), id: \.key) { r in Text(r.key).font(.system(size: 12)) }
                    if total > 1 {
                        Text("\(total)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(theme.incomingTextColor.opacity(0.9))
                            .padding(.leading, 3)
                    }
                }
                .padding(.horizontal, total > 1 ? 6 : 4).frame(height: Self.pillHeight)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillWidth = $0 }
                .background {
                    // flat, no outline: a shadow reads as a dark ring on themed backgrounds
                    // the other person's bubble colour, on their messages and on mine alike, as on the phone
                    Capsule().fill(incomingColor)
                        .shadow(color: .black.opacity(scheme == .dark || theme.hasBackground ? 0 : 0.15), radius: 1.5, y: 0.5)
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .offset(x: reactionX, y: Self.reactionRoom)
            .help("Kto zareagował")
            .floatingPanel(isPresented: $showReactors) {
                ReactionsListView(reactions: msg.reactions ?? [], me: conv.app.status?.user, onRemove: { key in
                    showReactors = false
                    conv.react(msg, key)
                }, onClose: { showReactors = false })
                .background(PanelBlur(cornerRadius: 18)).padding(1)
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
        .padding(.bottom, hasReactions ? Self.reactionRoom : 0)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }

    /// One click shows the time and "seen by"; a double click only reacts with the first of the quick
    /// reactions, like a double tap on the phone. So a single click waits out the double-click time
    /// before it counts, and a second click in that time cancels it.
    private func bubbleClicked(_ clicks: Int) {
        // over the words both the text and the row's own gesture report the same click
        if let e = NSApp.currentEvent {
            guard e.timestamp != lastClickAt else { return }
            lastClickAt = e.timestamp
        }
        pendingClick?.cancel()
        pendingClick = nil
        if clicks >= 2 {
            guard !msg.deleted,
                  let first = Prefs.split(UserDefaults.standard.string(forKey: PrefKey.quickReactions) ?? "").first
            else { return }
            conv.react(msg, first)
            return
        }
        // a click on a picture or video opens or plays it; it doesn't also bring up the time and "seen by"
        if msg.kind == "image" || msg.kind == "video" || msg.kind == "audio" { return }
        pendingClick = Task { @MainActor in
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
            guard !Task.isCancelled else { return }
            pendingClick = nil
            if Date().timeIntervalSince(linkOpenedAt) < 1 { return }
            onToggleTime()
        }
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
            if msg.status != "sending" && msg.status != "failed" && msg.kind != "location" && msg.viewOnce == nil {
                Button("Przekaż…") { conv.app.forwarding = msg }
            }
            if msg.status != "sending" && msg.status != "failed" && msg.kind != "notice" {
                if conv.isPinned(msg) {
                    Button("Odepnij") { conv.setPinned(msg, false) }
                } else {
                    Button("Przypnij") { conv.setPinned(msg, true) }
                }
            }
            if !msg.body.isEmpty && msg.kind != "view_once" {
                Button("Kopiuj") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MessageTextView.selection(in: msg.body) ?? msg.body, forType: .string)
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

    /// Steps `reveal` towards shown/hidden over a quarter second, easing in and out.
    private func unfold(_ shown: Bool) {
        if shown, let seenBy { shownSeen = seenBy }
        let from = reveal, to: CGFloat = shown ? 1 : 0
        revealTask?.cancel()
        guard from != to else { return }
        revealTask = Task { @MainActor in
            let start = Date(), duration = MessageRow.clickDuration
            while !Task.isCancelled {
                let t = min(Date().timeIntervalSince(start) / duration, 1)
                let eased = MessageRow.clickEase(t)
                reveal = from + (to - from) * eased
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
            if !shown { shownSeen = nil }
        }
    }

    // MARK: footer

    @ViewBuilder private func footerWords(edited: Bool, failed: Bool) -> some View {
        if edited { Text("Edytowano").font(.caption2).foregroundStyle(metaColor) }
        if failed {
            Label(msg.error.map { "Nie wysłano: \(loc($0))" } ?? "Nie wysłano", systemImage: "exclamationmark.circle.fill")
                .font(.caption2).foregroundStyle(.red).lineLimit(1)
        } else if layout.showStatus && layout.readers.isEmpty {
            Text(msg.status == "sending" ? "Wysyłanie…" : "Wysłano").font(.caption2).foregroundStyle(metaColor)
        }
    }

    @ViewBuilder private var footer: some View {
        let edited = msg.edited && !msg.deleted
        let failed = msg.status == "failed"
        let readers = layout.readers
        if msg.fromMe && readers.isEmpty && (edited || failed || layout.showStatus) {
            // nobody's pictures on this row: laid out exactly like the "Seen" line, so "Sent" ends where "Seen" does
            HStack(spacing: 4) { footerWords(edited: edited, failed: failed) }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 80)
                .padding(.trailing, MessageRow.sideMargin + 12)
                .padding(.top, 1)
        } else if edited || failed || layout.showStatus || !readers.isEmpty {
            HStack(spacing: 4) {
                if msg.fromMe { Spacer() }
                // like the phone app: the words line up with the bubble's text, not its rounded edge
                HStack(spacing: 4) { footerWords(edited: edited, failed: failed) }
                .padding(msg.fromMe ? .trailing : .leading, msg.fromMe && !readers.isEmpty ? 0 : 12)
                // read receipts always sit at the right edge, like in Messenger, whoever sent the message
                if !msg.fromMe { Spacer() }
                // no empty slot when nobody has seen it, so "Sent" lines up with "Seen" under other messages
                if !readers.isEmpty { HStack(spacing: 4) {
                    // the same pictures, order and limit as the "seen by" row, so clicking only adds the words
                    ForEach(readers.prefix(Self.maxSeenAvatars), id: \.userId) { r in
                        Avatar(path: r.avatar, name: r.name, size: 14).help("Wyświetlone przez: \(r.name)")
                    }
                    if readers.count > Self.maxSeenAvatars {
                        Text("+\(readers.count - Self.maxSeenAvatars)").font(.caption2.weight(.semibold)).foregroundStyle(metaColor)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { onToggleTime() } }
            }
            .padding(.leading, msg.fromMe ? 0 : MessageRow.avatarLeading + MessageRow.avatarSize + 8)
            .padding(.trailing, MessageRow.sideMargin)
            .padding(.top, 1)
        }
    }

    /// Under a clicked message (anyone's, always at the right edge by the receipts), like the phone app: "Seen" in a chat with one person;
    /// in a group "Seen by everyone" or the first few names. Just the words: pictures sit only under the
    /// message where each person stopped reading, as the receipts.
    @ViewBuilder private func seenLine(_ readers: [ReadReceipt]) -> some View {
        let maxNames = 3
        VStack(alignment: .trailing, spacing: 4) {
            if readers.isEmpty {
                // the last one already says so under itself; swapping that line for this one made the row
                // shrink for a moment before growing, which jolted the list
                if msg.fromMe && !layout.showStatus { Text(msg.status == "sending" ? "Wysyłanie…" : "Wysłano").foregroundStyle(metaColor) }
            } else if !isGroupChat {
                Text("Wyświetlono").foregroundStyle(metaColor)
            } else {
                Group {
                    if readers.count >= seenTotal {
                        Text("Wyświetlona przez: wszyscy")
                    } else {
                        Text("Wyświetlona przez: \(Self.nameList(readers.map { conv.displayName($0.userId, fallback: $0.name) }, max: maxNames))")
                    }
                }
                .foregroundStyle(metaColor)
                .lineLimit(1)
            }
        }
        .font(.caption2)
        .multilineTextAlignment(.trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 80)
        .padding(.trailing, MessageRow.sideMargin + 12)
        // close under the bubble, like the phone app; under a reaction the pill already hangs into that
        // room, so the words go right under it
        .padding(.top, hasReactions ? -4 : 0)
    }

    /// "A, B i C"; past `max` names the rest becomes a count: "A, B, C +12".
    static func nameList(_ names: [String], max: Int) -> String {
        let first = names.map { $0.split(separator: " ").first.map(String.init) ?? $0 }
        if first.count > max {
            return first.prefix(max).joined(separator: ", ") + " +\(first.count - max)"
        }
        guard first.count > 1 else { return first.first ?? "" }
        return String(localized: "\(first.dropLast().joined(separator: ", ")) i \(first.last!)")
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
    @State private var bars: [Float] = []
    /// where the knob is while it is being dragged
    @State private var scrub: Double?
    private static let barCount = 26
    private static let barStep: CGFloat = 5.5
    private static let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    /// like the phone: a see-through play circle, tall bars with a knob on them, the time above the speed
    var body: some View {
        let active = playback.playingURL == url
        let playing = active && playback.isPlaying
        let failed = playback.failedURL == url
        let fg = fromMe ? theme.outgoingText : theme.incomingTextColor
        HStack(spacing: 11) {
            Button { playback.toggle(url) } label: {
                Image(systemName: failed ? "exclamationmark" : playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(fg.opacity(0.9))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(fg.opacity(0.2)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(failed ? "Nie udało się odtworzyć" : playing ? "Wstrzymaj" : "Odtwórz")

            waveform(progress: scrub ?? (active ? playback.progress : nil), color: fg)
                .frame(width: CGFloat(Self.barCount) * Self.barStep, height: 42)

            VStack(spacing: 5) {
                // while playing, the time left
                Text(timeText(active ? max(length - (scrub.map { $0 * length } ?? playback.elapsed), 0) : length))
                    .font(.system(size: 13).monospacedDigit()).foregroundStyle(fg)
                if active {
                    // 1× → 1.5× → 2× → 1×, like the phone
                    Button { playback.cycleRate() } label: {
                        Text(rateText)
                            .font(.system(size: 12, weight: .medium)).monospacedDigit()
                            .foregroundStyle(fg)
                            .frame(width: 36, height: 18)
                            .background(Capsule().fill(fg.opacity(0.2)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Prędkość odtwarzania")
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .frame(width: 38)
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: active)
        }
        .padding(.leading, 11).padding(.trailing, 11)
        .frame(height: 60)
        .background {
            if fromMe { ViewportGradient(colors: theme.colors, shape: Self.shape) } else { Self.shape.fill(background) }
        }
        .task(id: url) {
            if let c = Waveforms.shared.cached(url) { bars = c; return }
            let v = await Waveforms.shared.bars(url, count: Self.barCount)
            withAnimation(.easeOut(duration: 0.25)) { bars = v }
        }
    }

    /// `progress` is nil when the message isn't playing: every bar is lit and there is no knob
    private func waveform(progress: Double?, color: Color) -> some View {
        GeometryReader { geo in
            let shown = bars.isEmpty ? Array(repeating: Float(0.2), count: Self.barCount) : bars
            let step = geo.size.width / CGFloat(shown.count)
            HStack(alignment: .center, spacing: 0) {
                ForEach(shown.indices, id: \.self) { i in
                    let lit = progress.map { (Double(i) + 0.5) / Double(shown.count) <= $0 } ?? true
                    Capsule()
                        .fill(color.opacity(lit ? 1 : 0.45))
                        .frame(width: 3, height: max(7, geo.size.height * CGFloat(shown[i])))
                        .frame(width: step)
                }
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) {
                if let progress {
                    Circle().fill(color)
                        .frame(width: 12, height: 12)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .offset(x: geo.size.width * progress - 6)
                }
            }
            .contentShape(Rectangle())
            // a click on the wave jumps there; dragging moves the knob
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in scrub = min(max(g.location.x / max(geo.size.width, 1), 0), 1) }
                .onEnded { g in
                    playback.seek(url, to: g.location.x / max(geo.size.width, 1))
                    scrub = nil
                })
        }
    }

    /// seconds: from the file once it is loaded, as some messages come without a length
    private var length: Double {
        if playback.playingURL == url, playback.duration > 0 { return playback.duration }
        return Double(durationMs ?? 0) / 1000
    }

    private var rateText: String {
        switch playback.rate {
        case 1.5: return String(localized: "1,5x")
        case 2: return "2x"
        default: return "1x"
        }
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        let s = Int(seconds.rounded())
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
        // Attachments mostly fail while catching up after sleep, before the encrypted connection is back;
        // by the time one is on screen it can usually be fetched, so try once on our own rather than leave
        // it to the button. Once per message per launch, so a lasting failure doesn't loop.
        .task {
            guard Self.autoTried.insert(msg.eventId).inserted else { return }
            await retry(quietly: true)
        }
    }

    @MainActor private static var autoTried: Set<String> = []

    private func retry(quietly: Bool = false) async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            // on success the engine replaces the message and the timeline reloads it
            _ = try await Engine.shared.post(conv.path + "/refetch", ["event_id": msg.eventId], timeout: 90)
        } catch {
            // a failed try of our own leaves just the button
            if quietly { return }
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

/// Fades its content in when it appears, without animating anything around it.
extension View {
    /// Shows `progress` (0...1) of the view's natural height from the top, fading with it.
    func unfolded(_ progress: CGFloat) -> some View { modifier(Unfold(progress: progress)) }
}

private struct Unfold: ViewModifier {
    var progress: CGFloat
    @State private var height: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .frame(height: height * progress, alignment: .top)
            .clipped()
            .opacity(Double(progress))
    }
}

struct FadeIn<Content: View>: View {
    /// how far it moves down into place while fading in
    var slide: CGFloat = 0
    @ViewBuilder var content: Content
    @State private var shown = false
    var body: some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : slide)
            .onAppear { withAnimation(.easeOut(duration: 0.16)) { shown = true } }
    }
}
