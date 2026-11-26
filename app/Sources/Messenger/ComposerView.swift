import SwiftUI
import AppKit

struct ComposerView: View {
    @Bindable var conv: ConversationModel
    let theme: ChatTheme
    let quickEmoji: String
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    private var tint: AnyShapeStyle { theme.composerTint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(theme.gradient) }
    @State private var showEmoji = false
    @State private var focusBox = FocusBox()
    @State private var pasteMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            if !conv.pending.isEmpty { pendingStrip }
            if let reply = conv.replyTo { banner(title: "Odpowiadasz: \(reply.fromMe ? "sobie" : reply.senderName)", text: reply.body.isEmpty ? "Załącznik" : reply.body) { conv.replyTo = nil } }
            if let edit = conv.editing { banner(title: "Edytujesz wiadomość", text: edit.body) { conv.editing = nil; conv.draft = "" } }
            if let err = conv.sendError {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(err).font(.caption).lineLimit(2)
                    Spacer()
                    Button { conv.sendError = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
            HStack(alignment: .bottom, spacing: 10) {
                Button(action: pickFiles) {
                    Image(systemName: "plus.circle.fill").font(.system(size: 22))
                }
                .buttonStyle(.plain)
                .foregroundStyle(tint)
                .help("Dodaj zdjęcie lub plik")
                .padding(.bottom, 4)

                HStack(alignment: .bottom, spacing: 6) {
                    TextField("", text: $conv.draft, prompt: Text("Aa").foregroundStyle(theme.inputText(scheme).opacity(0.5)), axis: .vertical)
                        .textFieldStyle(.plain)
                        .foregroundStyle(theme.inputText(scheme))
                        .font(.system(size: 14.5))
                        .lineLimit(1...8)
                        .focused($focused)
                        .onChange(of: conv.draft) { conv.draftChanged() }
                        .onKeyPress(.return, phases: .down) { press in
                            if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                                conv.draft += "\n"
                                return .handled
                            }
                            conv.send()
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
                    Button {
                        showEmoji.toggle()
                    } label: {
                        Image(systemName: "face.smiling.inverse").font(.system(size: 17))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showEmoji, arrowEdge: .top) {
                        EmojiPickerView(mode: .insert) { e in
                            conv.draft += e
                            focused = true
                        }
                    }
                    .foregroundStyle(tint)
                    .help("Emoji")
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 18).fill(theme.inputFill(scheme)))

                Group {
                    if !conv.canSend && conv.editing == nil {
                        Button { conv.sendLike(quickEmoji) } label: { Text(quickEmoji).font(.system(size: 22)) }
                            .help("Wyślij \(quickEmoji)")
                    } else {
                        Button { conv.send() } label: {
                            Image(systemName: conv.editing != nil ? "checkmark.circle.fill" : "paperplane.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(tint)
                        }
                        .help("Wyślij (Enter)")
                    }
                }
                .buttonStyle(.plain)
                .padding(.bottom, 3)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        // over a wallpaper the bar stays transparent, like in Messenger
        .background(theme.hasBackground ? .clear : (theme.composer ?? .clear))
        .onAppear {
            focused = true
            installPasteMonitor()
        }
        .onDisappear {
            if let m = pasteMonitor { NSEvent.removeMonitor(m) }
            pasteMonitor = nil
        }
        .onChange(of: focused) { focusBox.focused = focused }
        .onChange(of: conv.replyTo) { if conv.replyTo != nil { focused = true } }
        .onChange(of: conv.editing) { if conv.editing != nil { focused = true } }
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

    private func banner(title: String, text: String, close: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.bold())
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 16).padding(.top, 8)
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
