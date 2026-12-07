#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: package-macos-dmg.sh must run on macOS." >&2
  exit 1
fi

APP_PATH="${1:-}"
VERSION="${2:-}"
OUT_DIR="${3:-$REPO_ROOT/dist}"

if [[ -z "$VERSION" ]]; then
  VERSION="$(grep -m1 '^version = ' "$REPO_ROOT/Cargo.toml" | sed -E 's/version = "([^"]+)"/\1/' || true)"
  VERSION="${VERSION:-0.1.0}"
fi

if [[ -z "$APP_PATH" || ! -d "$APP_PATH" ]]; then
  echo "Usage: $0 <path-to-Reader.app> [version] [out-dir]" >&2
  exit 2
fi

if [[ ! -x "$APP_PATH/Contents/MacOS/Reader" ]]; then
  echo "Error: missing main binary $APP_PATH/Contents/MacOS/Reader" >&2
  exit 1
fi

if [[ ! -f "$APP_PATH/Contents/Frameworks/libpdfium.dylib" ]]; then
  echo "Error: missing embedded PDFium at $APP_PATH/Contents/Frameworks/libpdfium.dylib" >&2
  exit 1
fi

if [[ ! -f "$APP_PATH/Contents/Resources/reader_bridge/bridge.js" ]]; then
  echo "Error: missing reader_bridge/bridge.js inside bundle Resources" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
WORK_DIR="$(mktemp -d)"
RW_MOUNT="$WORK_DIR/rw_mnt"
MOUNT_POINT="$WORK_DIR/mnt"

cleanup() {
  for mnt in "$RW_MOUNT" "$MOUNT_POINT"; do
    if mount | grep -q "on $mnt "; then
      hdiutil detach "$mnt" -quiet || hdiutil detach "$mnt" -force -quiet || true
    fi
  done
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

DMG_ROOT="$WORK_DIR/dmg_root"
STAGED_APP="$DMG_ROOT/Reader.app"
mkdir -p "$DMG_ROOT"
ditto "$APP_PATH" "$STAGED_APP"

# Ad-hoc sign embedded dylibs and app bundle so Apple Silicon runs cleanly.
codesign --force --sign - "$STAGED_APP/Contents/Frameworks/libpdfium.dylib"
codesign --force --deep --sign - "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

FINAL_DMG="$OUT_DIR/Reader-${VERSION}-macos-universal.dmg"
rm -f "$FINAL_DMG"
STAGE_KB="$(du -sk "$STAGED_APP" | awk '{print $1}')"
DMG_MB=$(( (STAGE_KB * 15 / 10 / 1024) + 128 ))
RW_DMG="$WORK_DIR/rw.dmg"
echo "Packaging macOS DMG (staged=${STAGE_KB}KB, rw_size=${DMG_MB}MB)..."
hdiutil create \
  -size "${DMG_MB}m" \
  -fs HFS+ \
  -volname "Reader" \
  -type UDIF \
  -ov \
  "$RW_DMG"
mkdir -p "$RW_MOUNT"
hdiutil attach "$RW_DMG" -readwrite -noverify -noautoopen -nobrowse -mountpoint "$RW_MOUNT"
ditto "$STAGED_APP" "$RW_MOUNT/Reader.app"
# Standard drag-and-drop Applications symlink inside the DMG.
ln -s /Applications "$RW_MOUNT/Applications"
sync
hdiutil detach "$RW_MOUNT" -quiet || { sleep 2; hdiutil detach "$RW_MOUNT" -force -quiet; }
hdiutil convert "$RW_DMG" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -o "$FINAL_DMG"

echo "=== Verifying built macOS DMG: $FINAL_DMG ==="
ls -lh "$FINAL_DMG"
hdiutil verify "$FINAL_DMG"

mkdir -p "$MOUNT_POINT"
hdiutil attach "$FINAL_DMG" -readonly -nobrowse -mountpoint "$MOUNT_POINT"
test -x "$MOUNT_POINT/Reader.app/Contents/MacOS/Reader"
test -f "$MOUNT_POINT/Reader.app/Contents/Frameworks/libpdfium.dylib"
test -f "$MOUNT_POINT/Reader.app/Contents/Resources/reader_bridge/bridge.js"
test -L "$MOUNT_POINT/Applications"
hdiutil detach "$MOUNT_POINT" -quiet
