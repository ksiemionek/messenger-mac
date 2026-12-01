import SwiftUI
import AVFoundation

/// Takes a photo with the Mac's camera: live preview, a shutter button, then "use" or "retake".
struct CameraSheet: View {
    let onPhoto: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var camera = Camera()

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let shot = camera.shot {
                    Image(nsImage: shot).resizable().aspectRatio(contentMode: .fit)
                } else if camera.ready {
                    CameraPreview(session: camera.session)
                } else if let error = camera.error {
                    Text(error).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center).padding(30)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: 560, height: 420)

            HStack {
                Button("Anuluj") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if camera.shot != nil {
                    Button("Zrób ponownie") { camera.shot = nil }
                    Button("Użyj zdjęcia") {
                        if let url = camera.save() { onPhoto(url) }
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button { camera.capture() } label: {
                        Image(systemName: "camera.fill").font(.system(size: 16)).frame(width: 60)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!camera.ready)
                }
            }
            .padding(14)
        }
        .task { await camera.start() }
        .onDisappear { camera.stop() }
    }
}

@MainActor
@Observable
final class Camera: NSObject, AVCapturePhotoCaptureDelegate {
    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let output = AVCapturePhotoOutput()
    @ObservationIgnored private var photoData: Data?
    var ready = false
    var error: String?
    var shot: NSImage?

    func start() async {
        let granted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: granted = true
        case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .video)
        default: granted = false
        }
        guard granted else {
            error = String(localized: "Brak dostępu do kamery. Włącz go w Ustawieniach systemowych → Prywatność i ochrona → Kamera.")
            return
        }
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else {
            error = String(localized: "Nie znaleziono kamery.")
            return
        }
        session.beginConfiguration()
        session.sessionPreset = .photo
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        let session = session
        await Task.detached { session.startRunning() }.value
        ready = true
    }

    func stop() {
        let session = session
        Task.detached { session.stopRunning() }
    }

    func capture() {
        output.capturePhoto(with: AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg]), delegate: self)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        Task { @MainActor in
            guard let data, let image = NSImage(data: data) else { self.error = String(localized: "Nie udało się zrobić zdjęcia."); return }
            self.photoData = data
            self.shot = image
        }
    }

    func save() -> URL? {
        guard let data = photoData else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("messenger-camera", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = dir.appendingPathComponent(String(localized: "Zdjęcie \(f.string(from: Date())).jpg"))
        return (try? data.write(to: url)) != nil ? url : nil
    }
}

private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer = layer
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
