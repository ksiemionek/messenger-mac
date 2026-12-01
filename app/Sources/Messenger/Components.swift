import SwiftUI
import AppKit
import AVKit

// MARK: - image cache

@MainActor
final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, NSImage>()
    private var inflight: [NSString: Task<NSImage?, Never>] = [:]

    /// Cost is the real decoded size in bytes, so this is an actual memory cap.
    init() { cache.totalCostLimit = 100 << 20 }

    func removeAll() { cache.removeAllObjects() }

    /// Pixel size needed to show an image at `points`, rounded up so nearby sizes share one cached copy.
    private static func pixels(for points: CGFloat?) -> Int? {
        guard let points, points > 0 else { return nil }
        let px = Int((points * (NSScreen.main?.backingScaleFactor ?? 2)).rounded(.up))
        return (px + 127) / 128 * 128
    }

    private static func key(_ url: URL, _ px: Int?) -> NSString { "\(url.absoluteString)#\(px ?? 0)" as NSString }

    /// `maxPoint`: longest side it will be displayed at; nil keeps full resolution (viewer, GIFs).
    func cached(_ url: URL, maxPoint: CGFloat? = nil) -> NSImage? {
        cache.object(forKey: Self.key(url, Self.pixels(for: maxPoint)))
    }

    func load(_ url: URL, maxPoint: CGFloat? = nil) async -> NSImage? {
        let px = Self.pixels(for: maxPoint)
        let key = Self.key(url, px)
        if let img = cache.object(forKey: key) { return img }
        if let t = inflight[key] { return await t.value }
        let t = Task<NSImage?, Never> {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            // decode (and shrink) off the main thread
            guard let decoded = await Task.detached(priority: .userInitiated, operation: { Self.decode(data, maxPixel: px) }).value else { return nil }
            self.cache.setObject(decoded.image, forKey: key, cost: decoded.cost)
            return decoded.image
        }
        inflight[key] = t
        let img = await t.value
        inflight[key] = nil
        return img
    }

    private struct Decoded: @unchecked Sendable {
        let image: NSImage
        let cost: Int
    }

    private nonisolated static func decode(_ data: Data, maxPixel: Int?) -> Decoded? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if let maxPixel {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return Decoded(image: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)),
                               cost: cg.bytesPerRow * cg.height)
            }
        }
        guard let img = NSImage(data: data) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? Int(img.size.width)
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? Int(img.size.height)
        let frames = min(max(CGImageSourceGetCount(src), 1), 60)
        return Decoded(image: img, cost: w * h * 4 * frames)
    }
}

struct RemoteImage: View {
    let path: String?
    var contentMode: ContentMode = .fill
    /// longest side the image is shown at, in points; nil = full resolution
    var maxPoint: CGFloat? = nil
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Color.secondary.opacity(0.12))
            }
        }
        .task(id: path) {
            guard let url = Engine.shared.mediaURL(path) else { image = nil; return }
            if let c = ImageCache.shared.cached(url, maxPoint: maxPoint) { image = c; return }
            image = await ImageCache.shared.load(url, maxPoint: maxPoint)
        }
    }
}

// MARK: - avatar

struct Avatar: View {
    let path: String?
    let name: String
    var size: CGFloat = 40

    private var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        let s = parts.compactMap { $0.first }.map(String.init).joined()
        return s.isEmpty ? "?" : s.uppercased()
    }

    private var color: Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .red]
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return palette[h % palette.count]
    }

    @State private var image: NSImage?

    var body: some View {
        // The coloured initials circle is drawn only while there is no photo: with both layered,
        // the backdrop shows as a thin coloured ring at the photo's anti-aliased edge.
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(color.gradient)
                Text(initials)
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: path) {
            guard let path, !path.isEmpty, let url = Engine.shared.mediaURL(path) else { image = nil; return }
            if let c = ImageCache.shared.cached(url, maxPoint: size) { image = c; return }
            image = await ImageCache.shared.load(url, maxPoint: size)
        }
    }
}

// MARK: - colors

extension Color {
    static let mxBlue = Color(red: 0.0, green: 0.52, blue: 1.0)
    static let mxPurple = Color(red: 0.54, green: 0.27, blue: 1.0)
    static let mxIncomingLight = Color(red: 0.94, green: 0.94, blue: 0.95)
    static let mxIncomingDark = Color(red: 0.20, green: 0.20, blue: 0.22)
}

struct OutgoingGradient: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        LinearGradient(colors: [.mxBlue, .mxPurple], startPoint: .bottomLeading, endPoint: .topTrailing)
    }
}

// MARK: - video

struct LoopingVideo: NSViewRepresentable {
    let url: URL
    var muted = true
    var controls = false

    final class Coordinator { var looper: AVPlayerLooper? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = controls ? .floating : .none
        view.videoGravity = .resizeAspect
        let item = AVPlayerItem(url: url)
        let player = AVQueuePlayer()
        player.isMuted = muted
        context.coordinator.looper = AVPlayerLooper(player: player, templateItem: item)
        view.player = player
        player.play()
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        nsView.player?.pause()
        coordinator.looper = nil
    }
}

struct VideoPlayerView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = AVPlayer(url: url)
        return view
    }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) { nsView.player?.pause() }
}

// MARK: - audio (voice messages)

@MainActor
@Observable
final class AudioPlayback {
    static let shared = AudioPlayback()
    var playingURL: URL?
    var progress: Double = 0
    private var player: AVPlayer?
    private var observer: Any?

    func toggle(_ url: URL) {
        if playingURL == url { stop(); return }
        stop()
        let p = AVPlayer(url: url)
        player = p
        playingURL = url
        observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let d = self.player?.currentItem?.duration.seconds, d.isFinite, d > 0 else { return }
                self.progress = t.seconds / d
                if t.seconds >= d - 0.05 { self.stop() }
            }
        }
        p.play()
    }

    func stop() {
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player?.pause()
        player = nil
        playingURL = nil
        progress = 0
    }
}

// MARK: - typing dots

struct TypingDots: View {
    @State private var phase = 0.0
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 7, height: 7)
                        .opacity(0.35 + 0.65 * max(0, sin(t * 6 - Double(i) * 0.8)))
                }
            }
        }
    }
}

// MARK: - time formatting

enum TimeFormat {
    static func short(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if let days = cal.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        if cal.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func separator(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return time }
        if cal.isDateInYesterday(date) { return String(localized: "Wczoraj, \(time)") }
        if let days = cal.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide)) + ", " + time
        }
        return date.formatted(.dateTime.day().month(.wide).year()) + ", " + time
    }
}
