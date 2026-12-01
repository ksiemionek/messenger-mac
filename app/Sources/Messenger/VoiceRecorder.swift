import Foundation
import AVFoundation
import Observation

/// Records a voice message as AAC in an .m4a (what Messenger sends as a voice clip), keeping the
/// loudness over time for the waveform shown while recording and sent along with the clip.
@MainActor
@Observable
final class VoiceRecorder {
    struct Clip {
        let url: URL
        let durationMs: Int
        /// 64 values, 0…1024
        let waveform: [Int]
    }

    private(set) var isRecording = false
    private(set) var elapsed: TimeInterval = 0
    /// recent levels, 0…1, newest last
    private(set) var levels: [Float] = []
    var error: String?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var allLevels: [Float] = []
    static let maxDuration: TimeInterval = 15 * 60

    func start() async {
        guard !isRecording else { return }
        error = nil
        let granted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: granted = true
        case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .audio)
        default: granted = false
        }
        guard granted else {
            error = String(localized: "Brak dostępu do mikrofonu. Włącz go w Ustawieniach systemowych → Prywatność i ochrona → Mikrofon.")
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("messenger-voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(String(localized: "Wiadomość głosowa \(String(UUID().uuidString.prefix(6))).m4a"))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else { error = String(localized: "Nie udało się rozpocząć nagrywania."); return }
            recorder = r
        } catch {
            self.error = error.localizedDescription
            return
        }
        isRecording = true
        elapsed = 0
        levels = []
        allLevels = []
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let r = recorder else { return }
        r.updateMeters()
        // -50 dB and below reads as silence
        let level = max(0, min(1, (r.averagePower(forChannel: 0) + 50) / 50))
        allLevels.append(level)
        levels.append(level)
        if levels.count > 60 { levels.removeFirst(levels.count - 60) }
        elapsed = r.currentTime
        if elapsed >= Self.maxDuration { _ = finish() }
    }

    /// Stops and returns the clip, or nil if it's too short to send.
    func finish() -> Clip? {
        guard let r = recorder else { return nil }
        let duration = r.currentTime
        r.stop()
        reset()
        guard duration >= 0.5 else {
            try? FileManager.default.removeItem(at: r.url)
            return nil
        }
        return Clip(url: r.url, durationMs: Int(duration * 1000), waveform: Self.waveform(allLevels))
    }

    func cancel() {
        guard let r = recorder else { return }
        r.stop()
        r.deleteRecording()
        reset()
    }

    private func reset() {
        timer?.invalidate()
        timer = nil
        recorder = nil
        isRecording = false
    }

    private static func waveform(_ levels: [Float], count: Int = 64) -> [Int] {
        guard !levels.isEmpty else { return Array(repeating: 0, count: count) }
        return (0..<count).map { i in
            let lo = i * levels.count / count
            let hi = max(lo + 1, (i + 1) * levels.count / count)
            let slice = levels[lo..<min(hi, levels.count)]
            let peak = slice.max() ?? 0
            return Int(peak * 1024)
        }
    }
}
