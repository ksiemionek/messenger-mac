import SwiftUI

/// The composer's smiley panel, like on the phone: emoji, stickers and GIFs in tabs.
struct ComposerPicker: View {
    enum Tab: String, CaseIterable { case emoji = "Emoji", stickers = "Naklejki", gifs = "GIF" }
    let conv: ConversationModel
    let onEmoji: (String) -> Void
    let onSent: () -> Void
    @State private var tab: Tab = .emoji

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)

            switch tab {
            case .emoji:
                EmojiPickerView(mode: .insert, onPick: onEmoji)
            case .stickers:
                MediaGrid(kind: .sticker, conv: conv, onSent: onSent)
            case .gifs:
                MediaGrid(kind: .gif, conv: conv, onSent: onSent)
            }
        }
        .frame(width: 360)
    }
}

struct RecentMedia: Decodable, Hashable, Identifiable {
    var eventId: String
    var url: String
    var mime: String?
    var thumb: String?
    var width: Int?
    var height: Int?
    var id: String { eventId }
}

private struct RecentMediaResponse: Decodable { var items: [RecentMedia] }

/// A GIF or sticker from GIPHY.
struct GiphyItem: Hashable, Identifiable {
    var id: String
    var preview: URL
    var full: URL
}

enum Giphy {
    static func search(_ q: String, stickers: Bool, key: String) async throws -> [GiphyItem] {
        let kind = stickers ? "stickers" : "gifs"
        var c = URLComponents(string: "https://api.giphy.com/v1/\(kind)/\(q.isEmpty ? "trending" : "search")")!
        c.queryItems = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "limit", value: "36"),
                        URLQueryItem(name: "rating", value: "pg-13")]
        if !q.isEmpty {
            c.queryItems! += [URLQueryItem(name: "q", value: q), URLQueryItem(name: "lang", value: "pl")]
        }
        let (data, resp) = try await URLSession.shared.data(from: c.url!)
        if let http = resp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw NSError(domain: "Giphy", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: String(localized: "GIPHY nie przyjął klucza API. Sprawdź go w Ustawieniach.")])
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = obj?["data"] as? [[String: Any]] ?? []
        return items.compactMap { d in
            guard let id = d["id"] as? String, let images = d["images"] as? [String: Any] else { return nil }
            func url(_ k: String) -> URL? { ((images[k] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:)) }
            guard let preview = url("fixed_width_small") ?? url("fixed_width"),
                  let full = url("downsized") ?? url("original") else { return nil }
            return GiphyItem(id: id, preview: preview, full: full)
        }
    }

    /// Downloads the GIF to a temporary file, ready to upload.
    static func download(_ item: GiphyItem) async throws -> URL {
        let (data, _) = try await URLSession.shared.data(from: item.full)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("messenger-gif", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("giphy-\(item.id).gif")
        try data.write(to: url)
        return url
    }
}

/// Stickers or GIFs seen in your chats, plus a GIPHY search when there's an API key.
struct MediaGrid: View {
    enum Kind { case sticker, gif }
    let kind: Kind
    let conv: ConversationModel
    let onSent: () -> Void

    @AppStorage(PrefKey.giphyKey) private var giphyKey = ""
    @State private var recent: [RecentMedia] = []
    @State private var giphy: [GiphyItem] = []
    @State private var query = ""
    @State private var loading = false
    @State private var error: String?
    @State private var sendingID: String?
    @State private var keyDraft = ""

    private var hasKey: Bool { !giphyKey.trimmingCharacters(in: .whitespaces).isEmpty }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    var body: some View {
        VStack(spacing: 0) {
            if hasKey {
                SearchCapsule(text: $query, prompt: kind == .gif ? "Szukaj GIF-ów" : "Szukaj naklejek")
                    .padding(.horizontal, 12).padding(.bottom, 6)
            } else {
                keySetup.padding(.horizontal, 12).padding(.bottom, 8)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    if hasKey {
                        if !giphy.isEmpty {
                            LazyVGrid(columns: columns, spacing: 6) {
                                ForEach(giphy) { item in cell(id: item.id) { AnimatedImage(url: item.preview) } action: { sendGiphy(item) } }
                            }
                            Text("Z GIPHY").font(.system(size: 10)).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
                        } else if loading {
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 20)
                        }
                    }
                    if query.isEmpty {
                        if !recent.isEmpty {
                            Text(kind == .gif ? "Z twoich czatów" : "Ostatnie naklejki")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            LazyVGrid(columns: columns, spacing: 6) {
                                ForEach(recent) { item in cell(id: item.eventId) { recentImage(item) } action: { sendRecent(item) } }
                            }
                        } else if !hasKey && !loading {
                            Text(kind == .gif ? "Tu pojawią się też GIF-y z twoich czatów." : "Tu pojawią się też naklejki z twoich czatów.")
                                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity).padding(.top, 30).padding(.horizontal, 10)
                        }
                    }
                }
                .padding(10)
            }
        }
        .frame(height: 400)
        .task { await loadRecent() }
        .task(id: query + giphyKey) { await searchGiphy() }
    }

    /// Searching needs a (free) GIPHY API key; it can be pasted right here.
    private var keySetup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Wyszukiwarka korzysta z GIPHY i potrzebuje darmowego klucza API. Załóż go na developers.giphy.com (Create an App → API) i wklej poniżej – wystarczy raz.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                TextField("Klucz API GIPHY", text: $keyDraft).textFieldStyle(.roundedBorder)
                    .onSubmit { giphyKey = keyDraft.trimmingCharacters(in: .whitespaces) }
                Button("Zapisz") { giphyKey = keyDraft.trimmingCharacters(in: .whitespaces) }
                    .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                Link(destination: URL(string: "https://developers.giphy.com/dashboard/")!) {
                    Image(systemName: "arrow.up.right.square")
                }
                .help("Otwórz developers.giphy.com")
            }
        }
    }

    private func cell<C: View>(id: String, @ViewBuilder content: () -> C, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            content()
                .frame(height: 96).frame(maxWidth: .infinity)
                .background(kind == .gif ? Color.secondary.opacity(0.1) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay { if sendingID == id { ProgressView().controlSize(.small) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sendingID != nil)
    }

    @ViewBuilder private func recentImage(_ item: RecentMedia) -> some View {
        if item.mime == "image/gif", let url = Engine.shared.mediaURL(item.url) {
            AnimatedImage(url: url)
        } else if let mime = item.mime, mime.hasPrefix("video/") {
            RemoteImage(path: item.thumb, contentMode: .fit, maxPoint: 200)
        } else {
            RemoteImage(path: item.url, contentMode: .fit, maxPoint: 200)
        }
    }

    private func loadRecent() async {
        let k = kind == .gif ? "gif" : "sticker"
        if let r = try? await Engine.shared.request("GET", "/api/stickers", query: ["kind": k], as: RecentMediaResponse.self) {
            recent = r.items
        }
    }

    private func searchGiphy() async {
        guard hasKey else { giphy = []; return }
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
        guard !Task.isCancelled else { return }
        loading = true
        defer { loading = false }
        do {
            let items = try await Giphy.search(q, stickers: kind == .sticker, key: giphyKey.trimmingCharacters(in: .whitespaces))
            if !Task.isCancelled { giphy = items; error = nil }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func sendRecent(_ item: RecentMedia) {
        conv.sendAgain(eventID: item.eventId)
        onSent()
    }

    private func sendGiphy(_ item: GiphyItem) {
        sendingID = item.id
        Task {
            do {
                let file = try await Giphy.download(item)
                conv.sendFiles([file])
                onSent()
            } catch {
                self.error = error.localizedDescription
            }
            sendingID = nil
        }
    }
}

/// The GIF button's panel: GIF search and the GIFs from your chats.
struct GifPanel: View {
    let conv: ConversationModel
    let onSent: () -> Void
    var body: some View {
        MediaGrid(kind: .gif, conv: conv, onSent: onSent)
            .padding(.top, 10)
            .frame(width: 360)
    }
}
