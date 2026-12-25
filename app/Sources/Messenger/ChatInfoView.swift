import SwiftUI
import AppKit

/// Right-hand "chat info" panel laid out like Messenger's on the phone: the header with round
/// shortcuts, then grouped cards (members, media, actions, privacy); some rows open a sub-page.
struct ChatInfoView: View {
    let room: Room
    let conv: ConversationModel
    var onOpenImage: (String) -> Void
    var onJump: (String) -> Void
    var onSearch: () -> Void = {}

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @State private var page: Page = .main
    @State private var showEmojiPicker = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var addingMembers = false
    /// the members page shows only admins ("Administratorzy" tab)
    @State private var adminsOnly = false

    enum Page: Equatable { case main, customize, themes, nicknames, members, media }

    private var isGroup: Bool { !(conv.settings?.isDm ?? room.isDm) }
    private var theme: ChatTheme { conv.theme(scheme) }
    private var settings: RoomSettings? { conv.settings }
    private var iAmAdmin: Bool { settings?.isAdmin == true }
    /// Admin actions show when we're an admin, or when we don't know who the admins are yet
    /// (Messenger tells us only when the group changes); Messenger refuses them if we aren't.
    private var canManage: Bool { iAmAdmin || settings?.adminsKnown != true }
    private var left: Bool { settings?.left == true }

    var body: some View {
        VStack(spacing: 0) {
            switch page {
            case .main: main
            case .customize: subpage("Dostosuj") { customize }
            case .themes: subpage("Motyw", back: .customize) { ThemePickerPage(conv: conv) }
            case .nicknames: subpage("Nicki") { NicknamesPage(conv: conv) }
            case .members: subpage("Członkowie") { members }
            case .media: subpage("Multimedia, linki i pliki") { MediaAndFilesPage(conv: conv, onOpenImage: onOpenImage, onJump: onJump) }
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
            if old == .media { app.scheduleMemoryRelief() }
        }
        .onChange(of: room.roomId) { page = .main }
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
        .sheet(isPresented: $addingMembers) { AddMembersSheet(conv: conv).seeThroughSheet() }
    }

    // MARK: - main page

    private var main: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if settings?.messageRequest == true || room.isRequest { requestCard }
                if left {
                    Text("Nie jesteś już członkiem tej grupy.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                if isGroup && !conv.members.isEmpty { membersCard }
                card("Multimedia, linki i pliki") {
                    MediaStrip(conv: conv, onOpenImage: onOpenImage, onJump: onJump)
                    row(icon: "photo.on.rectangle", "Zobacz multimedia, linki i pliki") { page = .media }
                }
                card("Działania") {
                    muteRow
                    if !isGroup {
                        row(icon: "person.2.fill", "Utwórz czat grupowy z: \(room.displayName)") { createGroup() }
                    }
                    row(icon: "envelope.badge.fill", "Oznacz jako nieprzeczytane") { app.markUnread(room.roomId) }
                    if let url = settings?.threadUrl.flatMap(URL.init(string:)) {
                        row(icon: "safari", "Otwórz w przeglądarce") { NSWorkspace.shared.open(url) }
                    }
                }
                card("Prywatność i wsparcie") { privacyRows }
            }
            // the last card ends as far from the bottom as the cards are from the sides
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .noScrollBar()
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Avatar(path: room.avatar, name: room.displayName, size: 84)
            Text(room.displayName).font(.title3.bold()).multilineTextAlignment(.center)
            if isGroup && settings?.canRename == true && !left {
                Menu {
                    Button("Zmień nazwę") { newName = room.name; renaming = true }
                    if settings?.canChangePhoto == true {
                        Button("Zmień zdjęcie…") { conv.chooseGroupPhoto() }
                    }
                } label: {
                    Text("Zmień nazwę lub obraz").font(.system(size: 12.5, weight: .medium))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .foregroundStyle(theme.accent)
                .fixedSize()
            }
            if settings?.encrypted == true {
                Label("Pełne szyfrowanie end-to-end", systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 14) {
                // groups add people from the members strip below, so no "Dodaj" up here
                if !isGroup, let url = settings?.profileUrl.flatMap(URL.init(string:)) {
                    circleButton("person.fill", "Profil") { NSWorkspace.shared.open(url) }
                }
                circleButton(room.isMuted ? "bell.slash.fill" : "bell.fill", room.isMuted ? "Wyciszony" : "Wycisz") {
                    app.setMuted(room.roomId, !room.isMuted)
                }
                circleButton("magnifyingglass", "Szukaj") { onSearch() }
                circleButton("paintpalette.fill", "Dostosuj") { page = .customize }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
    }

    private var requestCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isGroup ? "Zaproszono cię do tej rozmowy." : "\(room.displayName) chce do ciebie napisać.")
                .font(.system(size: 13.5, weight: .medium))
            Text("Dopóki nie zaakceptujesz prośby, nadawca nie zobaczy, że przeczytano wiadomości.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Usuń", role: .destructive) { app.deleteChat(room) }
                Spacer()
                Button("Akceptuj") { app.acceptRequest(room.roomId) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var sortedMembers: [Member] {
        conv.members.sorted { a, b in
            if a.isMe != b.isMe { return !a.isMe }
            if a.isAdmin != b.isAdmin { return a.isAdmin }
            return conv.displayName(a.userId, fallback: a.name) < conv.displayName(b.userId, fallback: b.name)
        }
    }

    private var membersCard: some View {
        card("\(conv.members.count) członków", trailing: AnyView(
            Button("Zobacz wszystko") { page = .members }
                .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(theme.accent)
        )) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    if !left {
                        Button { addingMembers = true } label: {
                            VStack(spacing: 5) {
                                Image(systemName: "plus").font(.system(size: 17, weight: .semibold))
                                    .frame(width: 44, height: 44)
                                    .background(Circle().fill(Color.secondary.opacity(0.16)))
                                Text("Dodaj").font(.caption2).lineLimit(1)
                            }
                            .frame(width: 52)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(sortedMembers.prefix(12)) { m in
                        VStack(spacing: 5) {
                            Avatar(path: m.avatar, name: m.name, size: 44)
                            Text(m.isMe ? String(localized: "Ty") : firstName(conv.displayName(m.userId, fallback: m.name)))
                                .font(.caption2).lineLimit(1)
                        }
                        .frame(width: 52)
                        .contentShape(Rectangle())
                        .onTapGesture { page = .members }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            }
        }
    }

    private func firstName(_ s: String) -> String { s.split(separator: " ").first.map(String.init) ?? s }

    @ViewBuilder private var muteRow: some View {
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
    }

    @ViewBuilder private var privacyRows: some View {
        if settings?.encrypted == true {
            HStack(alignment: .top, spacing: 12) {
                icon("lock.fill")
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pełne szyfrowanie end-to-end").font(.system(size: 14))
                    Text("Wiadomości i połączenia są zabezpieczone szyfrowaniem end-to-end.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        if isGroup {
            let others = sortedMembers.filter { !$0.isMe }
            if !others.isEmpty {
                Menu {
                    ForEach(others) { m in
                        let name = conv.displayName(m.userId, fallback: m.name)
                        Button(name) { app.setBlocked(room: room, userID: m.userId, name: name, true) }
                    }
                } label: {
                    rowLabel(leading: AnyView(icon("hand.raised.fill")), "Zablokuj członka grupy")
                }
                .menuStyle(.button)
                .buttonStyle(RowButtonStyle())
                .menuIndicator(.hidden)
            }
        } else if settings?.blocked == true {
            row(icon: "hand.raised.slash.fill", "Odblokuj") {
                app.setBlocked(room: room, userID: nil, name: room.displayName, false)
            }
        } else {
            row(icon: "hand.raised.fill", "Zablokuj") {
                app.setBlocked(room: room, userID: nil, name: room.displayName, true)
            }
        }
        if isGroup && !left {
            destructiveRow(icon: "rectangle.portrait.and.arrow.right", "Opuść czat") { app.leaveChat(room) }
        }
        destructiveRow(icon: "trash.fill", "Usuń czat") { app.deleteChat(room) }
    }

    private func createGroup() {
        if let uid = settings?.dmUserId ?? room.dmUserId {
            app.composePreset = [Person(id: uid, mxid: uid, name: room.displayName, avatar: room.avatar, roomId: room.roomId)]
        }
        app.composingNew = true
    }

    // MARK: - sub-pages

    @ViewBuilder private var customize: some View {
        ScrollView {
            VStack(spacing: 2) {
                row(leading: AnyView(ThemeIcon(theme: theme, iconURL: settings?.theme?.iconUrl, size: 26)), "Motyw") { page = .themes }
                row(leading: AnyView(Text(conv.quickEmoji).font(.system(size: 21)).frame(width: 26, height: 26)), "Szybka reakcja") {
                    showEmojiPicker = true
                }
                .popover(isPresented: $showEmojiPicker, arrowEdge: .leading) {
                    EmojiPickerView(mode: .insert) { e in
                        conv.setQuickEmoji(e)
                        showEmojiPicker = false
                    }
                }
                row(leading: AnyView(Text("Aa").font(.system(size: 17, weight: .bold)).frame(width: 26, height: 26)), "Nicki") { page = .nicknames }
                if isGroup && settings?.canRename == true && !left {
                    row(icon: "pencil", "Zmień nazwę czatu") { newName = room.name; renaming = true }
                    if settings?.canChangePhoto == true {
                        row(icon: "photo", "Zmień zdjęcie grupy") { conv.chooseGroupPhoto() }
                    }
                }
            }
            .padding(8)
            .noScrollBar()
        }
    }

    private var members: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                // "Wszyscy" / "Administratorzy", like the phone
                PillTabs(selection: $adminsOnly, items: [("Wszyscy", false), ("Administratorzy", true)])
                    .padding(.horizontal, 4).padding(.bottom, 4)
                Text(String(localized: "\(sortedMembers.count) użytkowników"))
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.bottom, 2)
                if !left && !adminsOnly {
                    // lined up with the people below: a round icon in the avatar's place, the label where names start
                    Button { addingMembers = true } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(Color.secondary.opacity(0.18)))
                            Text("Dodaj osoby").font(.system(size: 14, weight: .medium))
                            Spacer()
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(sortedMembers.filter { !adminsOnly || $0.isAdmin }) { m in memberRow(m) }
                if !canManage && !left {
                    Text("Tylko administratorzy mogą usuwać osoby i zmieniać ich uprawnienia.")
                        .font(.caption).foregroundStyle(.secondary).padding(10)
                }
            }
            .padding(8)
            .noScrollBar()
        }
    }

    private func memberRow(_ m: Member) -> some View {
        let name = conv.displayName(m.userId, fallback: m.name)
        return HStack(spacing: 10) {
            Avatar(path: m.avatar, name: m.name, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.isMe ? String(localized: "Ty") : name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                let sub = [conv.nickname(m.userId) != nil && !m.isMe ? m.name : nil, m.isAdmin ? "Administrator" : nil].compactMap { $0 }
                if !sub.isEmpty {
                    Text(sub.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Menu {
                if !left { Button("Zmień nick") { page = .nicknames } }
                if m.isMe {
                    if !left { Button("Opuść czat", role: .destructive) { app.leaveChat(room) } }
                } else {
                    if let url = Self.profileURL(m.userId) {
                        Button("Zobacz profil na Facebooku") { NSWorkspace.shared.open(url) }
                    }
                    if canManage && !left {
                        if m.isAdmin {
                            Button("Usuń uprawnienia administratora") { conv.setAdmin(m, false) }
                        } else {
                            Button("Nadaj uprawnienia administratora") { conv.setAdmin(m, true) }
                        }
                    }
                    Button("Wyślij wiadomość") {
                        let person = Person(id: Self.facebookID(m.userId) ?? m.userId, mxid: m.userId, name: m.name, avatar: m.avatar)
                        Task { try? await app.openDM(with: person) }
                    }
                    Divider()
                    Button("Zablokuj") { app.setBlocked(room: room, userID: m.userId, name: name, true) }
                    if canManage && !left {
                        Button("Usuń z grupy", role: .destructive) { conv.removeMember(m, name: name) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.secondary.opacity(0.16)))
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
    }

    /// "@fb_123:local" → "123"
    static func facebookID(_ userID: String) -> String? {
        guard userID.hasPrefix("@fb_"), let colon = userID.firstIndex(of: ":") else { return nil }
        return String(userID[userID.index(userID.startIndex, offsetBy: 4)..<colon])
    }

    static func profileURL(_ userID: String) -> URL? {
        facebookID(userID).flatMap { URL(string: "https://www.facebook.com/\($0)") }
    }

    // MARK: - building blocks

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15))
            .frame(width: 26, height: 26)
    }

    private func rowLabel(leading: AnyView, _ title: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            leading
            Text(title).font(.system(size: 14)).lineLimit(2)
            Spacer()
        }
        .contentShape(Rectangle())
    }

    private func row(icon name: String, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        row(leading: AnyView(icon(name)), title, action: action)
    }

    private func row(leading: AnyView, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { rowLabel(leading: leading, title) }
            .buttonStyle(RowButtonStyle())
    }

    private func destructiveRow(icon name: String, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        row(icon: name, title, action: action).foregroundStyle(.red)
    }

    /// A titled group of rows on a soft rounded background, like the phone app's.
    private func card<Content: View>(_ title: LocalizedStringKey, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if let trailing { trailing }
            }
            .padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        }
    }

    private func circleButton(_ icon: String, _ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.secondary.opacity(0.16)))
                Text(title).font(.caption2).lineLimit(1)
            }
            .frame(width: 54)
        }
        .buttonStyle(.plain)
    }

    private func subpage<Content: View>(_ title: LocalizedStringKey, back: Page = .main, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { page = back } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.secondary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            // a scroll view right below reaches up under the title bar and, as a later sibling, would take
            // the back button's clicks (the members page)
            .zIndex(1)
            Divider()
            content()
        }
    }
}

/// The newest few photos and videos of the chat, as a row of thumbnails.
struct MediaStrip: View {
    let conv: ConversationModel
    var onOpenImage: (String) -> Void
    var onJump: (String) -> Void
    @State private var items: [Message] = []

    var body: some View {
        VStack(spacing: 0) {
            if !items.isEmpty {
                HStack(spacing: 4) {
                    ForEach(items.prefix(4)) { m in
                        let isVideo = m.kind == "video"
                        Color.secondary.opacity(0.1)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay { RemoteImage(path: isVideo ? (m.media?.thumb ?? m.media?.url) : m.media?.url, maxPoint: 100) }
                            .overlay {
                                if isVideo { Image(systemName: "play.circle.fill").font(.system(size: 18)).foregroundStyle(.white).shadow(radius: 3) }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if isVideo { onJump(m.eventId) } else if let u = m.media?.url { onOpenImage(u) }
                            }
                    }
                    ForEach(0..<max(0, 4 - items.count), id: \.self) { _ in Color.clear.aspectRatio(1, contentMode: .fit) }
                }
                .padding(6)
            }
        }
        .task(id: conv.roomID) {
            let r = try? await Engine.shared.request("GET", conv.path + "/media", query: ["kind": "media"], as: MessagesListResponse.self)
            items = Array((r?.messages ?? []).filter { $0.media != nil }.prefix(4))
        }
    }
}

/// Photos and videos, or files, with a switch between them.
struct MediaAndFilesPage: View {
    let conv: ConversationModel
    var onOpenImage: (String) -> Void
    var onJump: (String) -> Void
    @State private var kind = "media"

    var body: some View {
        VStack(spacing: 0) {
            PillTabs(selection: $kind, items: [("Multimedia", "media"), ("Pliki", "files"), ("Linki", "links")])
                .padding(10)
            MediaPage(conv: conv, kind: kind, onOpenImage: onOpenImage, onJump: onJump).id(kind)
        }
    }
}

/// Two or three tabs in a grey capsule, the chosen one on a lighter pill (members, media pages).
struct PillTabs<T: Hashable>: View {
    @Binding var selection: T
    let items: [(LocalizedStringKey, T)]
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items.indices, id: \.self) { i in
                let (title, value) = items[i]
                Button { withAnimation(.snappy(duration: 0.22)) { selection = value } } label: {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background {
                            if selection == value {
                                Capsule().fill(Color.secondary.opacity(0.28)).matchedGeometryEffect(id: "pill", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }
}

/// A small grey capsule button that matches the panel's back button and tabs.
struct PillButtonStyle: ButtonStyle {
    /// Accent-filled with white text, for the confirming button of a pair.
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? AnyShapeStyle(Color.white) : AnyShapeStyle(.foreground))
            .padding(.horizontal, 12).frame(height: 26)
            .background(Capsule().fill(prominent ? Color.mxBlue.opacity(configuration.isPressed ? 0.75 : 1)
                                                 : Color.secondary.opacity(configuration.isPressed ? 0.3 : 0.18)))
            .contentShape(Capsule())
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
    /// The theme picked in the grid but not applied yet: the preview shows it until "Zastosuj".
    @State private var pending: ThemeInfo?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                preview
                confirmBar
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 14) {
                    ForEach(app.themes) { t in
                        let ct = ChatTheme(t, scheme: scheme)
                        let selected = (pending?.fbid ?? conv.settings?.themeFbid) == t.fbid
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                pending = t.fbid == conv.settings?.themeFbid ? nil : t
                            }
                        } label: {
                            VStack(spacing: 6) {
                                ThemeIcon(theme: ct, iconURL: t.iconUrl, size: 44)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2.5).padding(-5))
                                Text(loc(t.name)).font(.caption).lineLimit(1)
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
            .noScrollBar()
        }
        .onChange(of: conv.roomID) { pending = nil }
    }

    /// The theme the preview shows: the one picked, else the chat's own.
    private var shown: ChatTheme {
        pending.map { ChatTheme($0, scheme: scheme) } ?? conv.theme(scheme)
    }

    /// Two sample bubbles on the theme's wallpaper.
    private var preview: some View {
        let t = shown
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

    /// "Anuluj" / "Zastosuj" under the preview while a different theme is picked.
    @ViewBuilder private var confirmBar: some View {
        if let p = pending {
            HStack(spacing: 8) {
                Text(loc(p.name)).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Spacer()
                Button("Anuluj") { withAnimation(.easeOut(duration: 0.2)) { pending = nil } }
                    .buttonStyle(PillButtonStyle())
                Button("Zastosuj") {
                    conv.setTheme(p)
                    withAnimation(.easeOut(duration: 0.2)) { pending = nil }
                }
                .buttonStyle(PillButtonStyle(prominent: true))
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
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
                                Text(nick ?? (me ? String(localized: "Ty") : m.name)).font(.system(size: 14, weight: .medium))
                                Text(nick != nil ? (me ? String(localized: "Ty") : m.name) : String(localized: "Ustaw nick")).font(.caption).foregroundStyle(.secondary)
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
            .noScrollBar()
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
                  VStack(spacing: 0) {
                    if kind == "media" {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                            ForEach(items) { m in mediaCell(m) }
                        }
                        .padding(6)
                    } else if kind == "links" {
                        VStack(spacing: 2) {
                            ForEach(items) { m in linkRow(m) }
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
                  .noScrollBar()
                }
            }
        }
        .task {
            await fetchPage()
            loaded = true
            if items.count < 30 { await loadMore() }
        }
    }


    private var searchedUntil: String? {
        guard oldestTS > 0 else { return nil }
        let d = Date(timeIntervalSince1970: TimeInterval(oldestTS) / 1000)
        let f = DateFormatter()
        // a template, so the day and month come out in the app's language ("1 grudnia", "December 1")
        f.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? "dMMMM" : "dMMMMyyyy")
        return f.string(from: d)
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: 8) {
            if reachedStart {
                Text(!items.isEmpty ? "To już wszystko"
                     : kind == "media" ? "Brak zdjęć i filmów w tym czacie"
                     : kind == "links" ? "Brak linków w tym czacie" : "Brak plików w tym czacie")
                    .font(.caption).foregroundStyle(.secondary)
            } else if loading {
                ProgressView().controlSize(.small)
                Text("Wczytywanie starszych…").font(.caption).foregroundStyle(.secondary)
            } else if paused {
                Text(kind == "media"
                     ? (items.isEmpty ? "Nie znaleziono zdjęć i filmów" : "Nie znaleziono więcej zdjęć i filmów")
                     : kind == "links"
                     ? (items.isEmpty ? "Nie znaleziono linków" : "Nie znaleziono więcej linków")
                     : (items.isEmpty ? "Nie znaleziono plików" : "Nie znaleziono więcej plików"))
                    .font(.caption).foregroundStyle(.secondary)
                Button("Szukaj dalej") { paused = false; Task { await loadMore() } }
                    .buttonStyle(PillButtonStyle())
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
                    Text(media.name ?? (m.body.isEmpty ? String(localized: "Plik") : m.body)).font(.system(size: 13, weight: .medium)).lineLimit(1)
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

    /// A shared link: its preview picture, title and address, like the phone's "Linki" tab.
    @ViewBuilder private func linkRow(_ m: Message) -> some View {
        let preview = m.links?.first
        if let url = preview.flatMap({ URL(string: $0.url) }) ?? Linkifier.firstURL(m.body) {
            Button { NSWorkspace.shared.open(url) } label: {
                HStack(spacing: 10) {
                    Group {
                        if let img = preview?.image, !img.isEmpty {
                            RemoteImage(path: img, maxPoint: 80)
                        } else {
                            Image(systemName: "link").font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .background(Color.secondary.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preview?.title.flatMap { $0.isEmpty ? nil : $0 } ?? url.absoluteString)
                            .font(.system(size: 13, weight: .medium)).lineLimit(2)
                        Text([url.host ?? "", TimeFormat.separator(m.date)].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .contextMenu {
                Button("Pokaż w czacie") { onJump(m.eventId) }
                Button("Kopiuj link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
        }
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
