#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: fetch-pdfium-apple.sh must run on macOS (xcodebuild required for xcframework)." >&2
  exit 1
fi

PDFIUM_TAG="${PDFIUM_RELEASE_TAG:-chromium/8179}"
CACHE_DIR="${PDFIUM_CACHE_DIR:-}"
FORCE=false

for arg in "$@"; do
  case "$arg" in
    --force) FORCE=true ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

TAG_URL_ENCODED="${PDFIUM_TAG//\//%2F}"
FRAMEWORKS_DIR="$REPO_ROOT/apple/Frameworks"
MACOS_DYLIB="$FRAMEWORKS_DIR/macos/libpdfium.dylib"
IOS_XCFRAMEWORK="$FRAMEWORKS_DIR/pdfium.xcframework"

if [[ -f "$MACOS_DYLIB" && -d "$IOS_XCFRAMEWORK" && "$FORCE" != "true" ]]; then
  echo "Apple PDFium artifacts already present in $FRAMEWORKS_DIR"
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

download_asset() {
  local asset="$1"
  local out="$2"
  local cached=""
  if [[ -n "$CACHE_DIR" && "$FORCE" != "true" ]]; then
    cached="$CACHE_DIR/$TAG_URL_ENCODED/$asset"
    if [[ -f "$cached" ]]; then
      cp -p "$cached" "$out"
      echo "Restored cached $asset ($PDFIUM_TAG)"
      return 0
    fi
  fi
  local url="https://github.com/bblanchon/pdfium-binaries/releases/download/${TAG_URL_ENCODED}/${asset}"
  echo "Downloading $asset ($PDFIUM_TAG) from $url ..."
  curl -fSL --connect-timeout 30 --speed-time 60 --speed-limit 1024 --retry 4 --retry-delay 3 "$url" -o "$out"
  if [[ -n "$CACHE_DIR" ]]; then
    mkdir -p "$CACHE_DIR/$TAG_URL_ENCODED"
    cp -p "$out" "$CACHE_DIR/$TAG_URL_ENCODED/$asset"
  fi
}

patch_framework_plist() {
  local fw_dir="$1"
  local platform_name="$2"
  python3 - "$fw_dir/Info.plist" "$platform_name" <<'PY'
import plistlib
import sys
from pathlib import Path

plist_path = Path(sys.argv[1])
platform_name = sys.argv[2]
data = {}
if plist_path.exists():
    with plist_path.open("rb") as f:
        try:
            data = plistlib.load(f)
        except Exception:
            data = {}

defaults = {
    "CFBundleDevelopmentRegion": "en",
    "CFBundleExecutable": "pdfium",
    "CFBundleIdentifier": "org.pdfium.pdfium",
    "CFBundleInfoDictionaryVersion": "6.0",
    "CFBundleName": "pdfium",
    "CFBundlePackageType": "FMWK",
    "CFBundleShortVersionString": "1.0",
    "CFBundleVersion": "8179",
    "MinimumOSVersion": "16.0",
    "CFBundleSupportedPlatforms": [platform_name],
}
for k, v in defaults.items():
    data.setdefault(k, v)
data["CFBundleExecutable"] = "pdfium"
data["CFBundlePackageType"] = "FMWK"
data["CFBundleSupportedPlatforms"] = [platform_name]

with plist_path.open("wb") as f:
    plistlib.dump(data, f, fmt=plistlib.FMT_XML)
PY
}

# 1. macOS universal dylib
mkdir -p "$FRAMEWORKS_DIR/macos"
MAC_TGZ="$TMP_DIR/pdfium-mac-univ.tgz"
download_asset "pdfium-mac-univ.tgz" "$MAC_TGZ"
MAC_EXTRACT="$TMP_DIR/mac"
mkdir -p "$MAC_EXTRACT"
tar -xzf "$MAC_TGZ" -C "$MAC_EXTRACT"
FOUND_MAC_DYLIB="$(find "$MAC_EXTRACT" -name 'libpdfium.dylib' | head -n 1)"
if [[ -z "$FOUND_MAC_DYLIB" ]]; then
  echo "Error: libpdfium.dylib not found inside pdfium-mac-univ.tgz" >&2
  exit 1
fi
cp "$FOUND_MAC_DYLIB" "$MACOS_DYLIB"
chmod 755 "$MACOS_DYLIB"
install_name_tool -id "@rpath/libpdfium.dylib" "$MACOS_DYLIB"
echo "Installed $MACOS_DYLIB ($(wc -c < "$MACOS_DYLIB") bytes)"

# 2. iOS device + simulator xcframework
IOS_DEV_TGZ="$TMP_DIR/pdfium-ios-device-arm64.tgz"
IOS_SIM_TGZ="$TMP_DIR/pdfium-ios-simulator-arm64.tgz"
download_asset "pdfium-ios-device-arm64.tgz" "$IOS_DEV_TGZ"
download_asset "pdfium-ios-simulator-arm64.tgz" "$IOS_SIM_TGZ"

IOS_DEV_DIR="$TMP_DIR/ios-dev"
IOS_SIM_DIR="$TMP_DIR/ios-sim"
mkdir -p "$IOS_DEV_DIR" "$IOS_SIM_DIR"
tar -xzf "$IOS_DEV_TGZ" -C "$IOS_DEV_DIR"
tar -xzf "$IOS_SIM_TGZ" -C "$IOS_SIM_DIR"

DEV_FW="$(find "$IOS_DEV_DIR" -maxdepth 3 -name 'pdfium.framework' -type d | head -n 1)"
SIM_FW="$(find "$IOS_SIM_DIR" -maxdepth 3 -name 'pdfium.framework' -type d | head -n 1)"
if [[ -z "$DEV_FW" || -z "$SIM_FW" ]]; then
  echo "Error: pdfium.framework missing in iOS archives (dev=$DEV_FW, sim=$SIM_FW)" >&2
  exit 1
fi

patch_framework_plist "$DEV_FW" "iPhoneOS"
patch_framework_plist "$SIM_FW" "iPhoneSimulator"
install_name_tool -id "@rpath/pdfium.framework/pdfium" "$DEV_FW/pdfium"
install_name_tool -id "@rpath/pdfium.framework/pdfium" "$SIM_FW/pdfium"

rm -rf "$IOS_XCFRAMEWORK"
xcodebuild -create-xcframework \
  -framework "$DEV_FW" \
  -framework "$SIM_FW" \
  -output "$IOS_XCFRAMEWORK"

echo "Installed $IOS_XCFRAMEWORK"
