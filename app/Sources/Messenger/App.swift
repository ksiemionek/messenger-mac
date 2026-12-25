import SwiftUI
import AppKit
import UserNotifications
import AudioToolbox
import AVFoundation

@main
struct MessengerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared
    @AppStorage(PrefKey.appearance) private var appearance = "system"

    init() {
        Prefs.register()
        OverlayScrollers.install()
    }

    private var scheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some Scene {
        Window("Messenger", id: "main") {
            RootView()
                .environment(app)
                .preferredColorScheme(scheme)
                .frame(minWidth: 760, minHeight: 500)
                .task {
                    delegate.app = app
                    Notifier.shared.app = app
                    app.startIfNeeded()
                }
        }
        .defaultSize(width: 1150, height: 780)
        .windowStyle(.hiddenTitleBar)

        Settings {
            SettingsView()
                .environment(app)
                .preferredColorScheme(scheme)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Sprawdź aktualizacje…") { checkForUpdates() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Nowa wiadomość") { app.composingNew = true }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(app.phase != .ready)
            }
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(before: .appTermination) {
                Button("Wyloguj…") { confirmLogout() }
                    .disabled(app.phase != .ready)
                Divider()
            }
            CommandMenu("Czaty") {
                Toggle("Pokaż archiwum", isOn: $app.showArchived)
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Toggle("Pokaż prośby o wiadomość", isOn: $app.showRequests)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Button("Następny czat") { move(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Button("Poprzedni czat") { move(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Divider()
                Button("Oznacz jako nieprzeczytane") {
                    if let id = app.selectedRoomID { app.markUnread(id) }
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            }
        }
    }

    @MainActor private func confirmLogout() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Wylogować się z Messengera?")
        alert.informativeText = String(localized: "Sesja zostanie zamknięta. Żeby znów korzystać z aplikacji, trzeba będzie zalogować się ponownie.")
        alert.addButton(withTitle: String(localized: "Wyloguj"))
        alert.addButton(withTitle: String(localized: "Anuluj"))
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { Task { await app.logout() } }
    }

    /// Asked from the menu: says so even when there's nothing new.
    @MainActor private func checkForUpdates() {
        Task {
            let updater = Updater.shared
            let newer = await updater.check()
            let alert = NSAlert()
            if newer, let r = updater.available {
                alert.messageText = String(localized: "Dostępna jest wersja \(r.version)")
                alert.informativeText = String(localized: "Masz wersję \(updater.current). Aplikacja pobierze nową wersję, podmieni się i uruchomi ponownie.")
                alert.addButton(withTitle: String(localized: "Zainstaluj"))
                alert.addButton(withTitle: String(localized: "Później"))
                if alert.runModal() == .alertFirstButtonReturn { updater.install() }
            } else {
                alert.messageText = String(localized: "Masz najnowszą wersję")
                alert.informativeText = String(localized: "Messenger \(updater.current) to najnowsze wydanie.")
                alert.runModal()
            }
        }
    }

    @MainActor private func move(_ d: Int) {
        let list = app.filteredRooms
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.roomId == app.selectedRoomID } ?? -1
        let n = max(0, min(list.count - 1, i + d))
        app.selectedRoomID = list[n].roomId
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.phase {
        case .starting:
            ProgressView("Uruchamianie…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .needsLogin:
            LoginView()
        case .pin:
            PINView()
        case .failed(let err):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text(err)
                Button("Spróbuj ponownie") { Task { await app.boot() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            MainView()
        }
    }
}

extension View {
    /// An empty toolbar would be dropped, taking the tall title bar (and the inset window buttons)
    /// with it; this invisible item keeps it. Its glass capsule is hidden, or it shows as a thin line.
    @ViewBuilder func keepWindowToolbar() -> some View {
        if #available(macOS 26, *) {
            toolbar {
                ToolbarItem(placement: .navigation) { Color.clear.frame(width: 1, height: 1) }
                    .sharedBackgroundVisibility(.hidden)
            }
        } else {
            toolbar { ToolbarItem(placement: .navigation) { Color.clear.frame(width: 1, height: 1) } }
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var app
    /// the chat list is always shown; it can only be resized
    @State private var columns: NavigationSplitViewVisibility = .all

    @ViewBuilder private var detail: some View {
        if let room = app.selectedRoom {
            ConversationView(room: room, conv: app.conversation(for: room.roomId))
                .id(room.roomId)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 44)).foregroundStyle(.tertiary)
                Text("Wybierz czat").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .toolbar(removing: .sidebarToggle)
                .keepWindowToolbar()
                // keep this last: modifiers after it make the split view forget the widths
                // narrowest is the avatar-only list; SidebarSnap skips the widths in between
                .navigationSplitViewColumnWidth(min: SidebarSnap.compactWidth, ideal: 370, max: 480)
        } detail: {
            detail
                // a wide chat list gives way before the chat gets narrower than this
                .navigationSplitViewColumnWidth(min: ConversationView.minChatWidth, ideal: 700)
        }
        // dragging the divider past the minimum would collapse the list; put it back
        .onAppear { SidebarSnap.install() }
        .onChange(of: columns) { _, new in
            if new != .all { columns = .all }
        }
        .sheet(item: Bindable(app).forwarding) { msg in ForwardSheet(message: msg).seeThroughSheet() }
        .sheet(isPresented: Bindable(app).composingNew, onDismiss: { app.composePreset = [] }) { NewChatSheet().seeThroughSheet() }
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .overlay {
            if let path = app.viewerImage {
                ImageViewer(path: path) {
                    withAnimation(.easeOut(duration: 0.18)) { app.viewerImage = nil }
                }
                .transition(.opacity)
            }
        }
        .overlay {
            if let msg = app.viewingOnce { ViewOnceViewer(msg: msg) { app.viewingOnce = nil } }
        }
        .animation(.easeOut(duration: 0.2), value: app.viewerImage)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor var app: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // connect right away, even if macOS restores the app without its window
        MainActor.assumeIsolated {
            let app = AppModel.shared
            self.app = app
            Notifier.shared.app = app
            app.startIfNeeded()
            Updater.shared.startAutomaticChecks()
        }
        // closing the window keeps the app running in the background; free what only the window needed
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let w = note.object as? NSWindow, w.canBecomeMain else { return }
            MainActor.assumeIsolated { self?.app?.trimMemory() }
        }
        UNUserNotificationCenter.current().delegate = Notifier.shared
        if UserDefaults.standard.bool(forKey: PrefKey.notifEnabled) { Notifier.requestBanners() }
        if !UserDefaults.standard.bool(forKey: PrefKey.notifAsked) {
            // once the window is up
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { MainActor.assumeIsolated { Notifier.askOnce() } }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Engine.shared.stop() }
    }
}

final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = Notifier()
    @MainActor weak var app: AppModel?

    @MainActor
    func post(roomID: String, roomName: String, isDM: Bool, sender: String, preview: String) {
        let d = UserDefaults.standard
        // The sound is played here rather than by the notification: a new message can make a sound without
        // any banner, and on some Macs notification sounds from this app stayed silent. It's played as a system
        // sound effect, not media, so AirPods don't switch over to the Mac for it (see preview).
        if d.bool(forKey: PrefKey.notifSound) { Notifier.play(d.string(forKey: PrefKey.notifSoundName) ?? "Bottle") }
        guard d.bool(forKey: PrefKey.notifEnabled) else { return }
        let content = UNMutableNotificationContent()
        if isDM || roomName.isEmpty {
            content.title = sender.isEmpty ? roomName : sender
        } else {
            content.title = roomName
            content.subtitle = sender
        }
        content.body = d.bool(forKey: PrefKey.notifPreview) ? loc(preview) : String(localized: "Nowa wiadomość")
        if !roomID.isEmpty {   // the test one from Settings belongs to no chat
            content.threadIdentifier = roomID
            content.userInfo = ["room_id": roomID]
        }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    /// Banners only: the sound is the app's own, and the Dock count isn't a notification permission.
    static func requestBanners() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    /// Asked on the first launch: what a new message should do. Just a sound unless the user picks more.
    @MainActor static func askOnce() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: PrefKey.notifAsked) else { return }
        d.set(true, forKey: PrefKey.notifAsked)
        let alert = NSAlert()
        alert.messageText = String(localized: "Powiadomienia o nowych wiadomościach")
        alert.informativeText = String(localized: "Co ma się dziać, gdy ktoś do Ciebie napisze? Zmienisz to później w Ustawieniach.")
        alert.addButton(withTitle: String(localized: "Tylko dźwięk"))
        alert.addButton(withTitle: String(localized: "Dźwięk i powiadomienia"))
        alert.addButton(withTitle: String(localized: "Nic"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            d.set(true, forKey: PrefKey.notifSound); d.set(false, forKey: PrefKey.notifEnabled)
        case .alertSecondButtonReturn:
            d.set(true, forKey: PrefKey.notifSound); d.set(true, forKey: PrefKey.notifEnabled)
            requestBanners()
        default:
            d.set(false, forKey: PrefKey.notifSound); d.set(false, forKey: PrefKey.notifEnabled)
        }
    }

    /// several messages at once make one sound, not a burst
    @MainActor private static var lastSound = Date.distantPast
    @MainActor static func play(_ name: String) {
        guard Date().timeIntervalSince(lastSound) > 1 else { return }
        lastSound = Date()
        preview(name)
    }

    /// Plays a sound at the volume chosen in Settings (on top of the Mac's own volume).
    /// It goes out as a system sound effect, like Mail's: an NSSound or any player counts as audio
    /// playback, and AirPods connected to the phone would switch over to the Mac for it.
    @MainActor static func preview(_ name: String) {
        let volume = max(0, min(1, UserDefaults.standard.double(forKey: PrefKey.notifVolume)))
        guard volume > 0 else { return }
        guard let src = soundURL(name) else { return }
        // a custom sound picked again under the same file name is a new sound
        let stamp = (try? src.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(name)|\(Int(volume * 100))|\(Int(stamp))"
        if soundIDs[key] == nil {
            guard let file = scaledCopy(of: src, volume: volume, key: key) else { return }
            var id: SystemSoundID = 0
            guard AudioServicesCreateSystemSoundID(file as CFURL, &id) == noErr else { return }
            // not a UI sound: plays even when "Play user interface sound effects" is off
            var ui: UInt32 = 0
            AudioServicesSetProperty(kAudioServicesPropertyIsUISound, UInt32(MemoryLayout<SystemSoundID>.size), &id,
                                     UInt32(MemoryLayout<UInt32>.size), &ui)
            soundIDs[key] = id
        }
        if let id = soundIDs[key] { AudioServicesPlaySystemSound(id) }
    }

    @MainActor private static var soundIDs: [String: SystemSoundID] = [:]

    /// A sound the user picked from their own files is stored as "custom:<file name>" and kept in the
    /// app's folder (see CustomSound); anything else is one of the Mac's alert sounds.
    private static func soundURL(_ name: String) -> URL? {
        if name.hasPrefix(CustomSound.prefix) { return CustomSound.url(for: name) }
        let dirs = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds"),
                    URL(fileURLWithPath: "/Library/Sounds"), URL(fileURLWithPath: "/System/Library/Sounds")]
        for dir in dirs {
            for ext in ["aiff", "aif", "caf", "wav", "m4a", "mp3"] {
                let u = dir.appendingPathComponent(name).appendingPathExtension(ext)
                if FileManager.default.fileExists(atPath: u.path) { return u }
            }
        }
        return nil
    }

    /// System sounds have no volume of their own, so the chosen volume is baked into a copy of the file.
    private static func scaledCopy(of src: URL, volume: Double, key: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notif-sounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = key.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        let out = dir.appendingPathComponent(safe).appendingPathExtension("caf")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        do {
            let file = try AVAudioFile(forReading: src)
            let format = file.processingFormat
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
            try file.read(into: buf)
            if let ch = buf.floatChannelData {
                for c in 0..<Int(format.channelCount) {
                    for i in 0..<Int(buf.frameLength) { ch[c][i] *= Float(volume) }
                }
            }
            let w = try AVAudioFile(forWriting: out, settings: format.settings,
                                    commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            try w.write(from: buf)
            return out
        } catch {
            try? FileManager.default.removeItem(at: out)
            return nil
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let roomID = response.notification.request.content.userInfo["room_id"] as? String
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            for w in NSApp.windows where w.canBecomeMain { w.makeKeyAndOrderFront(nil) }
            if let roomID { app?.selectedRoomID = roomID }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner]
    }
}

/// The user's own notification sound: copied into the app's folder, so it keeps working if the
/// original file is moved or deleted.
enum CustomSound {
    static let prefix = "custom:"

    private static var folder: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.messenger.native")
            .appendingPathComponent("sounds", isDirectory: true)
    }

    static func url(for name: String) -> URL? {
        guard name.hasPrefix(prefix), let folder else { return nil }
        let url = folder.appendingPathComponent(String(name.dropFirst(prefix.count)))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The name shown in the picker: the file's name without its extension.
    static func title(_ name: String) -> String {
        (String(name.dropFirst(prefix.count)) as NSString).deletingPathExtension
    }

    /// Lets the user choose an audio file and copies it in; returns its stored name, or nil if they cancelled
    /// or it isn't something the Mac can play.
    @MainActor static func pick() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = String(localized: "Wybierz plik dźwiękowy na powiadomienia")
        guard panel.runModal() == .OK, let src = panel.url, let folder,
              NSSound(contentsOf: src, byReference: true) != nil else { return nil }
        do {
            // one custom sound at a time: the previous one goes
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: src, to: folder.appendingPathComponent(src.lastPathComponent))
        } catch { return nil }
        return prefix + src.lastPathComponent
    }
}
