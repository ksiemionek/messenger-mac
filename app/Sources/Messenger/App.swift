import SwiftUI
import AppKit
import UserNotifications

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
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Czaty") {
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

private struct SidebarCollapsedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// the chat list is hidden, so the window buttons sit over the conversation header
    var sidebarCollapsed: Bool {
        get { self[SidebarCollapsedKey.self] }
        set { self[SidebarCollapsedKey.self] = newValue }
    }
}

final class ColumnWidths {
    var sidebar: CGFloat = 0
    var detail: CGFloat = 0
}

struct MainView: View {
    @Environment(AppModel.self) private var app
    @State private var columns: NavigationSplitViewVisibility = .all
    /// latest column widths; a plain object so updating it never re-renders the window
    @State private var widths = ColumnWidths()
    /// while the sidebar slides away, the chat keeps its final width instead of re-laying out every frame
    @State private var frozenWidth: CGFloat?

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
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                    if w > 1 { widths.sidebar = w }
                }
                .navigationSplitViewColumnWidth(min: 280, ideal: 370, max: 480)
        } detail: {
            // The chat lives in an overlay so it can keep a fixed width (pinned right, clipped) while the
            // sidebar slides, without changing how much room the split view thinks the detail needs.
            Color.clear
                .overlay(alignment: .trailing) {
                    detail
                        .frame(width: frozenWidth)
                        .frame(maxWidth: frozenWidth == nil ? .infinity : nil, maxHeight: .infinity)
                }
                .clipped()
                // the chat header sits under the window toolbar, so the clip must reach the top edge too
                .ignoresSafeArea(.container, edges: .top)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in widths.detail = w }
        }
        .onChange(of: columns) { _, new in
            // with no chat open, hiding the list would leave an empty window
            if new == .detailOnly && app.selectedRoom == nil {
                columns = .all
                return
            }
            if new == .detailOnly {
                // hiding: lay the chat out at its final (wider) width right away, pinned right;
                // the sliding sidebar uncovers it, so nothing moves inside the chat
                frozenWidth = widths.detail + widths.sidebar
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    frozenWidth = nil
                }
            } else {
                // showing: let the split view resize the chat every frame; that is cheap enough now
                // and looks natural (received messages follow the sidebar edge, sent ones stay put)
                frozenWidth = nil
            }
        }
        .onChange(of: app.selectedRoomID) { _, id in
            if id == nil && columns == .detailOnly { columns = .all }
        }
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .environment(\.sidebarCollapsed, columns == .detailOnly)
        .overlay {
            if let path = app.viewerImage {
                ImageViewer(path: path) {
                    withAnimation(.easeOut(duration: 0.18)) { app.viewerImage = nil }
                }
                .transition(.opacity)
            }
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
        }
        // closing the window keeps the app running in the background; free what only the window needed
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let w = note.object as? NSWindow, w.canBecomeMain else { return }
            MainActor.assumeIsolated { self?.app?.trimMemory() }
        }
        UNUserNotificationCenter.current().delegate = Notifier.shared
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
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
        guard d.bool(forKey: PrefKey.notifEnabled) else { return }
        let content = UNMutableNotificationContent()
        if isDM || roomName.isEmpty {
            content.title = sender.isEmpty ? roomName : sender
        } else {
            content.title = roomName
            content.subtitle = sender
        }
        content.body = d.bool(forKey: PrefKey.notifPreview) ? preview : "Nowa wiadomość"
        content.sound = d.bool(forKey: PrefKey.notifSound) ? .default : nil
        content.threadIdentifier = roomID
        content.userInfo = ["room_id": roomID]
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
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
        [.banner, .sound]
    }
}
