import SwiftUI
import AppKit
import UserNotifications

@main
struct MessengerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared
    @AppStorage(PrefKey.appearance) private var appearance = "system"

    init() { Prefs.register() }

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
        .windowToolbarStyle(.unifiedCompact)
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

struct MainView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 260, ideal: 330, max: 420)
                .toolbar(removing: .sidebarToggle)
        } detail: {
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
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}
