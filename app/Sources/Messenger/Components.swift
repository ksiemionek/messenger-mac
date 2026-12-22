import SwiftUI
import AppKit
import AVKit
import AVFoundation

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
        // a looping GIF in the chat isn't something to pause from the keyboard or AirPods: left to its
        // default, the view announces itself as what's playing and takes play/pause from YouTube and the like
        view.updatesNowPlayingInfoCenter = false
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

/// A video in a message bubble, with Messenger-phone-style controls of our own: the length in a corner,
/// a big play button in the middle while paused (and while the pointer is over a playing video), and on
/// hover a capsule along the bottom with the time, a seek bar and a volume button whose slider slides out.
struct VideoPlayerView: View {
    let url: URL
    var durationMs: Int?
    @State private var model: VideoModel?
    @State private var hovering = false

    var body: some View {
        ZStack {
            if let model {
                // the controls stay up until the pointer leaves the video
                PlayerSurface(player: model.player) { h in
                    withAnimation(.easeOut(duration: h ? 0.15 : 0.2)) { hovering = h }
                }
                VideoControls(model: model, hovering: hovering, durationMs: durationMs)
            } else {
                Color.black
            }
        }
        .contentShape(Rectangle())
        .onAppear { if model == nil { model = VideoModel(url: url) } }
        .onDisappear { model?.player.pause() }
    }
}

/// The player's state for the controls: playing, the time (updated a few times a second), the length.
@MainActor
@Observable
final class VideoModel {
    let player: AVPlayer
    var playing = false
    var time: Double = 0
    var duration: Double = 0
    var volume: Float = 1 { didSet { player.volume = volume; player.isMuted = volume == 0 } }
    var scrubbing = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    init(url: URL) {
        player = AVPlayer(url: url)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.scrubbing { self.time = t.seconds.isFinite ? t.seconds : 0 }
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
                self.playing = self.player.rate != 0
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // back to the start, ready to play again, like the phone app
                self?.player.seek(to: .zero)
                self?.playing = false
                self?.time = 0
            }
        }
    }

    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func toggle() {
        if player.rate != 0 { player.pause(); playing = false } else { player.play(); playing = true }
    }

    func seek(to fraction: Double) {
        guard duration > 0 else { return }
        time = min(max(fraction, 0), 1) * duration
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let onHover: (Bool) -> Void
    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.player = player
        return view
    }
    func updateNSView(_ nsView: Surface, context: Context) { nsView.onHover = onHover }

    /// Just the picture: a bare player layer rather than AVPlayerView, which keeps tracking areas and a
    /// cursor of its own that fight the hover. Takes no clicks; the controls over it do.
    /// Tells whether the pointer is over the video with a tracking area of its own spanning the whole
    /// frame: unlike SwiftUI's hover, it doesn't count moving onto the controls above as leaving, so the
    /// controls go away only once the pointer is off the video.
    final class Surface: NSView {
        let playerLayer = AVPlayerLayer()
        var onHover: (Bool) -> Void = { _ in }
        private var inside = false
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
            // the list scrolled the video under (or away from) a pointer that stayed put
            DispatchQueue.main.async { [weak self] in self?.check() }
        }
        override func mouseEntered(with event: NSEvent) { set(true) }
        override func mouseMoved(with event: NSEvent) { set(true) }
        override func mouseExited(with event: NSEvent) { check() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { set(false) } }

        private func check() {
            guard let window else { return set(false) }
            set(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
        }
        private func set(_ on: Bool) {
            guard on != inside else { return }
            inside = on
            onHover(on)
        }
    }
}

private struct VideoControls: View {
    @Bindable var model: VideoModel
    let hovering: Bool
    let durationMs: Int?
    @State private var volumeOpen = false

    private static let shade = Color.black.opacity(0.55)

    var body: some View {
        let length = model.duration > 0 ? model.duration : Double(durationMs ?? 0) / 1000
        ZStack {
            if length > 0 {
                // counts down while the clip plays, like a phone's player
                Text(Self.format(max(length - model.time, 0).rounded(.up)))
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Self.shade))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(8)
                    .allowsHitTesting(false)
            }
            if !model.playing || hovering {
                Button { model.toggle() } label: {
                    Image(systemName: model.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.white)
                        .offset(x: model.playing ? 0 : 2)
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(Self.shade))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
            if hovering {
                bar(length: length)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(8)
                    .transition(.opacity)
            }
        }
    }

    private func bar(length: Double) -> some View {
        HStack(spacing: 8) {
            Text(Self.format(model.time)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.9))
            SeekBar(fraction: length > 0 ? model.time / length : 0, onScrub: { f, done in
                model.scrubbing = !done
                model.seek(to: f)
            })
            HStack(spacing: 6) {
                if volumeOpen {
                    SeekBar(fraction: Double(model.volume), onScrub: { f, _ in model.volume = Float(min(max(f, 0), 1)) })
                        .frame(width: 44)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                Button { model.volume = model.volume == 0 ? 1 : 0 } label: {
                    Image(systemName: model.volume == 0 ? "speaker.slash.fill" : model.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onHover { h in withAnimation(.easeOut(duration: 0.18)) { volumeOpen = h } }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Capsule().fill(Self.shade))
    }

    static func format(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// A thin white track with a round knob; click or drag anywhere along it.
private struct SeekBar: View {
    let fraction: Double
    let onScrub: (Double, Bool) -> Void

    var body: some View {
        GeometryReader { g in
            let f = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                Capsule().fill(.white).frame(width: g.size.width * f, height: 4)
                Circle().fill(.white).frame(width: 10, height: 10).offset(x: g.size.width * f - 5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onScrub($0.location.x / max(g.size.width, 1), false) }
                .onEnded { onScrub($0.location.x / max(g.size.width, 1), true) })
        }
        .frame(height: 18)
    }
}

// MARK: - audio (voice messages)

@MainActor
@Observable
final class AudioPlayback {
    static let shared = AudioPlayback()
    /// the voice message playing or paused part-way; nil when none
    var playingURL: URL?
    var isPlaying = false
    var progress: Double = 0
    var elapsed: Double = 0
    /// 1, 1.5 or 2, like the phone app; kept for the next message
    var rate: Float = 1
    /// length of the message in `playingURL`, once known from the file itself
    var duration: Double = 0
    /// a message that couldn't be played, until it is tried again
    var failedURL: URL?
    private var player: AVPlayer?
    private var observer: Any?
    private var statusWatch: NSKeyValueObservation?
    private var loading: Task<Void, Never>?

    /// play, pause, or resume `url`
    func toggle(_ url: URL) {
        guard playingURL == url else { start(url, at: 0); return }
        isPlaying.toggle()
        // still loading: `start` looks at isPlaying once the file is there
        player?.rate = isPlaying ? rate : 0
    }

    /// 1× → 1.5× → 2× → 1×
    func cycleRate() {
        rate = rate == 1 ? 1.5 : rate == 1.5 ? 2 : 1
        if isPlaying { player?.rate = rate }
    }

    /// jump to a fraction of `url`, starting it if another message (or none) is playing
    func seek(_ url: URL, to fraction: Double) {
        let f = min(max(fraction, 0), 1)
        guard playingURL == url, let player, duration > 0 else {
            start(url, at: f)
            return
        }
        player.seek(to: CMTime(seconds: duration * f, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        progress = f
        elapsed = duration * f
    }

    private func start(_ url: URL, at fraction: Double) {
        stop()
        failedURL = nil
        playingURL = url
        progress = fraction
        isPlaying = true
        loading = Task { @MainActor in
            // from a local copy: over HTTP the player goes by the type the message was sent with, and
            // silently plays nothing when that is missing or wrong
            guard let file = try? await AudioFiles.shared.local(url) else {
                if !Task.isCancelled { fail(url) }
                return
            }
            let asset = AVURLAsset(url: file)
            let d = (try? await asset.load(.duration).seconds) ?? 0
            guard !Task.isCancelled else { return }
            guard d.isFinite, d > 0 else { fail(url); return }
            duration = d
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            // keeps the voice's pitch when sped up
            p.currentItem?.audioTimePitchAlgorithm = .timeDomain
            player = p
            statusWatch = p.currentItem?.observe(\.status) { [weak self] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in if self?.player === p { self?.fail(url) } }
            }
            if fraction > 0 {
                await p.seek(to: CMTime(seconds: d * fraction, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled, player === p else { return }
            }
            observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, self.player === p else { return }
                    self.progress = min(t.seconds / d, 1)
                    self.elapsed = t.seconds
                    if t.seconds >= d - 0.05 { self.stop() }
                }
            }
            if isPlaying { p.rate = rate }
        }
    }

    private func fail(_ url: URL) {
        stop()
        failedURL = url
    }

    func stop() {
        loading?.cancel()
        loading = nil
        statusWatch = nil
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player?.pause()
        player = nil
        playingURL = nil
        isPlaying = false
        progress = 0
        elapsed = 0
        duration = 0
    }
}

/// Voice messages as files on disk, named after what they really contain rather than the type they were sent with.
@MainActor
final class AudioFiles {
    static let shared = AudioFiles()
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("messenger-audio", isDirectory: true)
    private var tasks: [URL: Task<URL, Error>] = [:]

    init() {
        // copies left by the previous run
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func local(_ url: URL) async throws -> URL {
        if let t = tasks[url], let file = try? await t.value, FileManager.default.fileExists(atPath: file.path) { return file }
        let dir = dir
        let t = Task.detached(priority: .userInitiated) { () throws -> URL in
            let (data, resp) = try await URLSession.shared.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode ?? 200 < 300, !data.isEmpty else { throw URLError(.badServerResponse) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent(UUID().uuidString + "." + Self.fileExtension(data))
            try data.write(to: file)
            return file
        }
        tasks[url] = t
        do { return try await t.value } catch { tasks[url] = nil; throw error }
    }

    nonisolated static func fileExtension(_ data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        func has(_ s: String, at i: Int = 0) -> Bool { b.count >= i + s.utf8.count && Array(b[i..<(i + s.utf8.count)]) == Array(s.utf8) }
        if has("ftyp", at: 4) { return "m4a" }
        if has("OggS") { return "ogg" }
        if has("RIFF") { return "wav" }
        if has("caff") { return "caf" }
        if has("#!AMR") { return "amr" }
        if has("fLaC") { return "flac" }
        if has("ID3") { return "mp3" }
        if b.count > 1, b[0] == 0xFF {
            if b[1] & 0xF6 == 0xF0 { return "aac" }
            if b[1] & 0xE0 == 0xE0 { return "mp3" }
        }
        return "m4a"
    }
}

/// Loudness bars for a voice message, worked out from the audio itself (cached per file).
@MainActor
final class Waveforms {
    static let shared = Waveforms()
    private var cache: [URL: [Float]] = [:]
    private var loading: [URL: Task<[Float], Never>] = [:]

    func cached(_ url: URL) -> [Float]? { cache[url] }

    func bars(_ url: URL, count: Int) async -> [Float] {
        if let c = cache[url] { return c }
        if let t = loading[url] { return await t.value }
        let t = Task.detached(priority: .utility) { () -> [Float] in
            (try? await Self.compute(url, count: count)) ?? Self.placeholder(url, count: count)
        }
        loading[url] = t
        let v = await t.value
        cache[url] = v
        loading[url] = nil
        return v
    }

    nonisolated private static func compute(_ url: URL, count: Int) async throws -> [Float] {
        let file = try AVAudioFile(forReading: try await AudioFiles.shared.local(url))
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return placeholder(url, count: count) }
        try file.read(into: buf)
        guard let ch = buf.floatChannelData?[0] else { return placeholder(url, count: count) }
        let n = Int(buf.frameLength), per = max(n / count, 1)
        var out: [Float] = []
        for i in 0..<count {
            var sum: Float = 0
            let a = i * per, b = min(a + per, n)
            if a >= b { out.append(0); continue }
            for j in a..<b { sum += ch[j] * ch[j] }
            out.append(sqrt(sum / Float(b - a)))
        }
        let top = max(out.max() ?? 1, 0.0001)
        return out.map { max(0.12, pow($0 / top, 0.7)) }
    }

    /// steady-looking bars when the file can't be decoded
    nonisolated static func placeholder(_ url: URL, count: Int) -> [Float] {
        var seed = UInt64(truncatingIfNeeded: url.absoluteString.hashValue) | 1
        return (0..<count).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return 0.25 + Float(seed >> 40 & 0xFFFF) / 65535 * 0.75
        }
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
