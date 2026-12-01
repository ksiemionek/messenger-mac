#!/bin/bash
# Builds Messenger.app (SwiftUI UI + Go engine); `./build.sh install` also installs it into /Applications,
# `./build.sh dmg` also packs it into build/Messenger.dmg (DMG=path overrides the output file).
set -euo pipefail
cd "$(dirname "$0")"
ROOT=$(pwd)
OUT="$ROOT/build"
APP="$OUT/Messenger.app"
# full Xcode is needed (Command Line Tools lack the macOS SDK features the app uses);
# CI points DEVELOPER_DIR at its own Xcode
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
# version from the latest tag (CI passes it explicitly), so local builds compare right against updates
# (a CI checkout of a branch has no tags, and git describe failing must not stop the build)
VERSION=${VERSION:-$( (git describe --tags --abbrev=0 2>/dev/null || true) | sed "s/^v//")}
VERSION=${VERSION:-1.0}

echo "→ engine"
(cd engine && CGO_ENABLED=1 go build -trimpath -ldflags "-s -w" -o "$OUT/messenger-engine" .)

echo "→ app"
# SwiftPM links with the deployment target as the SDK version, which makes macOS run the app in
# compatibility mode (old window controls, no Liquid Glass). Record the real SDK version instead.
SDK_VERSION=$(xcrun --show-sdk-version)
(cd app && swift build -c release --arch arm64 -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$SDK_VERSION")
BIN="$(cd app && swift build -c release --arch arm64 --show-bin-path)/Messenger"

echo "→ bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Messenger"
cp "$OUT/messenger-engine" "$APP/Contents/MacOS/messenger-engine"
if [ ! -f "$OUT/icon.icns" ] || [ "$ROOT/assets/icon.svg" -nt "$OUT/icon.icns" ]; then
  swift "$ROOT/assets/render-icon.swift" "$ROOT/assets/icon.svg" "$OUT/icon.png"
  rm -rf "$OUT/icon.iconset" && mkdir "$OUT/icon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$OUT/icon.png" --out "$OUT/icon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$OUT/icon.png" --out "$OUT/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$OUT/icon.iconset" -o "$OUT/icon.icns"
  rm -rf "$OUT/icon.iconset"
fi
cp "$OUT/icon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/app/Resources/emoji.txt" "$APP/Contents/Resources/emoji.txt"
# interface translations (Polish is the source language; English in en.lproj)
cp -R "$ROOT"/app/Resources/*.lproj "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Messenger</string>
  <key>CFBundleDisplayName</key><string>Messenger</string>
  <key>CFBundleIdentifier</key><string>local.messenger.native</string>
  <key>CFBundleExecutable</key><string>Messenger</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.social-networking</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSCameraUsageDescription</key><string>Kamera jest potrzebna do robienia zdjęć wysyłanych w wiadomościach.</string>
  <key>NSMicrophoneUsageDescription</key><string>Mikrofon jest potrzebny do nagrywania wiadomości głosowych.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>CFBundleDevelopmentRegion</key><string>pl</string>
  <key>CFBundleLocalizations</key><array><string>pl</string><string>en</string></array>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP/Contents/MacOS/messenger-engine"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "install" ]; then
  pkill -x Messenger 2>/dev/null || true
  sleep 1
  rm -rf /Applications/Messenger.app
  cp -R "$APP" /Applications/Messenger.app
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Messenger.app >/dev/null 2>&1 || true
  echo "Installed /Applications/Messenger.app"
fi

if [ "${1:-}" = "dmg" ]; then
  # the usual drag-to-install window: the app next to a link to /Applications
  DMG=${DMG:-"$OUT/Messenger.dmg"}
  STAGE="$OUT/dmg"
  rm -rf "$STAGE" "$DMG"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/Messenger.app"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname Messenger -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
  rm -rf "$STAGE"
  echo "Packed $DMG"
fi
