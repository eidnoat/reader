#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: build-apple-rust.sh must run on macOS." >&2
  exit 1
fi

export PATH="$HOME/.cargo/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-16.0}"

PROFILE="${CARGO_PROFILE:-release}"
APPLE_TARGETS="${APPLE_RUST_TARGETS:-aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim}"

cd "$REPO_ROOT"

PROFILE_FLAG=()
TARGET_SUBDIR="debug"
if [[ "$PROFILE" == "release" ]]; then
  PROFILE_FLAG+=(--release)
  TARGET_SUBDIR="release"
fi

for target in $APPLE_TARGETS; do
  echo "Building reader-ffi staticlib for $target (profile=$PROFILE)..."
  cargo build "${PROFILE_FLAG[@]}" --target "$target" -p reader-ffi
done

GEN_DIR="$REPO_ROOT/apple/Generated"
HEADERS_DIR="$GEN_DIR/headers"
FRAMEWORKS_DIR="$REPO_ROOT/apple/Frameworks"
BUILD_DIR="$REPO_ROOT/apple/build"
mkdir -p "$GEN_DIR" "$HEADERS_DIR" "$FRAMEWORKS_DIR" "$BUILD_DIR"

HOST_BINDGEN_LIB=""
for candidate in aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim; do
  path="$REPO_ROOT/target/$candidate/$TARGET_SUBDIR/libreader_ffi.a"
  if [[ -f "$path" ]]; then
    HOST_BINDGEN_LIB="$path"
    break
  fi
done
if [[ -z "$HOST_BINDGEN_LIB" ]]; then
  echo "Error: no built libreader_ffi.a found" >&2
  exit 1
fi

echo "Generating UniFFI Swift bindings from $HOST_BINDGEN_LIB..."
TMP_SWIFT="$(mktemp -d)"
trap 'rm -rf "$TMP_SWIFT"' EXIT

cargo run --features bindgen-cli -p reader-ffi --bin uniffi-bindgen -- \
  generate --config "$REPO_ROOT/crates/reader-ffi/uniffi.toml" \
  --no-format --library "$HOST_BINDGEN_LIB" --language swift --out-dir "$TMP_SWIFT"

if [[ ! -s "$TMP_SWIFT/reader_ffi.swift" || ! -s "$TMP_SWIFT/reader_ffiFFI.h" ]]; then
  echo "Error: expected UniFFI Swift files missing in $TMP_SWIFT" >&2
  ls -la "$TMP_SWIFT" >&2
  exit 1
fi

cp "$TMP_SWIFT/reader_ffi.swift" "$GEN_DIR/reader_ffi.swift"
cp "$TMP_SWIFT/reader_ffiFFI.h" "$HEADERS_DIR/reader_ffiFFI.h"
if [[ -f "$TMP_SWIFT/reader_ffiFFI.modulemap" ]]; then
  cp "$TMP_SWIFT/reader_ffiFFI.modulemap" "$HEADERS_DIR/module.modulemap"
else
  cat > "$HEADERS_DIR/module.modulemap" <<'EOF'
module reader_ffiFFI {
    header "reader_ffiFFI.h"
    export *
}
EOF
fi

XCF_ARGS=()

MAC_ARM="$REPO_ROOT/target/aarch64-apple-darwin/$TARGET_SUBDIR/libreader_ffi.a"
MAC_X64="$REPO_ROOT/target/x86_64-apple-darwin/$TARGET_SUBDIR/libreader_ffi.a"
if [[ -f "$MAC_ARM" && -f "$MAC_X64" ]]; then
  MAC_UNIV="$BUILD_DIR/macos-universal/libreader_ffi.a"
  mkdir -p "$(dirname "$MAC_UNIV")"
  lipo -create "$MAC_ARM" "$MAC_X64" -output "$MAC_UNIV"
  XCF_ARGS+=(-library "$MAC_UNIV" -headers "$HEADERS_DIR")
elif [[ -f "$MAC_ARM" ]]; then
  XCF_ARGS+=(-library "$MAC_ARM" -headers "$HEADERS_DIR")
elif [[ -f "$MAC_X64" ]]; then
  XCF_ARGS+=(-library "$MAC_X64" -headers "$HEADERS_DIR")
fi

IOS_DEV="$REPO_ROOT/target/aarch64-apple-ios/$TARGET_SUBDIR/libreader_ffi.a"
if [[ -f "$IOS_DEV" ]]; then
  XCF_ARGS+=(-library "$IOS_DEV" -headers "$HEADERS_DIR")
fi

IOS_SIM_ARM="$REPO_ROOT/target/aarch64-apple-ios-sim/$TARGET_SUBDIR/libreader_ffi.a"
if [[ -f "$IOS_SIM_ARM" ]]; then
  XCF_ARGS+=(-library "$IOS_SIM_ARM" -headers "$HEADERS_DIR")
fi

if [[ "${#XCF_ARGS[@]}" -eq 0 ]]; then
  echo "Error: no libraries collected for ReaderFFI.xcframework" >&2
  exit 1
fi

OUT_XCF="$FRAMEWORKS_DIR/ReaderFFI.xcframework"
rm -rf "$OUT_XCF"
xcodebuild -create-xcframework "${XCF_ARGS[@]}" -output "$OUT_XCF"

echo "Built $OUT_XCF and Swift bindings in $GEN_DIR"
