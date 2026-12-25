import AppKit
import AVFoundation
import SwiftUI

struct ViewOnceInfo: Codable, Hashable {
    /// "image" or "video"
    var kind: String
    var left: Int
    var views: Int
}

/// Stands in for a received view-once photo or video: a click opens it, and once it was seen it stays covered.
struct ViewOnceTile: View {
    let msg: Message
    let info: ViewOnceInfo
    let shape: UnevenRoundedRectangle
    let textScale: CGFloat
    let fill: AnyShapeStyle
    let text: Color
    @Environment(AppModel.self) private var app

    private var title: LocalizedStringKey { info.kind == "video" ? "Jednorazowy film" : "Jednorazowe zdjęcie" }
    private var hint: LocalizedStringKey {
        if info.left == 0 { return "Obejrzano" }
        return info.left < info.views ? "Możesz obejrzeć jeszcze raz" : "Kliknij, aby obejrzeć"
    }

    var body: some View {
        Button { app.viewingOnce = msg } label: {
            HStack(spacing: 10) {
                Image(systemName: info.left > 0 ? "1.circle.fill" : "eye.slash")
                    .font(.system(size: 22 * textScale))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 14 * textScale, weight: .medium))
                    Text(hint).font(.system(size: 12 * textScale)).opacity(0.7)
                }
            }
            .foregroundStyle(info.left > 0 ? AnyShapeStyle(text) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background { if info.left > 0 { shape.fill(fill) } }
            .overlay { if info.left == 0 { shape.stroke(Color.secondary.opacity(0.4), lineWidth: 1) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(info.left == 0)
    }
}

/// Shows a view-once photo or video. It counts as seen once it is on screen, can't be saved or copied, comes out
/// black in screenshots, and is blurred while the window isn't the one in use.
struct ViewOnceViewer: View {
    let msg: Message
    var onClose: () -> Void
    @State private var content: ProtectedMedia.Content?
    @State private var error: String?
    @State private var covered = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.85).contentShape(Rectangle()).onTapGesture(perform: onClose)
            Group {
                if let content {
                    ProtectedMedia(content: content, paused: covered)
                        .blur(radius: covered ? 60 : 0)
                        .overlay { if covered { Rectangle().fill(.ultraThickMaterial) } }
                } else if let error {
                    Text(error).foregroundStyle(.white)
                } else {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(40)
            .allowsHitTesting(false)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(.ultraThinMaterial))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Zamknij (Esc)")
            .padding(.top, 14).padding(.trailing, 16)
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .task(id: msg.eventId) { await open() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in covered = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in covered = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in covered = false }
    }

    private func open() async {
        let path = "/api/messages/\(msg.eventId)"
        do {
            let media: MediaInfo = try await Engine.shared.request("GET", path + "/view_once")
            guard let url = Engine.shared.mediaURL(media.url) else { throw URLError(.badURL) }
            let loaded: ProtectedMedia.Content
            if msg.viewOnce?.kind == "video" {
                loaded = .video(try await ProtectedVideo(url: url))
            } else {
                // no shared cache, so nothing of the photo is left behind
                let (data, _) = try await URLSession(configuration: .ephemeral).data(from: url)
                guard let image = ProtectedMedia.decode(data) else { throw URLError(.cannotDecodeContentData) }
                loaded = .image(image)
            }
            // counted before it is shown, so it can't be seen for free if this fails
            try await Engine.shared.post(path + "/viewed")
            guard !Task.isCancelled else { return }
            content = loaded
        } catch is CancellationError {
        } catch {
            self.error = loc(error.localizedDescription)
        }
    }
}

/// Draws through a video layer which the system leaves out of screenshots and recordings.
struct ProtectedMedia: NSViewRepresentable {
    enum Content { case image(CVPixelBuffer), video(ProtectedVideo) }
    let content: Content
    var paused: Bool

    func makeNSView(context: Context) -> LayerView {
        let v = LayerView()
        switch content {
        case .image(let buffer): v.show(buffer)
        case .video(let video): video.play(on: v)
        }
        return v
    }

    func updateNSView(_ v: LayerView, context: Context) {
        if case .video(let video) = content { video.setPaused(paused) }
    }

    static func dismantleNSView(_ v: LayerView, coordinator: ()) { v.onRemove?() }

    final class LayerView: NSView {
        let display = AVSampleBufferDisplayLayer()
        var onRemove: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            display.preventsCapture = true
            display.videoGravity = .resizeAspect
            layer?.addSublayer(display)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            display.frame = bounds
            CATransaction.commit()
        }

        func show(_ buffer: CVPixelBuffer) {
            var format: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
            guard let format else { return }
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                     sampleTiming: &timing, sampleBufferOut: &sample)
            guard let sample else { return }
            if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as NSArray?,
               let first = all.firstObject as? NSMutableDictionary {
                first[kCMSampleAttachmentKey_DisplayImmediately] = true
            }
            let renderer = display.sampleBufferRenderer
            if renderer.status == .failed { renderer.flush() }
            renderer.enqueue(sample)
        }
    }

    /// The photo upright and at most 3000 px, as a buffer the video layer takes.
    static func decode(_ data: Data) -> CVPixelBuffer? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 3000,
              ] as CFDictionary) else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
}

/// Plays a film once, handing its frames to the protected layer.
@MainActor
final class ProtectedVideo {
    private let player: AVPlayer
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
    ])
    private var timer: Timer?

    init(url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        // turns films recorded upright the right way round
        item.videoComposition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        item.add(output)
        player = AVPlayer(playerItem: item)
    }

    func play(on view: ProtectedMedia.LayerView) {
        view.onRemove = { [weak self] in self?.stop() }
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, let view else { return }
                let time = self.output.itemTime(forHostTime: CACurrentMediaTime())
                if self.output.hasNewPixelBuffer(forItemTime: time),
                   let frame = self.output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                    view.show(frame)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        player.play()
    }

    func setPaused(_ paused: Bool) {
        guard timer != nil else { return }
        if paused { player.pause() } else { player.play() }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        player.pause()
    }
}
