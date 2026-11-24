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
