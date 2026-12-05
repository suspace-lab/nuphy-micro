#!/usr/bin/env bash
set -euo pipefail

APP_NAME="NuphyMicro"
BUNDLE_ID="com.qiaosu.NuphyMicro"
APP_VERSION="${APP_VERSION:-0.1.0}"
BUILD_VERSION="${BUILD_VERSION:-1}"
MIN_SYSTEM_VERSION="14.0"
DESIGNATED_REQUIREMENT="designated => identifier \"$BUNDLE_ID\""

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_APP="${1:-$ROOT_DIR/dist/$APP_NAME.app}"
GIT_COMMIT="$(git -C "$ROOT_DIR" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"
if ! git -C "$ROOT_DIR" diff --quiet --ignore-submodules -- 2>/dev/null || \
   ! git -C "$ROOT_DIR" diff --cached --quiet --ignore-submodules -- 2>/dev/null; then
  GIT_COMMIT="${GIT_COMMIT}-dirty"
fi

if [ "$(basename "$OUTPUT_APP")" != "$APP_NAME.app" ]; then
  echo "output must end in $APP_NAME.app" >&2
  exit 2
fi

APP_CONTENTS="$OUTPUT_APP/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_HELPERS="$APP_CONTENTS/Helpers"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_BINARY="$APP_MACOS/$APP_NAME"
INFO_PLIST="$APP_CONTENTS/Info.plist"

cd "$ROOT_DIR"
swift build -c release --product "$APP_NAME"
swift build -c release --product nuphy-hook-bridge
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$OUTPUT_APP"
mkdir -p "$APP_MACOS" "$APP_RESOURCES" "$APP_HELPERS"
cp "$BIN_DIR/$APP_NAME" "$APP_BINARY"
cp "$BIN_DIR/nuphy-hook-bridge" "$APP_HELPERS/nuphy-hook-bridge"
cp "$ROOT_DIR/Sources/AgentLightApp/Resources/NuphyMicro.icns" "$APP_RESOURCES/NuphyMicro.icns"
cp "$ROOT_DIR/Sources/AgentLightApp/Resources/NuphyMicroMenuBarIcon.png" "$APP_RESOURCES/NuphyMicroMenuBarIcon.png"
cp -R "$ROOT_DIR/Sources/AgentLightApp/Resources/CodexMicroShim" "$APP_RESOURCES/CodexMicroShim"
cp -R "$ROOT_DIR/Sources/AgentLightApp/Resources/KeyboardAnimation" "$APP_RESOURCES/KeyboardAnimation"

chmod +x "$APP_BINARY"
chmod +x "$APP_HELPERS/nuphy-hook-bridge"
chmod 644 "$APP_RESOURCES/CodexMicroShim/"*
strip -x "$APP_BINARY"
strip -x "$APP_HELPERS/nuphy-hook-bridge"

cat >"$INFO_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundleDisplayName</key>
  <string>Nuphy Micro</string>
  <key>CFBundleIconFile</key>
  <string>NuphyMicro</string>
  <key>CFBundleShortVersionString</key>
  <string>$APP_VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUILD_VERSION</string>
  <key>CFBundleGitCommit</key>
  <string>$GIT_COMMIT</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>$MIN_SYSTEM_VERSION</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSInputMonitoringUsageDescription</key>
  <string>Nuphy Micro reads only the reserved keyboard usages needed for Codex Micro task selection and never records ordinary keystrokes.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Nuphy Micro selects the Terminal, Otty or iTerm tab associated with your task when you open it or long-press its Agent key.</string>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 Maige</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP_HELPERS/nuphy-hook-bridge"
codesign --force --sign - "$APP_BINARY"
codesign --force --sign - --requirements "=$DESIGNATED_REQUIREMENT" "$OUTPUT_APP"
codesign --verify --deep --strict "$OUTPUT_APP"

echo "$OUTPUT_APP"
