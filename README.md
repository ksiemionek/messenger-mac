# Messenger – a native macOS app

- **Engine** (`engine/`, Go): talks to Messenger's servers directly through the open-source
  [mautrix-meta](https://github.com/mautrix/meta) library, the same one Beeper uses. It handles encrypted chats
  (E2EE), history, photos, videos, voice messages, reactions, edits, unsends, replies and read receipts.
  Instead of a Matrix server (as in Beeper), everything goes into a local SQLite database on your Mac.
- **App** (`app/`, SwiftUI): the native interface, system notifications and the Dock badge.
- **Windows app** (`windows/`, C# with [Avalonia](https://avaloniaui.net)): the same interface, animations and
  icons for Windows 10 and 11, running the same engine; logs in through WebView2, with toast notifications
  and a taskbar badge. Its data lives in `%APPDATA%\Messenger`.

Data (session, messages, media) lives in `~/Library/Application Support/local.messenger.native/`.
The engine log is `engine.log` in the same folder.

The interface is in Polish or English (Settings → General → Language).

## Screenshots

The chats, people and photos below are made up, rendered by the app against a demo engine; the chat list is see-through to the desktop.

![A one-to-one chat with a theme, photos, a voice message, a reply and reactions, in dark mode](docs/screenshots/chat-dark.png)

![A group chat with the quick reaction bar open](docs/screenshots/group-reactions.png)

![The chat info panel: media, actions, privacy and support](docs/screenshots/chat-info.png)

## Download

Ready-made builds are on the [Releases](https://github.com/ksiemionek/messenger-mac/releases) page
(macOS 15 or later, Apple Silicon Mac). Open the `.dmg` and drag **Messenger.app** onto the Applications folder.

The app isn't signed with an Apple certificate, so macOS blocks it the first time you open it.
Go to System Settings → Privacy & Security and click "Open Anyway", or run this in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Messenger.app
```

**Windows** (64-bit Windows 10 or 11): download `Messenger-…-windows.zip`, unpack it anywhere and run
**Messenger.exe** from the Messenger folder. The app isn't signed, so SmartScreen may warn the first time:
click "More info" → "Run anyway".

Builds are made automatically by GitHub Actions (`.github/workflows/release.yml`): every push to `main`
checks that the app still builds, and pushing a tag, e.g. `git tag v1.1 && git push origin v1.1`,
publishes a new version on the Releases page.

## Building

Requirements: macOS 15 or later on an Apple Silicon Mac, Xcode, and Go 1.26+ (`brew install go`).

```bash
git clone https://github.com/ksiemionek/messenger-mac.git native
cd native
./scripts/setup-vendor.sh   # fetches mautrix-meta into ../vendor-src/meta and applies vendor-patches/
./build.sh                  # builds build/Messenger.app
./build.sh install          # or: builds it and installs it into /Applications
./build.sh dmg              # or: builds it and packs it into build/Messenger.dmg
```

The Windows version builds on any system with the .NET 11 SDK and, for the engine, a MinGW cross compiler
(`brew install mingw-w64` on a Mac):

```bash
(cd engine && GOOS=windows GOARCH=amd64 CGO_ENABLED=1 CC=x86_64-w64-mingw32-gcc go build -o ../build/win/Messenger/messenger-engine.exe .)
dotnet publish windows/Messenger -r win-x64 -c Release --self-contained true -o build/win/Messenger
```

On first launch, log in to your Facebook account in the app window. If you have encrypted chats,
the app asks for your message history PIN so it can load older conversations.

## License

The engine links [mautrix-meta](https://github.com/mautrix/meta) (AGPL-3.0), so the whole project is AGPL-3.0 – see `LICENSE`.
This is an unofficial client: using it may break Meta's terms of service.

## Shortcuts

- Enter: send, Shift+Enter: new line, Esc: cancel a reply/edit
- ⌘F: search chats and messages across all conversations, ⇧⌘F: search the open conversation
- ⌥⌘↑/↓: previous/next chat, ⇧⌘U: mark as unread
- Click a message: time sent; click a photo: viewer (pinch or double-click to zoom)
- Emoticons like :( and <3 turn into emoji when sent (can be turned off in Settings)
- Hover over a message: react, reply, more (edit, unsend, copy)
- Drop files onto a conversation to send them
