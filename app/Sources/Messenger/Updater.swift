import Foundation
import AppKit
import Observation

/// Checks GitHub Releases for a newer version and, when asked, installs it: downloads the disk image,
/// copies the app out of it over this one and relaunches.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()
    static let repo = "ksiemionek/messenger-mac"

    struct Release: Equatable {
        let version: String
        let notes: String
        let dmg: URL
        let page: URL
    }

    enum State: Equatable { case idle, checking, downloading, installing, failed(String) }

    private(set) var available: Release?
    private(set) var state: State = .idle
    /// the "Aktualizacja dostępna" bar was closed for this version
    /// (stored, not read through to UserDefaults, so closing the bar redraws it away at once)
    var dismissedVersion: String? = UserDefaults.standard.string(forKey: "updateDismissed") {
        didSet { UserDefaults.standard.set(dismissedVersion, forKey: "updateDismissed") }
    }

    @ObservationIgnored private var timer: Timer?

    var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Checks now and then every few hours, if enabled in Settings.
    func startAutomaticChecks() {
        guard timer == nil else { return }
        if UserDefaults.standard.bool(forKey: PrefKey.autoUpdateCheck) { Task { await check() } }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in
                if UserDefaults.standard.bool(forKey: PrefKey.autoUpdateCheck) { await Updater.shared.check() }
            }
        }
    }

    /// Returns whether a newer version is out.
    @discardableResult
    func check() async -> Bool {
        guard state != .downloading, state != .installing else { return available != nil }
        state = .checking
        defer { if state == .checking { state = .idle } }
        do {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = obj["tag_name"] as? String,
                  let page = (obj["html_url"] as? String).flatMap(URL.init(string:)) else { return false }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let assets = obj["assets"] as? [[String: Any]] ?? []
            guard let dmg = assets.compactMap({ $0["browser_download_url"] as? String }).first(where: { $0.hasSuffix(".dmg") }).flatMap(URL.init(string:)),
                  Self.isNewer(version, than: current) else {
                available = nil
                return false
            }
            available = Release(version: version, notes: obj["body"] as? String ?? "", dmg: dmg, page: page)
            return true
        } catch {
            return false
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Downloads the new version, swaps it in for this app and relaunches. Falls back to the release
    /// page in the browser if this copy can't be replaced (e.g. no write access to its folder).
    func install() {
        guard let release = available else { return }
        state = .downloading
        Task {
            do {
                let (tmp, _) = try await URLSession.shared.download(from: release.dmg)
                state = .installing
                let newApp = try await Task.detached { try Self.extractApp(from: tmp) }.value
                try relaunch(replacingWith: newApp)
            } catch {
                state = .failed(error.localizedDescription)
                NSWorkspace.shared.open(release.page)
            }
        }
    }

    /// Mounts the disk image, copies Messenger.app out of it to a temporary folder and unmounts it.
    nonisolated private static func extractApp(from dmg: URL) throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("messenger-update-\(UUID().uuidString.prefix(6))")
        let mount = work.appendingPathComponent("mnt")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        defer { try? run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
        let src = mount.appendingPathComponent("Messenger.app")
        let dst = work.appendingPathComponent("Messenger.app")
        try run("/usr/bin/ditto", [src.path, dst.path])
        return dst
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            throw NSError(domain: "Updater", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Nie udało się zainstalować aktualizacji (\(URL(fileURLWithPath: tool).lastPathComponent)).")])
        }
    }

    /// A helper script waits for this process to quit, replaces the app bundle and opens the new one.
    private func relaunch(replacingWith newApp: URL) throws {
        let target = Bundle.main.bundleURL
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw NSError(domain: "Updater", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Brak uprawnień do zapisu w \(parent.path).")])
        }
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        rm -rf "$1" && ditto "$2" "$1" && xattr -dr com.apple.quarantine "$1" 2>/dev/null
        open "$1"
        rm -rf "$(dirname "$2")"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", target.path, newApp.path]
        try p.run()
        NSApp.terminate(nil)
    }
}
