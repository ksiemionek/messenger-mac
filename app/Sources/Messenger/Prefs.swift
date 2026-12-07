import SwiftUI
import AppKit

enum PrefKey {
    /// room ID → time of its last message when it was hidden from the chat list
    static let hiddenChats = "hiddenChats"
    static let quickReactions = "quickReactions"
    static let recentEmoji = "recentEmoji"
    static let notifEnabled = "notifEnabled"
    static let notifSound = "notifSound"
    static let notifSoundName = "notifSoundName"
    static let notifBadge = "notifBadge"
    static let notifVolume = "notifVolume"
    /// the first-launch question about notifications has been answered
    static let notifAsked = "notifAsked"
    static let notifPreview = "notifPreview"
    static let appearance = "appearance"
    static let textScale = "textScale"
    static let emoticons = "emoticons"
    static let giphyKey = "giphyKey"
    static let autoUpdateCheck = "autoUpdateCheck"
    static let lastRoom = "lastRoom"
    static func theme(_ room: String) -> String { "theme." + room }
    static func quickEmoji(_ room: String) -> String { "quick." + room }
}

enum Prefs {
    static let defaultQuickReactions = ["❤️", "😆", "😮", "😢", "😠", "👍"]

    static func register() {
        UserDefaults.standard.register(defaults: [
            // by default a new message only makes a sound: no banners and no count on the Dock icon
            PrefKey.notifEnabled: false,
            PrefKey.notifBadge: false,
            PrefKey.notifVolume: 1.0,
            PrefKey.notifSound: true,
            PrefKey.notifSoundName: "Bottle",
            PrefKey.notifPreview: true,
            PrefKey.appearance: "system",
            PrefKey.textScale: 1.0,
            PrefKey.emoticons: true,
            PrefKey.autoUpdateCheck: true,
            PrefKey.quickReactions: defaultQuickReactions.joined(separator: "|"),
        ])
    }

    static func split(_ s: String) -> [String] { s.split(separator: "|").map(String.init) }

    static func addRecent(_ emoji: String) {
        var list = split(UserDefaults.standard.string(forKey: PrefKey.recentEmoji) ?? "")
        list.removeAll { $0 == emoji }
        list.insert(emoji, at: 0)
        UserDefaults.standard.set(list.prefix(27).joined(separator: "|"), forKey: PrefKey.recentEmoji)
    }
}

struct ChatTheme: Identifiable, Hashable {
    let id: String
    let name: String
    let colors: [Color]
    var outgoingText: Color = .white
    var incoming: [Color]? = nil
    var incomingText: Color? = nil
    var background: [Color]? = nil
    var backgroundImage: String? = nil
    var composer: Color? = nil
    var composerInput: Color? = nil
    var composerTint: Color? = nil
    var titleBar: Color? = nil
    var titleBarText: Color? = nil
    var titleBarTint: Color? = nil
    var reactionPill: Color? = nil
    var secondaryText: Color? = nil

    var gradient: LinearGradient {
        LinearGradient(colors: colors.count == 1 ? [colors[0], colors[0]] : colors, startPoint: .top, endPoint: .bottom)
    }
    var accent: Color { composerTint ?? colors.first ?? .mxBlue }
    var hasBackground: Bool { backgroundImage != nil || !(background ?? []).isEmpty }

    func incomingFill(_ scheme: ColorScheme) -> AnyShapeStyle {
        if let inc = incoming, !inc.isEmpty {
            return AnyShapeStyle(LinearGradient(colors: inc.count == 1 ? [inc[0], inc[0]] : inc, startPoint: .top, endPoint: .bottom))
        }
        return AnyShapeStyle(scheme == .dark ? Color.mxIncomingDark : Color.mxIncomingLight)
    }

    func incomingSolid(_ scheme: ColorScheme) -> Color {
        incoming?.first ?? (scheme == .dark ? .mxIncomingDark : .mxIncomingLight)
    }

    var incomingTextColor: Color { incomingText ?? .primary }

    /// Bubble behind a quoted message in a reply, matching the phone app:
    /// - a theme (own bubble colour or a wallpaper): a shade of the bubble, lighter on a dark bubble and
    ///   darker on a light one, so the quote reads apart from the reply that overlaps it;
    /// - no theme: a darker grey than the reply on black (a touch darker than the bubble in light mode).
    func quoteFill(_ scheme: ColorScheme) -> Color {
        let base = incomingSolid(scheme)
        if incoming != nil || hasBackground {
            let dark = (ChatTheme.luminance(base) ?? 0) < 0.3
            return dark ? base.mix(with: .white, by: 0.13) : base.mix(with: .black, by: 0.07)
        }
        return scheme == .dark ? Color(white: 0.11) : base.mix(with: .black, by: 0.06)
    }

    /// The composer icons' colour: the theme's own tint, else the end of the bubble gradient.
    var iconTint: Color { composerTint ?? colors.last ?? .mxBlue }

    /// Text and arrow of a quote, as on the phone: the bubble's own text colour muted (lavender on a navy
    /// bubble), a light shade of the theme colour on stock bubbles over a wallpaper, or plain grey.
    func quoteText(_ scheme: ColorScheme) -> Color {
        if incoming != nil {
            return incomingTextColor.mix(with: incomingSolid(scheme), by: 0.42)
        }
        if hasBackground {
            return scheme == .dark ? iconTint.mix(with: .white, by: 0.4) : iconTint
        }
        return scheme == .dark ? Color(white: 0.66) : Color(white: 0.42)
    }

    /// Theme's input colour, unless it's the flat grey Facebook sends for some custom themes.
    private var usableComposerInput: Color? {
        guard let c = composerInput, let n = NSColor(c).usingColorSpace(.sRGB) else { return nil }
        let r = n.redComponent, g = n.greenComponent, b = n.blueComponent
        let spread = max(r, g, b) - min(r, g, b)
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return (spread < 0.06 && lum > 0.3 && lum < 0.8) ? nil : c
    }

    /// Fill of the message field.
    func inputFill(_ scheme: ColorScheme) -> AnyShapeStyle {
        if let c = usableComposerInput { return AnyShapeStyle(c) }
        if hasBackground { return AnyShapeStyle(scheme == .dark ? Color.black.opacity(0.38) : Color.white.opacity(0.6)) }
        return AnyShapeStyle(Color.secondary.opacity(0.12))
    }

    /// Text colour inside the message field.
    func inputText(_ scheme: ColorScheme) -> Color {
        if let c = usableComposerInput { return ChatTheme.readableText(on: [c]) }
        if hasBackground { return scheme == .dark ? .white : Color(white: 0.08) }
        return .primary
    }
    var secondaryTextColor: Color { secondaryText ?? .secondary }

    /// Small words over the chat ("Seen", "Sent", names, times), as on the phone: plain grey without a
    /// wallpaper; on one, the wallpaper's own colour lifted towards white (darkened on a light one), so it
    /// reads as part of the background rather than taking the bubbles' colour.
    func metaText(_ scheme: ColorScheme) -> Color {
        guard hasBackground else { return .secondary }
        guard let bg = background?.last ?? composer ?? titleBar,
              let lum = ChatTheme.luminance(bg) else { return .secondary }
        return lum < 0.3 ? bg.mix(with: .white, by: 0.6) : bg.mix(with: .black, by: 0.55)
    }

    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    /// "#RRGGBB" or "#AARRGGBB".
    static func hex(_ s: String?) -> Color? {
        guard let s else { return nil }
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard let v = UInt32(t, radix: 16) else { return nil }
        if t.count == 8 {
            let a = Double((v >> 24) & 0xff) / 255
            return Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255, opacity: a)
        }
        return t.count == 6 ? hex(v) : nil
    }

    static func luminance(_ c: Color) -> Double? {
        guard let n = NSColor(c).usingColorSpace(.sRGB) else { return nil }
        func lin(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(n.redComponent) + 0.7152 * lin(n.greenComponent) + 0.0722 * lin(n.blueComponent)
    }

    /// WCAG contrast ratio of two colours.
    static func contrast(_ a: Color, _ b: Color) -> Double? {
        guard let la = luminance(a), let lb = luminance(b) else { return nil }
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func averageLuminance(_ colors: [Color]) -> Double? {
        let l = colors.compactMap(luminance)
        return l.isEmpty ? nil : l.reduce(0, +) / Double(l.count)
    }

    /// White on dark bubbles, near-black on light ones.
    static func readableText(on colors: [Color]) -> Color {
        guard let l = averageLuminance(colors) else { return .white }
        return (1.05) / (l + 0.05) >= (l + 0.05) / 0.0546 ? .white : Color(white: 0.08)
    }

    /// The theme's text colour if it contrasts enough with the bubble (WCAG ≥ 3:1), else black/white.
    static func legible(_ text: Color?, on bubble: [Color]) -> Color {
        guard let text, let lt = luminance(text), let lb = averageLuminance(bubble) else { return readableText(on: bubble) }
        let ratio = (max(lt, lb) + 0.05) / (min(lt, lb) + 0.05)
        return ratio >= 3 ? text : readableText(on: bubble)
    }

    static func hexList(_ l: [String]?) -> [Color]? {
        let cs = (l ?? []).compactMap { hex($0) }
        return cs.isEmpty ? nil : cs
    }

    /// Messenger's current default look (blue → purple).
    static let messenger = ChatTheme(id: "", name: String(localized: "Domyślny"), colors: [hex(0x8A45FF), hex(0x0084FF)])

    init(id: String, name: String, colors: [Color]) {
        self.id = id
        self.name = name
        self.colors = colors
    }

    init(_ info: ThemeInfo, scheme: ColorScheme = .light) {
        let style = (scheme == .dark ? (info.dark ?? info.light) : (info.light ?? info.dark))
        let cs = ChatTheme.hexList(style?.outgoing) ?? ChatTheme.hexList(info.colors) ?? ChatTheme.messenger.colors
        self.init(id: info.fbid, name: info.name, colors: cs)
        outgoingText = ChatTheme.readableText(on: cs)
        guard let st = style else { return }
        outgoingText = ChatTheme.legible(ChatTheme.hex(st.outgoingText), on: cs)
        incoming = ChatTheme.hexList(st.incoming)
        incomingText = incoming.map { ChatTheme.legible(ChatTheme.hex(st.incomingText), on: $0) } ?? ChatTheme.hex(st.incomingText)
        background = ChatTheme.hexList(st.background)
        backgroundImage = (st.backgroundImage?.isEmpty == false) ? st.backgroundImage : nil
        composer = ChatTheme.hex(st.composer)
        composerInput = ChatTheme.hex(st.composerInput)
        composerTint = ChatTheme.hex(st.composerTint)
        titleBar = ChatTheme.hex(st.titleBar)
        titleBarText = ChatTheme.hex(st.titleBarText)
        titleBarTint = ChatTheme.hex(st.titleBarTint)
        reactionPill = ChatTheme.hex(st.reactionPill)
        secondaryText = ChatTheme.hex(st.secondaryText)
    }

    /// The theme to draw for a chat, given what Facebook told us.
    static func from(_ s: RoomSettings?, scheme: ColorScheme) -> ChatTheme {
        guard let s, !s.themeFbid.isEmpty else { return .messenger }
        if let t = s.theme { return ChatTheme(t, scheme: scheme) }
        if let c = hex(s.bubbleColor) { return ChatTheme(id: s.themeFbid, name: String(localized: "Motyw"), colors: [c]) }
        return .messenger
    }
}

// MARK: - Settings window

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Ogólne", systemImage: "gearshape") }
            NotificationSettings().tabItem { Label("Powiadomienia", systemImage: "bell") }
            ReactionSettings().tabItem { Label("Reakcje i GIF-y", systemImage: "face.smiling") }
        }
        .frame(width: 480, height: 420)
    }
}

private struct GeneralSettings: View {
    @AppStorage(PrefKey.appearance) private var appearance = "system"
    @AppStorage(PrefKey.textScale) private var textScale = 1.0
    @AppStorage(PrefKey.emoticons) private var emoticons = true
    @AppStorage(PrefKey.autoUpdateCheck) private var autoUpdate = true
    @State private var language = AppLanguage.current
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Picker("Język", selection: $language) {
                Text("Systemowy").tag("system")
                // each language under its own name, whatever the app is showing now
                Text(verbatim: "Polski").tag("pl")
                Text(verbatim: "English").tag("en")
            }
            .onChange(of: language) { _, l in
                AppLanguage.set(l)
                AppLanguage.askToRelaunch()
            }
            Toggle("Sprawdzaj aktualizacje automatycznie", isOn: $autoUpdate)
            Picker("Wygląd", selection: $appearance) {
                Text("Systemowy").tag("system")
                Text("Jasny").tag("light")
                Text("Ciemny").tag("dark")
            }
            Picker("Rozmiar tekstu", selection: $textScale) {
                Text("Mały").tag(0.9)
                Text("Normalny").tag(1.0)
                Text("Duży").tag(1.15)
                Text("Bardzo duży").tag(1.3)
            }
            Toggle("Zamieniaj emotikony na emoji, np. :( → 🙁", isOn: $emoticons)
            Section("Konto") {
                if let user = app.status?.user {
                    LabeledContent("Zalogowano jako", value: user.name)
                }
                Button("Wyloguj…", role: .destructive) { Task { await app.logout() } }
            }
        }
        .formStyle(.grouped)
    }
}

private struct NotificationSettings: View {
    @AppStorage(PrefKey.notifEnabled) private var enabled = false
    @AppStorage(PrefKey.notifSound) private var sound = true
    @AppStorage(PrefKey.notifPreview) private var preview = true
    @AppStorage(PrefKey.notifSoundName) private var soundName = "Bottle"
    @AppStorage(PrefKey.notifBadge) private var badge = false
    @AppStorage(PrefKey.notifVolume) private var volume = 1.0

    /// the menu item that opens a file chooser instead of being a sound itself
    private static let pickTag = "__pick__"

    /// the Mac's own alert sounds
    private static let sounds: [String] = {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? []
        return files.filter { $0.hasSuffix(".aiff") }.map { String($0.dropLast(5)) }.sorted()
    }()

    var body: some View {
        Form {
            Toggle("Dźwięk nowych wiadomości", isOn: $sound)
            Picker("Dźwięk", selection: $soundName) {
                ForEach(Self.sounds, id: \.self) { Text($0).tag($0) }
                Divider()
                if soundName.hasPrefix(CustomSound.prefix) {
                    Text(CustomSound.title(soundName)).tag(soundName)
                }
                Text("Własny dźwięk…").tag(Self.pickTag)
            }
            .disabled(!sound)
            // heard as it's picked
            .onChange(of: soundName) { old, n in
                if n == Self.pickTag {
                    // choosing a file; cancelling keeps the sound that was there
                    let previous = old
                    DispatchQueue.main.async {
                        soundName = CustomSound.pick() ?? previous
                    }
                    return
                }
                Notifier.preview(n)
            }
            LabeledContent("Głośność") {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    // heard once let go, at the new level
                    Slider(value: $volume, in: 0.05...1) { editing in if !editing { Notifier.preview(soundName) } }
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
            }
            .disabled(!sound)
            Toggle("Pokazuj powiadomienia o nowych wiadomościach", isOn: $enabled)
                .onChange(of: enabled) { _, on in if on { Notifier.requestBanners() } }
            Toggle("Pokazuj treść wiadomości w powiadomieniu", isOn: $preview).disabled(!enabled)
            Toggle("Liczba nieprzeczytanych czatów na ikonie w Docku", isOn: $badge)
                .onChange(of: badge) { AppModel.shared.updateBadge() }
            // to hear what a new message sounds like without waiting for one
            Button("Wyślij testowe powiadomienie") {
                Notifier.shared.post(roomID: "", roomName: "Messenger", isDM: true, sender: "Messenger",
                                     preview: String(localized: "Tak wygląda powiadomienie o nowej wiadomości."))
            }
            .disabled(!enabled && !sound)
            Text("Pojedyncze czaty wyciszysz w ich ustawieniach (ikona ⓘ w nagłówku rozmowy) albo prawym przyciskiem na liście czatów.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct ReactionSettings: View {
    @AppStorage(PrefKey.giphyKey) private var giphyKey = ""
    var body: some View {
        Form {
            Section("Szybkie reakcje") {
                Text("Te emoji pojawiają się na górze panelu reakcji. Kliknij miejsce, a potem wybierz nowe emoji.")
                    .font(.caption).foregroundStyle(.secondary)
                QuickReactionsEditor()
            }
            Section("GIF-y i naklejki") {
                TextField("Klucz API GIPHY", text: $giphyKey, prompt: Text("wklej klucz"))
                Text("Z kluczem w zakładkach GIF i Naklejki pojawia się wyszukiwarka GIPHY. Darmowy klucz dostaniesz na developers.giphy.com (Create an App → API). Bez klucza widać GIF-y i naklejki z twoich czatów.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct QuickReactionsEditor: View {
    @AppStorage(PrefKey.quickReactions) private var raw = Prefs.defaultQuickReactions.joined(separator: "|")
    @State private var editingSlot: Int?

    var body: some View {
        let list = Prefs.split(raw)
        HStack(spacing: 8) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, e in
                Button { editingSlot = i } label: {
                    Text(e).font(.system(size: 26))
                        .frame(width: 44, height: 44)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .popover(isPresented: Binding(get: { editingSlot == i }, set: { if !$0 { editingSlot = nil } })) {
                    EmojiPickerView(mode: .insert) { picked in
                        var l = Prefs.split(raw)
                        if i < l.count { l[i] = picked }
                        raw = l.joined(separator: "|")
                        editingSlot = nil
                    }
                }
            }
            Spacer()
            Button("Przywróć domyślne") { raw = Prefs.defaultQuickReactions.joined(separator: "|") }
        }
    }
}

/// The interface language: the system's choice, or Polish or English picked in Settings. macOS picks a
/// bundle's language when the app starts, so a change applies after a relaunch.
enum AppLanguage {
    private static let key = "AppleLanguages"

    /// "system", "pl" or "en"
    static var current: String {
        let own = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key] as? [String]
        guard let first = own?.first else { return "system" }
        return first.hasPrefix("en") ? "en" : "pl"
    }

    static func set(_ language: String) {
        if language == "system" {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set([language], forKey: key)
        }
    }

    @MainActor static func askToRelaunch() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Język zmieni się po ponownym uruchomieniu aplikacji.")
        alert.addButton(withTitle: String(localized: "Uruchom ponownie"))
        alert.addButton(withTitle: String(localized: "Później"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // a shell outlives this process and opens the app again once it has quit
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"",
                       Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}
