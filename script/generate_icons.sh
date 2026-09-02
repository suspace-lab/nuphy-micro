#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESOURCE_DIR="$ROOT_DIR/Sources/AgentLightApp/Resources"
STAGE_DIR="$(mktemp -d /tmp/NuphyMicro-icons.XXXXXX)"
ICONSET_DIR="$STAGE_DIR/NuphyMicro.iconset"
SOURCE_PNG="$(mktemp /tmp/NuphyMicro-icon.XXXXXX).png"
trap 'rm -rf "$STAGE_DIR" "$SOURCE_PNG"' EXIT

mkdir -p "$RESOURCE_DIR" "$ICONSET_DIR"
mkdir -p "$STAGE_DIR/swift-module-cache"
SWIFT_MODULECACHE_PATH="$STAGE_DIR/swift-module-cache" \
CLANG_MODULE_CACHE_PATH="$STAGE_DIR/swift-module-cache" \
swift "$ROOT_DIR/script/prepare_app_icon.swift" \
  "$ROOT_DIR/Design/NuphyMicroAppIcon-script-v8.png" \
  "$SOURCE_PNG"

for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$SOURCE_PNG" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
  doubled=$((size * 2))
  sips -z "$doubled" "$doubled" "$SOURCE_PNG" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET_DIR" -o "$RESOURCE_DIR/NuphyMicro.icns"
SWIFT_MODULECACHE_PATH="$STAGE_DIR/swift-module-cache" \
CLANG_MODULE_CACHE_PATH="$STAGE_DIR/swift-module-cache" \
swift "$ROOT_DIR/script/prepare_menu_bar_icon.swift" \
  "$RESOURCE_DIR/NuphyMicroMenuBarIcon.png"
