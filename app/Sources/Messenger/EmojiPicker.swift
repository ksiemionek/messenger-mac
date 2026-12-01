import SwiftUI

struct EmojiItem: Hashable {
    let emoji: String
    let name: String
}

struct EmojiGroup: Identifiable {
    let id: String
    let title: String
    let icon: String
    var items: [EmojiItem]
}

@MainActor
final class EmojiCatalog {
    static let shared = EmojiCatalog()
    let groups: [EmojiGroup]

    private static let meta: [String: (String, String)] = [
        "Smileys & Emotion": ("Buźki i emocje", "face.smiling"),
        "People & Body": ("Ludzie", "hand.wave"),
        "Animals & Nature": ("Zwierzęta i natura", "leaf"),
        "Food & Drink": ("Jedzenie i picie", "fork.knife"),
        "Travel & Places": ("Podróże i miejsca", "car"),
        "Activities": ("Aktywności", "soccerball"),
        "Objects": ("Przedmioty", "lightbulb"),
        "Symbols": ("Symbole", "heart"),
        "Flags": ("Flagi", "flag"),
    ]

    init() {
        var groups: [EmojiGroup] = []
        if let url = Bundle.main.url(forResource: "emoji", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                if line.hasPrefix("@") {
                    let key = String(line.dropFirst())
                    let (title, icon) = Self.meta[key] ?? (key, "circle")
                    groups.append(EmojiGroup(id: key, title: title, icon: icon, items: []))
                } else if !groups.isEmpty {
                    let parts = line.split(separator: "\t", maxSplits: 1)
                    if let e = parts.first {
                        groups[groups.count - 1].items.append(EmojiItem(emoji: String(e), name: parts.count > 1 ? String(parts[1]) : ""))
                    }
                }
            }
        }
        if groups.isEmpty {
            groups = [EmojiGroup(id: "basic", title: "Emoji", icon: "face.smiling",
                                 items: (Prefs.defaultQuickReactions + ["😂", "🥰", "😍", "🔥", "🙏", "👏", "🎉", "😭"]).map { EmojiItem(emoji: $0, name: "") })]
        }
        self.groups = groups
    }

    func search(_ q: String) -> [EmojiItem] {
        let q = q.lowercased()
        return groups.flatMap(\.items).filter { $0.name.contains(q) || $0.emoji == q }
    }
}

private extension View {
    /// see-through blurred background (like the chat info panel), no border, when the picker floats
    /// on its own; a little room is left for the panel's shadow
    @ViewBuilder func chrome(_ on: Bool, cornerRadius: CGFloat) -> some View {
        if on {
            self.background(PanelBlur(cornerRadius: cornerRadius)).padding(1)
        } else {
            self
        }
    }
}

/// A floating panel is its own window, so a SwiftUI material would have nothing to blur;
/// this blurs what is behind the window (the chat), rounded with a mask.
struct PanelBlur: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        v.maskImage = mask
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {}

    private var mask: NSImage {
        let r = cornerRadius, side = r * 2 + 1
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }
}

extension View {
    /// A sheet that shows the chat blurred through it, like the floating panels, instead of a solid fill.
    func seeThroughSheet() -> some View {
        presentationBackground { PanelBlur(cornerRadius: 0) }
    }
}

/// Messenger-style emoji panel: quick reactions on top (in reaction mode), categories, search, recents.
struct EmojiPickerView: View {
    enum Mode { case reaction, insert }
    let mode: Mode
    var current: String? = nil
    /// shown in a chrome-less panel, so it draws its own blurred background
    var floating = false
    let onPick: (String) -> Void

    @AppStorage(PrefKey.quickReactions) private var quickRaw = Prefs.defaultQuickReactions.joined(separator: "|")
    @AppStorage(PrefKey.recentEmoji) private var recentRaw = ""
    @State private var search = ""
    @State private var editingQuick = false
    @State private var editingSlot: Int?
    @State private var hovered: EmojiItem?
    /// reaction mode starts with just the quick reactions; "+" expands to the full picker
    @State private var expanded = false
    /// flips right after the bar is shown, so its emoji pop in one after another
    @State private var appeared = false

    private let columns = Array(repeating: GridItem(.fixed(36), spacing: 2), count: 9)
    private var catalog: EmojiCatalog { .shared }

    var body: some View {
        if mode == .reaction && !expanded {
            quickRow.fixedSize()
                .chrome(floating, cornerRadius: 28)
                .onAppear { DispatchQueue.main.async { appeared = true } }
        } else {
            fullPicker
                .chrome(floating, cornerRadius: 22)
        }
    }

    private var fullPicker: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if mode == .reaction { quickRow; Divider() }
                searchField
                if search.isEmpty { categoryRow(proxy) }
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !search.isEmpty {
                            section(id: "search", title: "Wyniki", items: catalog.search(search))
                        } else {
                            let recent = Prefs.split(recentRaw).map { EmojiItem(emoji: $0, name: "") }
                            if !recent.isEmpty { section(id: "recent", title: "Ostatnio używane", items: recent) }
                            ForEach(catalog.groups) { g in section(id: g.id, title: g.title, items: g.items) }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                footer
            }
        }
        .frame(width: 360, height: mode == .reaction ? 450 : 400)
    }

    // MARK: parts

    private var quickRow: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(Array(Prefs.split(quickRaw).enumerated()), id: \.offset) { i, e in
                    Button {
                        if editingQuick { editingSlot = i } else { pick(e) }
                    } label: {
                        Text(e).font(.system(size: 28))
                            // the emoji glyph sits half a point left of its text box
                            .offset(x: 0.5)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(slotBackground(i, e)))
                            // my current reaction gets a small dot underneath, like in the phone app
                            .overlay(alignment: .bottom) {
                                Circle().fill(Color.secondary).frame(width: 4, height: 4)
                                    // inside the emoji's own box, so the bar stays even top and bottom
                                    .offset(y: -1)
                                    .opacity(!editingQuick && e == current ? 1 : 0)
                            }
                            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: editingQuick && editingSlot == i ? 2 : 0))
                            .popIn(appeared || expanded, index: i)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                if expanded {
                    Button {
                        editingQuick.toggle()
                        editingSlot = editingQuick ? 0 : nil
                    } label: {
                        Image(systemName: editingQuick ? "checkmark.circle.fill" : "pencil.circle")
                            .font(.system(size: 20))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(editingQuick ? Color.accentColor : .secondary)
                    .help(editingQuick ? "Gotowe" : "Dostosuj szybkie reakcje")
                } else {
                    Button { expanded = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(Color.secondary.opacity(0.22)))
                            .contentShape(Circle())
                            .popIn(appeared, index: Prefs.split(quickRaw).count)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Więcej emoji")
                }
            }
            if editingQuick {
                Text("Wybierz miejsce u góry, a potem emoji z listy poniżej")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        // the + circle (36 pt in a 56 pt bar) sits 10 pt from the top, bottom and right edge alike
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func slotBackground(_ i: Int, _ e: String) -> Color {
        if editingQuick { return editingSlot == i ? Color.accentColor.opacity(0.15) : .clear }
        return .clear
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Szukaj emoji (po angielsku)", text: $search).textFieldStyle(.plain)
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
    }

    private func categoryRow(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 0) {
            if !recentRaw.isEmpty { catButton("clock", "recent", proxy) }
            ForEach(catalog.groups) { g in catButton(g.icon, g.id, proxy) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .padding(.horizontal, 6)
    }

    private func catButton(_ icon: String, _ id: String, _ proxy: ScrollViewProxy) -> some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .top) } } label: {
            Image(systemName: icon).font(.system(size: 14)).frame(maxWidth: .infinity, minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private func section(id: String, title: String, items: [EmojiItem]) -> some View {
        Section {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 2) {
                ForEach(items, id: \.self) { item in
                    EmojiCell(item: item, hovered: $hovered) { pick(item.emoji) }
                }
            }
            .padding(.bottom, 6)
        } header: {
            Text(LocalizedStringKey(title))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
                .id(id)
        }
    }

    private var footer: some View {
        HStack {
            Text(hovered.map { "\($0.emoji)  \($0.name)" } ?? " ")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
    }

    private func pick(_ e: String) {
        if editingQuick, let slot = editingSlot {
            var l = Prefs.split(quickRaw)
            if slot < l.count { l[slot] = e }
            quickRaw = l.joined(separator: "|")
            editingSlot = slot + 1 < l.count ? slot + 1 : nil
            if editingSlot == nil { editingQuick = false }
            return
        }
        Prefs.addRecent(e)
        onPick(e)
    }
}

private struct EmojiCell: View {
    let item: EmojiItem
    @Binding var hovered: EmojiItem?
    let action: () -> Void
    @State private var isHover = false

    var body: some View {
        Button(action: action) {
            Text(item.emoji)
                .font(.system(size: 25))
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 7).fill(isHover ? Color.secondary.opacity(0.18) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { h in
            isHover = h
            if h { hovered = item }
        }
    }
}


private extension View {
    /// The reaction bar's entrance, like the phone app's: each emoji springs up from small, a beat after
    /// the one before it.
    func popIn(_ shown: Bool, index: Int) -> some View {
        scaleEffect(shown ? 1 : 0.2)
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 12)
            .animation(.spring(response: 0.34, dampingFraction: 0.58).delay(Double(index) * 0.03), value: shown)
    }
}
