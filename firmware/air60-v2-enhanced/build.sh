#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QMK_DIR="${1:-$ROOT_DIR/../upstream/qmk_firmware}"
OUTPUT="${2:-$ROOT_DIR/build/NuphyMicro-Air60-V2-enhanced.bin}"
EXPECTED_QMK_COMMIT="f1856912d603800eaca227ae2e1c5c8548fdf261"
RF_PATCH="$ROOT_DIR/patches/rf-dynamic-status-interval.patch"
RF_SOURCE="keyboards/nuphy/air60_v2/ansi/rf.c"
NUPHYBAR_DIAGNOSTICS="${NUPHYBAR_DIAGNOSTICS:-yes}"

if [[ "$NUPHYBAR_DIAGNOSTICS" != "yes" && "$NUPHYBAR_DIAGNOSTICS" != "no" ]]; then
  echo "NUPHYBAR_DIAGNOSTICS must be yes or no" >&2
  exit 1
fi

SOURCE_BUILD_ID="$(
  cd "$ROOT_DIR"
  {
    printf 'NUPHYBAR_DIAGNOSTICS=%s\n' "$NUPHYBAR_DIAGNOSTICS"
    find keymap src patches -type f -print | LC_ALL=C sort | while IFS= read -r source_file; do
      shasum -a 256 "$source_file"
    done
  } | shasum -a 256 | cut -c1-8
)"

if [[ -x /opt/homebrew/opt/arm-gcc-bin@8/bin/arm-none-eabi-gcc ]]; then
  export PATH="/opt/homebrew/opt/arm-gcc-bin@8/bin:$PATH"
fi

if ! git -C "$QMK_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  echo "not a QMK git checkout: $QMK_DIR" >&2
  exit 1
fi
if [[ "$(git -C "$QMK_DIR" rev-parse HEAD)" != "$EXPECTED_QMK_COMMIT" ]]; then
  echo "NuPhy QMK must be pinned to $EXPECTED_QMK_COMMIT" >&2
  exit 1
fi
if ! git -C "$QMK_DIR" diff --quiet -- "$RF_SOURCE"; then
  echo "refusing to patch a modified NuPhy RF source: $QMK_DIR/$RF_SOURCE" >&2
  exit 1
fi

KEYMAP_ROOT="$QMK_DIR/keyboards/nuphy/air60_v2/ansi/keymaps"
for generated_dir in "$KEYMAP_ROOT/nuphybar" "$KEYMAP_ROOT/nuphybar-src"; do
  if [[ -e "$generated_dir" && ! -f "$generated_dir/.nuphybar-generated" ]]; then
    echo "refusing to replace an unmanaged directory: $generated_dir" >&2
    exit 1
  fi
done

rf_patch_applied=false
cleanup() {
  local exit_status=$?
  if [[ "$rf_patch_applied" == true ]]; then
    git -C "$QMK_DIR" apply --reverse "$RF_PATCH" || exit_status=$?
  fi
  for generated_dir in "$KEYMAP_ROOT/nuphybar" "$KEYMAP_ROOT/nuphybar-src"; do
    if [[ -f "$generated_dir/.nuphybar-generated" ]]; then
      rm -rf "$generated_dir" || exit_status=$?
    fi
  done
  return "$exit_status"
}
trap cleanup EXIT

rm -rf "$KEYMAP_ROOT/nuphybar" "$KEYMAP_ROOT/nuphybar-src"
cp -R "$ROOT_DIR/keymap" "$KEYMAP_ROOT/nuphybar"
cp -R "$ROOT_DIR/src" "$KEYMAP_ROOT/nuphybar-src"

git -C "$QMK_DIR" apply "$RF_PATCH"
rf_patch_applied=true

make -C "$QMK_DIR" nuphy/air60_v2/ansi:nuphybar \
  NUPHYBAR_FIRMWARE_BUILD_ID="0x${SOURCE_BUILD_ID}u" \
  NUPHYBAR_DIAGNOSTICS="$NUPHYBAR_DIAGNOSTICS"
mkdir -p "$(dirname "$OUTPUT")"
cp "$QMK_DIR/.build/nuphy_air60_v2_ansi_nuphybar.bin" "$OUTPUT"
echo "$OUTPUT"
echo "firmwareBuildId=0x${SOURCE_BUILD_ID}"
echo "diagnostics=$NUPHYBAR_DIAGNOSTICS"
