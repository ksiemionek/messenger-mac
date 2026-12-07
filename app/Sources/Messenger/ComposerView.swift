import SwiftUI
import AppKit
import PhotosUI

struct ComposerView: View {
    @Bindable var conv: ConversationModel
    let theme: ChatTheme
    let quickEmoji: String
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    /// The composer's icons take one solid colour: the theme's own composer colour, or the bottom of its
    /// gradient (where the newest bubbles are).
    private var tint: AnyShapeStyle { AnyShapeStyle(theme.iconTint) }
    @State private var showEmoji = false
    @State private var focusBox = FocusBox()
    @State private var pasteMonitor: Any?
    @State private var recorder = VoiceRecorder()
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var loadingPhotos = false
    @State private var showCamera = false
    @State private var showGifs = false
    /// the arrow was clicked to bring the icons back while typing
    @State private var showTools = false
    /// the icons are folded behind the arrow (see `folding`)
    @State private var folded = false

    /// Gets the height of the attachments, reply banner and the like, which float as glass over the
    /// bottom of the message list, so the list can leave room for them.
    var onAccessoryHeight: (CGFloat) -> Void = { _ in }

    private var hasAccessory: Bool {
        !conv.pending.isEmpty || conv.replyTo != nil || conv.editing != nil
            || recorder.error != nil || conv.sendError != nil || !conv.mentionSuggestions.isEmpty
    }

    var body: some View {
        inputArea
        // over a wallpaper the bar stays transparent, like in Messenger
        .background(theme.hasBackground ? .clear : (theme.composer ?? .clear))
        // Attachments, the reply banner and the like sit on see-through glass above the bar, so the
        // messages scroll on under them, blurred, rather than ending at a hard edge. Hung from the
        // bar's top edge, over the list.
        .overlay(alignment: .top) {
            // a line along the bar's top edge, with the glass standing on it
            Color.clear.frame(height: 0).overlay(alignment: .bottom) {
                if hasAccessory {
                    accessories
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                        // one solid colour, the bar's own: the theme's bottom colour, without its picture (the
                        // message list stops above it), and a line along the top like the phone's reply bar
                        .background(accessoryFill)
                        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.3)).frame(height: 0.5) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onAccessoryHeight($0) }
                        .onDisappear { onAccessoryHeight(0) }
                }
            }
        }
        .onAppear {
            focused = true
            installPasteMonitor()
        }
        .onDisappear {
            recorder.cancel()
            if let m = pasteMonitor { NSEvent.removeMonitor(m) }
            pasteMonitor = nil
        }
        .onChange(of: focused) { focusBox.focused = focused }
        .onChange(of: conv.replyTo) { if conv.replyTo != nil { focused = true } }
        .onChange(of: conv.editing) { if conv.editing != nil { focused = true } }
    }

    /// What the bar looks like under a theme, as a plain colour: the bottom of the theme's background
    /// behind a wallpaper, else the composer colour; without a theme the window shows through, as under the bar.
    private var accessoryFill: Color {
        // a picture's bar shows the colour the picture fades into, which needn't be the theme's own
        if let img = theme.backgroundImage, let c = EdgeFades.bottomColors[img] { return c }
        return (theme.hasBackground ? theme.background?.last ?? theme.composer : theme.composer) ?? .clear
    }

    @ViewBuilder private var inputArea: some View {
        if recorder.isRecording { recordingRow } else { inputRow }
    }

    private var accessories: some View {
        VStack(spacing: 0) {
            if !conv.pending.isEmpty { pendingStrip }
            if let reply = conv.replyTo {
                banner(title: Text("Odpowiadanie ") + Text(reply.fromMe ? String(localized: "sobie") : reply.senderName).bold(),
                       text: reply.body.isEmpty ? String(localized: "Załącznik") : reply.body) { conv.replyTo = nil }
            }
            if let edit = conv.editing { banner(title: Text("Edytowanie wiadomości"), text: edit.body) { conv.editing = nil; conv.draft = "" } }
            if let err = recorder.error ?? conv.sendError {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(err).font(.caption).lineLimit(2)
                    Spacer()
                    Button { conv.sendError = nil; recorder.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
            if !conv.mentionSuggestions.isEmpty { mentionList }
        }
    }

    /// Copied from Messenger: plus, camera, photos, GIF and mic (drawn in ComposerIcons.swift) about half
    /// the height of the round "Aa" field, then the field with the smiley inside, then the quick emoji.
    private static let fieldHeight: CGFloat = 36
    /// the gap above and below the field: the 19.8 pt icons then sit 14.6 pt from the top and bottom,
    /// as far as the plus is from the left edge
    private static let edgeInset: CGFloat = 6.5

    private var inputRow: some View {
        let h = Self.fieldHeight
        return HStack(alignment: .bottom, spacing: 0) {
            // while typing the icons fold away behind an arrow, like in the phone app: they shrink into
            // the left edge one after another while the field slides over, and unfold the same way back
            ZStack(alignment: .leading) {
                tools
                    .fixedSize()
                    .frame(width: folded ? 26 : nil, alignment: .leading)
                    .allowsHitTesting(!folded)
                Button { unfold() } label: {
                    Image(systemName: "chevron.right").font(.system(size: 17, weight: .semibold))
                        .frame(width: 26, height: h).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(tint)
                .help("Pokaż opcje")
                .opacity(folded ? 1 : 0)
                .scaleEffect(folded ? 1 : 0.4)
                .rotationEffect(.degrees(folded ? 0 : -90))
                .animation(Self.foldSpring.delay(folded ? 0.08 : 0), value: folded)
                .allowsHitTesting(folded)
            }
            .frame(height: h)
            .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 10,
                          matching: .any(of: [.images, .videos]), photoLibrary: .shared())
            .onChange(of: photoItems) { loadPhotos() }
            .sheet(isPresented: $showCamera) {
                CameraSheet { url in conv.addPending([url]); focused = true }
            }
            .padding(.trailing, folded ? 10 : 11.5)

            HStack(alignment: .bottom, spacing: 6) {
                TextField("", text: $conv.draft, prompt: Text("Aa").foregroundStyle(theme.inputText(scheme).opacity(0.5)), axis: .vertical)
                    .textFieldStyle(.plain)
                    .foregroundStyle(theme.inputText(scheme))
                    .font(.system(size: 15))
                    .lineLimit(1...5)
                    .focused($focused)
                    .onChange(of: conv.draft) { old, new in
                        if new.count == old.count + 1, new.hasPrefix(old),
                           UserDefaults.standard.bool(forKey: PrefKey.emoticons),
                           let swapped = Emoticons.replaceTrailing(new) {
                            conv.draft = swapped
                            return
                        }
                        conv.draftChanged(); conv.mentionIndex = 0
                        if old.isEmpty != new.isEmpty { showTools = false }
                        let fold = !new.isEmpty && !showTools
                        if fold != folded { withAnimation(Self.foldSpring) { folded = fold } }
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                            conv.draft += "\n"
                            return .handled
                        }
                        let s = conv.mentionSuggestions
                        if !s.isEmpty { conv.pickMention(s[min(conv.mentionIndex, s.count - 1)]); return .handled }
                        // left to the text field: while macOS shows a suggestion under the word (an emoji for
                        // "polska", a correction), Return takes the suggestion; otherwise the field submits
                        return .ignored
                    }
                    .onSubmit { conv.send() }
                    .onKeyPress(.tab) {
                        let s = conv.mentionSuggestions
                        guard !s.isEmpty else { return .ignored }
                        conv.pickMention(s[min(conv.mentionIndex, s.count - 1)])
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        let n = conv.mentionSuggestions.count
                        guard n > 0 else { return .ignored }
                        conv.mentionIndex = (conv.mentionIndex + 1) % n
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        let n = conv.mentionSuggestions.count
                        guard n > 0 else { return .ignored }
                        conv.mentionIndex = (conv.mentionIndex + n - 1) % n
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if conv.replyTo != nil || conv.editing != nil {
                            conv.replyTo = nil
                            if conv.editing != nil { conv.editing = nil; conv.draft = "" }
                            return .handled
                        }
                        return .ignored
                    }
                    .frame(minHeight: h - 16)
                    .padding(.vertical, 8)
                Button {
                    showEmoji.toggle()
                } label: {
                    FilledSmiley().frame(width: 20, height: 20)
                        .frame(width: 24, height: h)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showEmoji, arrowEdge: .top) {
                    ComposerPicker(conv: conv, onEmoji: { e in
                        conv.draft += e
                        focused = true
                    }, onSent: { showEmoji = false })
                }
                .foregroundStyle(tint)
                .help("Emoji, naklejki i GIF-y")
            }
            .padding(.leading, 14).padding(.trailing, 6.7)
            .frame(minHeight: h)
            .background(RoundedRectangle(cornerRadius: h / 2, style: .continuous).fill(theme.inputFill(scheme)))
            // a click anywhere on the grey field starts typing, not only on the text line inside it
            .contentShape(RoundedRectangle(cornerRadius: h / 2, style: .continuous))
            .onTapGesture { focused = true }

            Group {
                if !conv.canSend && conv.editing == nil {
                    Button { conv.sendLike(quickEmoji) } label: { Text(quickEmoji).font(.system(size: 22)) }
                        .help("Wyślij \(quickEmoji)")
                } else {
                    Button { conv.send() } label: {
                        Group {
                            if conv.editing != nil {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 20))
                            } else {
                                SendGlyph().frame(width: 19.5, height: 19.5)
                            }
                        }
                        .foregroundStyle(tint)
                        .frame(width: 28, height: Self.fieldHeight)
                        .contentShape(Rectangle())
                    }
                    .help("Wyślij (Enter)")
                }
            }
            .buttonStyle(.plain)
            .frame(width: 28, height: h)
            .padding(.leading, 8.8)
        }
        // the plus sits as far from the left edge as the send button / emoji from the right (centre 24.5 pt in)
        .padding(.leading, 11.5).padding(.trailing, 10.5)
        .padding(.vertical, Self.edgeInset)
        // another chat's draft: folded or not straight away, without animating
        .onAppear { folded = !conv.draft.isEmpty }
        .onChange(of: conv.roomID) { showTools = false; folded = !conv.draft.isEmpty }
    }

    /// The icons fold into the arrow as soon as there's text, until the arrow is clicked.
    private static let foldSpring = Animation.spring(response: 0.34, dampingFraction: 0.8)

    private func unfold() {
        showTools = true
        withAnimation(Self.foldSpring) { folded = false }
    }

    /// One icon's part of the fold: it shrinks and fades towards the left edge, the ones nearest the
    /// field first; unfolding brings them back from the left.
    private func folding<V: View>(_ v: V, _ i: Int, of n: Int) -> some View {
        v.scaleEffect(folded ? 0.3 : 1)
            .opacity(folded ? 0 : 1)
            .offset(x: folded ? -CGFloat(i) * 6 : 0)
            .animation(Self.foldSpring.delay(folded ? Double(n - 1 - i) * 0.025 : Double(i) * 0.03), value: folded)
    }

    private var tools: some View {
        let h = Self.fieldHeight
        return HStack(spacing: 13.8) {
            folding(glyphButton(help: "Wyślij plik", action: pickFiles) { PlusGlyph().frame(width: 19.8, height: 19.8) }, 0, of: 5)
            folding(glyphButton(help: "Zrób zdjęcie") { showCamera = true } label: { CameraGlyph().frame(width: 21.8, height: 18.2) }, 1, of: 5)
            folding(glyphButton(help: "Wyślij zdjęcia z aplikacji Zdjęcia") { showPhotos = true } label: { PhotoGlyph().frame(width: 19.8, height: 18.2) }
                .overlay { if loadingPhotos { ProgressView().controlSize(.small) } }, 2, of: 5)
            folding(glyphButton(help: "Wyślij GIF-a") { showGifs.toggle() } label: { GifBadge() }
                .popover(isPresented: $showGifs, arrowEdge: .top) {
                    GifPanel(conv: conv) { showGifs = false }
                }, 3, of: 5)
            folding(glyphButton(help: "Nagraj wiadomość głosową") { Task { await recorder.start() } } label: { MicGlyph().frame(width: 15.5, height: 19.8) }, 4, of: 5)
        }
        .frame(height: h)
    }

    private func glyphButton<L: View>(help: LocalizedStringKey, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label().frame(width: 26, height: Self.fieldHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .help(help)
    }

    private func barButton(_ symbol: String, size: CGFloat, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 26, height: Self.fieldHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .help(help)
    }

    /// While recording: discard on the left, the live level and time, send on the right.
    private var recordingRow: some View {
        HStack(spacing: 12) {
            barButton("trash.fill", size: 18, help: "Odrzuć nagranie") { recorder.cancel() }
            HStack(spacing: 10) {
                Circle().fill(.red).frame(width: 9, height: 9)
                    .opacity(Int(recorder.elapsed * 2) % 2 == 0 ? 1 : 0.35)
                LevelBars(levels: recorder.levels)
                    .frame(height: 22)
                Text(Self.clock(recorder.elapsed))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.inputText(scheme).opacity(0.8))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(theme.inputFill(scheme)))
            Button {
                if let clip = recorder.finish() { conv.sendVoice(clip) }
            } label: {
                SendGlyph().frame(width: 19.5, height: 19.5).foregroundStyle(tint)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: [])
            .help("Wyślij nagranie (Enter)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, Self.edgeInset)
        .onExitCommand { recorder.cancel() }
    }

    private static func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// People to @mention, filtered by what's typed after the @.
    private var mentionList: some View {
        let list = conv.mentionSuggestions
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.userId) { i, m in
                HStack(spacing: 9) {
                    Avatar(path: m.avatar, name: conv.mentionName(m), size: 26)
                    Text(conv.mentionName(m)).font(.system(size: 13.5, weight: .medium))
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(i == min(conv.mentionIndex, list.count - 1) ? 0.1 : 0)))
                .contentShape(Rectangle())
                .onTapGesture { conv.pickMention(m); focused = true }
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.08)))
        .frame(maxWidth: 320, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.top, 8)
    }

    /// Photos and videos picked from the Photos library go to the pending attachments.
    private func loadPhotos() {
        let items = photoItems
        guard !items.isEmpty else { return }
        photoItems = []
        loadingPhotos = true
        Task {
            var urls: [URL] = []
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("messenger-photos", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (i, item) in items.enumerated() {
                guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
                let type = item.supportedContentTypes.first { $0.conforms(to: .image) || $0.conforms(to: .movie) } ?? item.supportedContentTypes.first
                let ext = type?.preferredFilenameExtension ?? "jpg"
                let url = dir.appendingPathComponent("Zdjęcie \(i + 1)-\(UUID().uuidString.prefix(4)).\(ext)")
                if (try? data.write(to: url)) != nil { urls.append(url) }
            }
            conv.addPending(urls)
            loadingPhotos = false
            focused = true
        }
    }

    /// Thumbnails of attachments waiting to be sent.
    private var pendingStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(conv.pending, id: \.self) { url in
                    PendingThumb(url: url) { conv.pending.removeAll { $0 == url } }
                }
            }
            .padding(.horizontal, 16).padding(.top, 10)
        }
    }

    /// ⌘V with an image or files on the clipboard attaches them instead of pasting text.
    private func installPasteMonitor() {
        guard pasteMonitor == nil else { return }
        let box = focusBox
        let conv = conv
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
            guard box.focused,
                  ev.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  ev.charactersIgnoringModifiers?.lowercased() == "v" else { return ev }
            let urls = ClipboardAttachments.read()
            guard !urls.isEmpty else { return ev }
            conv.addPending(urls)
            return nil
        }
    }

    /// Like the phone: "Odpowiadanie" and the name in bold on the first line, the quoted text under it in the
    /// theme's muted colour, and a round close button on the right.
    private func banner(title: Text, text: String, close: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                title.font(.system(size: 13)).lineLimit(1)
                Text(verbatim: text).font(.system(size: 12)).foregroundStyle(theme.metaText(scheme)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.primary.opacity(0.12)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Anuluj")
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.top, 10).padding(.bottom, 2)
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { r in
            guard r == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                conv.addPending(urls)
                focused = true
            }
        }
    }
}

final class FocusBox { var focused = false }

enum ClipboardAttachments {
    /// Files copied in Finder, or image data (screenshots, images copied from apps/browsers) saved to a temp file.
    static func read() -> [URL] {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls
        }
        let types: [(NSPasteboard.PasteboardType, String)] = [
            (.png, "png"), (NSPasteboard.PasteboardType("public.jpeg"), "jpg"),
            (NSPasteboard.PasteboardType("public.heic"), "heic"), (NSPasteboard.PasteboardType("com.compuserve.gif"), "gif"),
        ]
        for (type, ext) in types {
            if let data = pb.data(forType: type), let url = save(data, ext: ext) { return [url] }
        }
        if pb.availableType(from: [.tiff]) != nil, let img = NSImage(pasteboard: pb),
           let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]), let url = save(png, ext: "png") {
            return [url]
        }
        return []
    }

    private static func save(_ data: Data, ext: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("messenger-paste", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'o' HH.mm.ss"
        let url = dir.appendingPathComponent("Wklejony obraz \(f.string(from: Date()))-\(UUID().uuidString.prefix(4)).\(ext)")
        do { try data.write(to: url); return url } catch { return nil }
    }
}

struct PendingThumb: View {
    let url: URL
    var onRemove: () -> Void
    @State private var image: NSImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: "doc.fill").font(.system(size: 18))
                        Text(url.lastPathComponent).font(.system(size: 9)).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.secondary.opacity(0.15))
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .help("Usuń")
        }
        .help(url.lastPathComponent)
        .task(id: url) {
            let u = url
            image = await Task.detached { NSImage(contentsOf: u) }.value
        }
    }
}

/// The live loudness while recording, as bars that scroll in from the right.
struct LevelBars: View {
    let levels: [Float]
    var body: some View {
        GeometryReader { geo in
            let count = max(1, Int(geo.size.width / 4))
            let shown = Array(levels.suffix(count))
            HStack(alignment: .center, spacing: 2) {
                Spacer(minLength: 0)
                ForEach(Array(shown.enumerated()), id: \.offset) { _, l in
                    Capsule().frame(width: 2, height: max(3, CGFloat(l) * geo.size.height))
                }
            }
            .frame(maxHeight: .infinity)
            .foregroundStyle(.red.opacity(0.85))
        }
    }
}

/// A solid smiley with the face cut out, like the phone app's (the system's filled face symbol draws as
/// an outline when tinted with a theme gradient).
struct FilledSmiley: View {
    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                Circle()
                Group {
                    Capsule().frame(width: d * 0.11, height: d * 0.18).offset(x: -d * 0.165, y: -d * 0.09)
                    Capsule().frame(width: d * 0.11, height: d * 0.18).offset(x: d * 0.165, y: -d * 0.09)
                    SmileArc().stroke(style: StrokeStyle(lineWidth: d * 0.075, lineCap: .round))
                        .frame(width: d * 0.62, height: d * 0.62).offset(y: -d * 0.06)
                }
                // opaque, so the eyes and smile cut clean holes even when the face is drawn in a translucent style
                .foregroundStyle(.black)
                .blendMode(.destinationOut)
            }
            .frame(width: d, height: d)
            .compositingGroup()
        }
    }
}

private struct SmileArc: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: r.width / 2,
                 startAngle: .degrees(38), endAngle: .degrees(142), clockwise: false)
        return p
    }
}
