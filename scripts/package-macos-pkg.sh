#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: package-macos-pkg.sh must run on macOS." >&2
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
trap 'rm -rf "$WORK_DIR"' EXIT

PAYLOAD_ROOT="$WORK_DIR/payload_root"
STAGED_APP="$PAYLOAD_ROOT/Reader.app"
mkdir -p "$PAYLOAD_ROOT"
ditto "$APP_PATH" "$STAGED_APP"

# Ad-hoc sign embedded dylibs and app bundle so Apple Silicon runs cleanly without Gatekeeper quarantine issues on local/self-installed pkg.
codesign --force --sign - "$STAGED_APP/Contents/Frameworks/libpdfium.dylib"
codesign --force --deep --sign - "$STAGED_APP"

COMPONENT_PLIST="$WORK_DIR/component.plist"
pkgbuild --analyze --root "$PAYLOAD_ROOT" "$COMPONENT_PLIST" >/dev/null 2>&1 || true
python3 - "$COMPONENT_PLIST" <<'PY'
import plistlib
import sys
from pathlib import Path

p = Path(sys.argv[1])
items = [{
    "RootRelativeBundlePath": "Reader.app",
    "BundleIsRelocatable": False,
    "BundleHasStrictIdentifier": True,
    "BundleIsVersionChecked": True,
    "BundleOverwriteAction": "upgrade",
}]
with p.open("wb") as f:
    plistlib.dump(items, f, fmt=plistlib.FMT_XML)
PY

COMPONENT_PKG="$WORK_DIR/ReaderComponent.pkg"
pkgbuild \
  --root "$PAYLOAD_ROOT" \
  --component-plist "$COMPONENT_PLIST" \
  --install-location "/Applications" \
  --identifier "com.eidnoat.reader.macos" \
  --version "$VERSION" \
  "$COMPONENT_PKG"

DIST_XML="$WORK_DIR/distribution.xml"
cat > "$DIST_XML" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Reader</title>
    <organization>com.eidnoat</organization>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64" />
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true" />
    <volume-check>
        <allowed-os-versions>
            <os-version min="14.0" />
        </allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="default">
            <line choice="com.eidnoat.reader.macos" />
        </line>
    </choices-outline>
    <choice id="default" />
    <choice id="com.eidnoat.reader.macos" visible="false">
        <pkg-ref id="com.eidnoat.reader.macos" />
    </choice>
    <pkg-ref id="com.eidnoat.reader.macos" version="$VERSION" onConclusion="none">ReaderComponent.pkg</pkg-ref>
</installer-gui-script>
EOF

FINAL_PKG="$OUT_DIR/Reader-${VERSION}-macos-universal.pkg"
rm -f "$FINAL_PKG"
productbuild \
  --distribution "$DIST_XML" \
  --package-path "$WORK_DIR" \
  "$FINAL_PKG"

echo "=== Verifying built macOS installer pkg: $FINAL_PKG ==="
ls -lh "$FINAL_PKG"
installer -pkginfo -pkg "$FINAL_PKG"
pkgutil --payload-files "$FINAL_PKG" | grep -E 'Reader\.app(/Contents/(MacOS/Reader|Frameworks/libpdfium\.dylib|Resources/reader_bridge/bridge\.js))?$'
