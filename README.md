# Messenger – a native macOS app

- **Engine** (`engine/`, Go): talks to Messenger's servers directly through the open-source
  [mautrix-meta](https://github.com/mautrix/meta) library, the same one Beeper uses. It handles encrypted chats
  (E2EE), history, photos, videos, voice messages, reactions, edits, unsends, replies and read receipts.
  Instead of a Matrix server (as in Beeper), everything goes into a local SQLite database on your Mac.
- **App** (`app/`, SwiftUI): the native interface, system notifications and the Dock badge.
- **Windows app** (`windows/`, C# with [Avalonia](https://avaloniaui.net)): the same interface, animations and
  icons for Windows 10 and 11, running the same engine; logs in through WebView2, with toast notifications
  and a taskbar badge. Its data lives in `%APPDATA%\Messenger`. The newest Mac features (pinned messages,
  custom notification sounds, finding people from the chat list's search) aren't there yet.

Data (session, messages, media) lives in `~/Library/Application Support/local.messenger.native/`.
The engine log is `engine.log` in the same folder.

The interface is in Polish or English (Settings → General → Language).

## Features

**Messages**
- Encrypted and regular chats, one-to-one and group, with history, replies, edits, unsends and forwarding
- Photos, videos, files, voice messages, photos taken with the Mac's camera, stickers and GIFs
  (searching GIPHY needs your own free API key)
- Reactions with any emoji, quick reactions you can customize, and who reacted with what
- Messages made only of emoji show large, without a bubble; typed emoticons like :( and <3 turn into emoji when sent
- "Seen by" avatars, typing indicators and link previews

**Pinned messages**
- Pin or unpin a message from its menu; the newest pin sits in a bar under the chat's header
- Open the list of all pinned messages and click one to jump to it, even far back in the history

**Finding things**
- Search chats and messages across all conversations, or just the open one
- People turn up in search too, including ones whose old chat isn't in the list yet; opening it loads its history

**Chats**
- Chat themes, nicknames and a custom quick emoji, shared with everyone in the chat like on the phone
- The info panel slides over the chat: members, shared media, links and files, mute, block, leave or delete
- Create and manage groups, answer message requests, hide chats, mark them as unread
- The chat list narrows down to avatars only

**On your Mac**
- Notifications as a sound, a banner or both, with your own sound file and volume; an optional unread count on the Dock icon
- Dark and light mode, adjustable text size, Polish and English
- Checks for updates and installs them itself

## Screenshots

The chats, people and photos below are made up, rendered by the app against a demo engine; the chat list is see-through to the desktop.

![A one-to-one chat with a theme, a pinned photo under the header, a reply, reactions and a message made only of emoji](docs/screenshots/chat-dark.png)

![The list of all pinned messages over the chat](docs/screenshots/pinned.png)

![Searching the chat list: people and messages that match](docs/screenshots/search.png)

![A group chat with the quick reaction bar open](docs/screenshots/group-reactions.png)

![The info panel over a group chat: members, media, actions, privacy and support](docs/screenshots/chat-info.png)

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
- ⌘N: new message, ⌘F: search chats, people and messages, ⇧⌘F: search the open conversation
- ⌥⌘↑/↓: previous/next chat, ⇧⌘U: mark as unread
- Click a message: time sent and who has seen it; double-click: react
- Click a photo: viewer (pinch or double-click to zoom)
- Hover over a message: react, reply, more (pin, forward, edit, unsend, copy)
- Emoticons turn into emoji when sent; this can be turned off in Settings
- Drop files onto a conversation to send them
