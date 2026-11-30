import SwiftUI
import AppKit

/// Right-hand "chat info" panel laid out like Messenger's: collapsible sections with rows,
/// some of which open a sub-page (themes, nicknames, media, files).
struct ChatInfoView: View {
    let room: Room
    let conv: ConversationModel
    var onOpenImage: (String) -> Void
    var onJump: (String) -> Void
    var onSearch: () -> Void = {}

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @State private var page: Page = .main
    @State private var open: Set<String> = ["custom", "search", "media", "privacy", "members"]
    @State private var showEmojiPicker = false
    @State private var renaming = false
    @State private var newName = ""

    enum Page: Equatable { case main, themes, nicknames, media, files }

    private var isGroup: Bool { !room.isDm && room.memberCount > 2 }
    private var theme: ChatTheme { conv.theme(scheme) }

    var body: some View {
        VStack(spacing: 0) {
            switch page {
            case .main: main
            case .themes: subpage("Motywy") { ThemePickerPage(conv: conv) }
            case .nicknames: subpage("Nicki") { NicknamesPage(conv: conv) }
            case .media: subpage("Multimedia") { MediaPage(conv: conv, kind: "media", onOpenImage: onOpenImage, onJump: onJump) }
            case .files: subpage("Pliki") { MediaPage(conv: conv, kind: "files", onOpenImage: onOpenImage, onJump: onJump) }
            }
            if let err = conv.settingsError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Messenger odrzucił zmianę: \(err)").font(.caption)
                    Spacer()
                    Button { conv.settingsError = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(10)
                .background(.orange.opacity(0.1))
            }
        }
        .frame(minWidth: 260, idealWidth: 300)
        .onChange(of: page) { old, _ in
            if old == .media || old == .files { app.scheduleMemoryRelief() }
        }
        .onDisappear { app.scheduleMemoryRelief() }
        .task {
            if app.themes.isEmpty { await app.loadThemes() }
            if conv.members.isEmpty { await conv.loadMembers() }
        }
        .alert("Zmień nazwę czatu", isPresented: $renaming) {
            TextField("Nazwa", text: $newName)
            Button("Zapisz") { conv.rename(newName) }
            Button("Anuluj", role: .cancel) {}
        }
    }

    // MARK: - main page

    private var main: some View {
        ScrollView {
            VStack(spacing: 4) {
                header
                section("info", "Informacje o czacie") {
                    if isGroup {
                        row(icon: "pencil", "Zmień nazwę czatu") { newName = room.name; renaming = true }
                    }
                    if let url = conv.settings?.profileUrl.flatMap(URL.init(string:)) {
                        row(icon: "person.crop.circle", "Wyświetl profil") { NSWorkspace.shared.open(url) }
                    }
                    if let url = conv.settings?.threadUrl.flatMap(URL.init(string:)) {
                        row(icon: "safari", "Otwórz w przeglądarce") { NSWorkspace.shared.open(url) }
                    }
                }
                section("custom", "Dostosuj czat") {
                    row(leading: AnyView(ThemeIcon(theme: theme, iconURL: conv.settings?.theme?.iconUrl, size: 26)), "Zmień motyw") { page = .themes }
                    row(leading: AnyView(Text(conv.quickEmoji).font(.system(size: 21)).frame(width: 26, height: 26)), "Zmień ikonę emoji") {
                        showEmojiPicker = true
                    }
                    .popover(isPresented: $showEmojiPicker, arrowEdge: .leading) {
                        EmojiPickerView(mode: .insert) { e in
                            conv.setQuickEmoji(e)
                            showEmojiPicker = false
                        }
                    }
                    row(leading: AnyView(Text("Aa").font(.system(size: 17, weight: .bold)).frame(width: 26, height: 26)), "Edytuj nicki") { page = .nicknames }
                }
                if isGroup && !conv.members.isEmpty {
                    section("members", "Członkowie czatu") {
                        ForEach(conv.members.sorted { $0.name < $1.name }) { m in
                            HStack(spacing: 10) {
                                Avatar(path: m.avatar, name: m.name, size: 30)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(m.userId == "@me:local" ? "Ty" : conv.displayName(m.userId, fallback: m.name)).font(.system(size: 14))
                                    if conv.nickname(m.userId) != nil {
                                        Text(m.name).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10).padding(.vertical, 4)
                        }
                    }
                }
                section("search", "Szukaj") {
                    row(icon: "magnifyingglass", "Szukaj w rozmowie") { onSearch() }
                }
                section("media", "Multimedia i pliki") {
                    row(icon: "photo.fill", "Multimedia") { page = .media }
                    row(icon: "doc.text.fill", "Pliki") { page = .files }
                }
                section("privacy", "Prywatność i pomoc") {
                    if room.isMuted {
                        row(icon: "bell.fill", "Wyłącz wyciszenie") { app.setMuted(room.roomId, false) }
                    } else {
                        Menu {
                            Button("Na 15 minut") { app.setMuted(room.roomId, true, minutes: 15) }
                            Button("Na 1 godzinę") { app.setMuted(room.roomId, true, minutes: 60) }
                            Button("Na 8 godzin") { app.setMuted(room.roomId, true, minutes: 480) }
                            Button("Na 24 godziny") { app.setMuted(room.roomId, true, minutes: 1440) }
                            Divider()
                            Button("Do odwołania") { app.setMuted(room.roomId, true) }
                        } label: {
                            rowLabel(leading: AnyView(icon("bell.slash.fill")), "Wycisz powiadomienia")
                        }
                        .menuStyle(.button)
                        .buttonStyle(RowButtonStyle())
                        .menuIndicator(.hidden)
                    }
                    row(icon: "envelope.badge.fill", "Oznacz jako nieprzeczytane") { app.markUnread(room.roomId) }
                    if conv.settings?.encrypted == true {
                        HStack(alignment: .top, spacing: 12) {
                            icon("lock.fill")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Szyfrowanie end-to-end").font(.system(size: 14))
                                Text("Wiadomości i połączenia są zabezpieczone szyfrowaniem end-to-end.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    if let url = (conv.settings?.profileUrl ?? conv.settings?.threadUrl).flatMap(URL.init(string:)) {
                        row(icon: "hand.raised.fill", "Zablokuj lub zgłoś…") { NSWorkspace.shared.open(url) }
                            .help("Otwiera Facebooka w przeglądarce")
                    }
                }
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 8)
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Avatar(path: room.avatar, name: room.displayName, size: 76)
            Text(room.displayName).font(.title3.bold()).multilineTextAlignment(.center)
            if conv.settings?.encrypted == true {
                Label("Szyfrowanie end-to-end", systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
            } else if isGroup {
                Text("\(room.memberCount) osób").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 22) {
                if let url = conv.settings?.profileUrl.flatMap(URL.init(string:)) {
                    circleButton("person.fill", "Profil") { NSWorkspace.shared.open(url) }
                }
                circleButton(room.isMuted ? "bell.slash.fill" : "bell.fill", room.isMuted ? "Wyciszony" : "Wycisz") {
                    app.setMuted(room.roomId, !room.isMuted)
                }
                circleButton("envelope.badge", "Nieprzeczytane") { app.markUnread(room.roomId) }
            }
            .padding(.top, 4)
        }
        .padding(.top, 18).padding(.bottom, 10)
    }

    // MARK: - building blocks

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15))
            .frame(width: 26, height: 26)
    }

    private func rowLabel(leading: AnyView, _ title: String) -> some View {
        HStack(spacing: 12) {
            leading
            Text(title).font(.system(size: 14))
            Spacer()
        }
        .contentShape(Rectangle())
    }

    private func row(icon name: String, _ title: String, action: @escaping () -> Void) -> some View {
        row(leading: AnyView(icon(name)), title, action: action)
    }

    private func row(leading: AnyView, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { rowLabel(leading: leading, title) }
            .buttonStyle(RowButtonStyle())
    }

    private func section<Content: View>(_ key: String, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        let expanded = open.contains(key)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if expanded { open.remove(key) } else { open.insert(key) }
                }
            } label: {
                HStack {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            if expanded { content() }
        }
    }

    private func circleButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.secondary.opacity(0.16)))
                Text(title).font(.caption2)
            }
        }
        .buttonStyle(.plain)
    }

    private func subpage<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { page = .main } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.secondary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Text(title).font(.system(size: 16, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            Divider()
            content()
        }
    }
}

/// Full-width row with a Messenger-like hover highlight.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration)
    }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        var body: some View {
            configuration.label
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : hover ? 0.06 : 0))
                )
                .onHover { hover = $0 }
        }
    }
}

// MARK: - Themes

struct ThemePickerPage: View {
    let conv: ConversationModel
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                preview
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 14) {
                    ForEach(app.themes) { t in
                        let ct = ChatTheme(t, scheme: scheme)
                        let selected = conv.settings?.themeFbid == t.fbid
                        Button { conv.setTheme(t) } label: {
                            VStack(spacing: 6) {
                                ThemeIcon(theme: ct, iconURL: t.iconUrl, size: 44)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2.5).padding(-5))
                                Text(t.name).font(.caption).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
                Text("Motyw zmienia się dla wszystkich osób w czacie, także w Messengerze na telefonie.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
        }
    }

    /// Two sample bubbles on the current theme's wallpaper.
    private var preview: some View {
        let t = conv.theme(scheme)
        return VStack(spacing: 6) {
            HStack {
                Text("Hej! Jak leci? 👋")
                    .foregroundStyle(t.incomingTextColor)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(t.incomingFill(scheme)))
                Spacer()
            }
            HStack {
                Spacer()
                Text("Super, nowy motyw ✨")
                    .foregroundStyle(t.outgoingText)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(t.gradient))
            }
        }
        .font(.system(size: 13))
        .padding(12)
        .frame(height: 110)
        .background {
            ZStack {
                Color.secondary.opacity(0.07)
                ThemeBackground(theme: t)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

// MARK: - Nicknames

struct NicknamesPage: View {
    let conv: ConversationModel
    @State private var editing: String?
    @State private var text = ""
    @FocusState private var focused: Bool

    private var people: [Member] {
        conv.members.sorted { a, b in
            if a.userId == "@me:local" { return false }
            if b.userId == "@me:local" { return true }
            return a.name < b.name
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(people) { m in
                    let me = m.userId == "@me:local"
                    let nick = conv.nickname(m.userId)
                    HStack(spacing: 10) {
                        Avatar(path: m.avatar, name: m.name, size: 36)
                        if editing == m.userId {
                            TextField(me ? "Twój nick" : m.name, text: $text)
                                .textFieldStyle(.roundedBorder)
                                .focused($focused)
                                .onSubmit { save(m) }
                            Button { save(m) } label: { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)) }
                                .buttonStyle(.plain).foregroundStyle(Color.mxBlue)
                        } else {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(nick ?? (me ? "Ty" : m.name)).font(.system(size: 14, weight: .medium))
                                Text(nick != nil ? (me ? "Ty" : m.name) : "Ustaw nick").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "pencil").foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard editing != m.userId else { return }
                        text = nick ?? ""
                        editing = m.userId
                        focused = true
                    }
                }
                Text("Nicki widzą wszystkie osoby w czacie. Zostaw puste pole, aby usunąć nick.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(10)
            }
            .padding(6)
        }
        .onExitCommand { editing = nil }
    }

    private func save(_ m: Member) {
        if text.trimmingCharacters(in: .whitespaces) != (conv.nickname(m.userId) ?? "") {
            conv.setNickname(m.userId, text)
        }
        editing = nil
    }
}

// MARK: - Media & files

struct MediaPage: View {
    let conv: ConversationModel
    let kind: String
    var onOpenImage: (String) -> Void
    var onJump: (String) -> Void
    @State private var items: [Message] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var reachedStart = false
    /// Stopped after a few empty batches; the user can ask to keep going.
    @State private var paused = false
    @State private var oldestTS: Int64 = 0

    /// How many history batches to fetch per automatic step before pausing when nothing new turns up.
    private let emptyBatchesBeforePause = 3

    var body: some View {
        Group {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    if kind == "media" {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                            ForEach(items) { m in mediaCell(m) }
                        }
                        .padding(6)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { m in fileRow(m) }
                        }
                        .padding(6)
                    }
                    footer
                }
            }
        }
        .task {
            await fetchPage()
            loaded = true
            if items.count < 30 { await loadMore() }
        }
    }

    private var noun: String { kind == "media" ? "zdjęć i filmów" : "plików" }

    private var searchedUntil: String? {
        guard oldestTS > 0 else { return nil }
        let d = Date(timeIntervalSince1970: TimeInterval(oldestTS) / 1000)
        let f = DateFormatter()
        f.locale = Locale(identifier: "pl_PL")
        f.dateFormat = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? "d MMMM" : "d MMMM yyyy"
        return f.string(from: d)
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: 8) {
            if reachedStart {
                Text(items.isEmpty ? "Brak \(noun) w tym czacie" : "To już wszystko")
                    .font(.caption).foregroundStyle(.secondary)
            } else if loading {
                ProgressView().controlSize(.small)
                Text("Wczytywanie starszych…").font(.caption).foregroundStyle(.secondary)
            } else if paused {
                Text(items.isEmpty ? "Nie znaleziono \(noun)" : "Nie znaleziono więcej \(noun)")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Szukaj dalej") { paused = false; Task { await loadMore() } }
                    .controlSize(.small)
            }
            if !reachedStart, let until = searchedUntil {
                Text("Przeszukano historię do \(until)").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        // runs again whenever new items arrive while the footer is still on screen
        .task(id: items.count) { if !paused { await loadMore() } }
    }

    /// Next page of already-downloaded media, older than what we show. Returns how many were new.
    @discardableResult
    private func fetchPage() async -> Int {
        var q = ["kind": kind]
        if let last = items.last { q["before_ts"] = String(last.ts) }
        let r = try? await Engine.shared.request("GET", conv.path + "/media", query: q, as: MessagesListResponse.self)
        if let o = r?.oldestTs, o > 0 { oldestTS = o }
        let known = Set(items.map(\.eventId))
        let fresh = (r?.messages ?? []).filter { !known.contains($0.eventId) }
        items.append(contentsOf: fresh)
        return fresh.count
    }

    /// Pull older history from Messenger one batch at a time, showing results as they come.
    private func loadMore() async {
        guard !loading, !reachedStart, !paused else { return }
        loading = true
        defer { loading = false }
        if await fetchPage() > 0 { return }
        for _ in 0..<emptyBatchesBeforePause {
            let resp = try? await Engine.shared.post(conv.path + "/backfill", timeout: 60)
            if let o = resp?["oldest_ts"]?.number, o > 0 { oldestTS = Int64(o) }
            let got = await fetchPage()
            if resp == nil || resp?["done"]?.bool == true {
                if got == 0 { reachedStart = true }
                return
            }
            if got > 0 { return }
        }
        paused = true
    }

    private func mediaCell(_ m: Message) -> some View {
        let media = m.media!
        let isVideo = m.kind == "video"
        return Color.secondary.opacity(0.1)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                RemoteImage(path: isVideo ? (media.thumb ?? media.url) : media.url, maxPoint: 120)
            }
            .overlay {
                if isVideo {
                    Image(systemName: "play.circle.fill").font(.system(size: 24)).foregroundStyle(.white).shadow(radius: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .onTapGesture {
                if isVideo { onJump(m.eventId) } else { onOpenImage(media.url) }
            }
            .contextMenu {
                Button("Pokaż w czacie") { onJump(m.eventId) }
                Button("Zapisz…") { save(m) }
            }
    }

    private func fileRow(_ m: Message) -> some View {
        let media = m.media!
        return Button { save(m) } label: {
            HStack(spacing: 10) {
                Image(systemName: m.kind == "audio" ? "waveform" : "doc.fill")
                    .font(.system(size: 16))
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(media.name ?? (m.body.isEmpty ? "Plik" : m.body)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(subtitle(m)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .contextMenu { Button("Pokaż w czacie") { onJump(m.eventId) } }
    }

    private func subtitle(_ m: Message) -> String {
        var parts: [String] = []
        if let s = m.media?.size, s > 0 { parts.append(ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)) }
        parts.append(TimeFormat.separator(m.date))
        return parts.joined(separator: " · ")
    }

    private func save(_ m: Message) {
        guard let media = m.media, let url = Engine.shared.mediaURL(media.url) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = media.name ?? (m.kind == "image" ? "zdjecie.jpg" : m.kind == "video" ? "film.mp4" : "plik")
        panel.begin { r in
            guard r == .OK, let dest = panel.url else { return }
            Task { if let (d, _) = try? await URLSession.shared.data(from: url) { try? d.write(to: dest) } }
        }
    }
}

struct MessagesListResponse: Decodable {
    var messages: [Message]
    var oldestTs: Int64?
}

/// Theme swatch: Messenger's icon image when we have one, else the bubble gradient.
struct ThemeIcon: View {
    let theme: ChatTheme
    let iconURL: String?
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(theme.gradient)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
            .task(id: iconURL) {
                guard let url = Engine.shared.mediaURL(iconURL) else { image = nil; return }
                image = await ImageCache.shared.load(url, maxPoint: size)
            }
    }
}
