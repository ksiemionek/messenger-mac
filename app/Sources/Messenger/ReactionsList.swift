import SwiftUI

/// Who reacted to a message, like the "Reakcje" sheet on the phone: everyone with their emoji,
/// tabs per emoji at the bottom, and a click on your own reaction removes it.
struct ReactionsListView: View {
    let reactions: [Reaction]
    /// you, from the login: the engine may not have your own photo among the chat's people
    var me: StatusUser? = nil
    let onRemove: (String) -> Void
    let onClose: () -> Void
    @State private var filter: String?

    private struct Entry: Identifiable {
        let user: ReactionUser
        let key: String
        var id: String { user.id + "|" + key }
    }

    private var entries: [Entry] { entries(for: filter) }

    private func entries(for filter: String?) -> [Entry] {
        var out: [Entry] = []
        for r in reactions where filter == nil || r.key == filter {
            if let users = r.users, !users.isEmpty {
                out += users.map { Entry(user: $0, key: r.key) }
            } else {
                // an engine without the users list: names only
                out += r.senders.enumerated().map { i, name in
                    Entry(user: ReactionUser(id: "\(r.key)#\(i)", name: name, avatar: "", mine: r.mine && i == 0), key: r.key)
                }
            }
        }
        // your own reaction first, like on the phone
        return out.filter(\.user.mine) + out.filter { !$0.user.mine }
    }

    private var total: Int { reactions.reduce(0) { $0 + $1.count } }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Reakcje").font(.system(size: 14, weight: .semibold))
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.secondary.opacity(0.2)))
                    }
                    .buttonStyle(.plain)
                    .help("Zamknij")
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(entries) { e in row(e) }
                }
                .padding(.horizontal, 6)
            }
            // sized for everyone, so switching tabs doesn't make the panel jump
            .frame(height: min(CGFloat(entries(for: nil).count) * 50 + 4, 300), alignment: .top)

            if reactions.count > 1 || total > 1 {
                HStack(spacing: 6) {
                    tab(nil) { Text("WSZYSTKIE").font(.system(size: 11, weight: .bold)) }
                    ForEach(reactions, id: \.key) { r in
                        tab(r.key) {
                            HStack(spacing: 3) {
                                Text(r.key).font(.system(size: 14))
                                Text("\(r.count)").font(.system(size: 12, weight: .medium))
                            }
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12)
            } else {
                Color.clear.frame(height: 8)
            }
        }
        .frame(width: 300)
    }

    @ViewBuilder private func row(_ e: Entry) -> some View {
        if e.user.mine {
            Button { onRemove(e.key) } label: { rowLabel(e) }
                .buttonStyle(RowButtonStyle())
                .help("Usuń reakcję")
        } else {
            rowLabel(e).padding(.horizontal, 10).padding(.vertical, 8)
        }
    }

    private func rowLabel(_ e: Entry) -> some View {
        HStack(spacing: 10) {
            let name = e.user.mine ? (me?.name ?? e.user.name) : e.user.name
            let avatar = e.user.mine && e.user.avatar.isEmpty ? (me?.avatar ?? "") : e.user.avatar
            Avatar(path: avatar, name: name, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                if e.user.mine {
                    Text("Kliknij, aby usunąć").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(e.key).font(.system(size: 20))
        }
        .contentShape(Rectangle())
    }

    private func tab<L: View>(_ key: String?, @ViewBuilder label: () -> L) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { filter = key } } label: {
            label()
                .padding(.horizontal, 10).frame(height: 26)
                .background(Capsule().fill(filter == key ? Color.secondary.opacity(0.25) : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
