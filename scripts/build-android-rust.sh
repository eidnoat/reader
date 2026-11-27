#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

export PATH="$HOME/.cargo/bin:$PATH"

ABIS="${ANDROID_ABIS:-arm64-v8a armeabi-v7a x86_64}"
PROFILE="${CARGO_PROFILE:-release}"
MIN_API="${ANDROID_MIN_API:-26}"
JNI_OUT="$REPO_ROOT/android/app/src/main/jniLibs"
KT_OUT="$REPO_ROOT/android/app/src/main/java"

cd "$REPO_ROOT"

mkdir -p "$JNI_OUT" "$KT_OUT"

PROFILE_ARGS=()
if [[ "$PROFILE" == "release" ]]; then
  PROFILE_ARGS+=(--release)
fi

NDK_ARGS=(-P "$MIN_API" -o "$JNI_OUT")
FIRST_ABI=""
for abi in $ABIS; do
  NDK_ARGS+=(-t "$abi")
  if [[ -z "$FIRST_ABI" ]]; then
    FIRST_ABI="$abi"
  fi
done

if [[ -z "$FIRST_ABI" ]]; then
  echo "Error: ANDROID_ABIS cannot be empty" >&2
  exit 2
fi

echo "Building reader-ffi for ABIs: $ABIS (profile=$PROFILE, minSdk=$MIN_API)"
cargo ndk "${NDK_ARGS[@]}" build "${PROFILE_ARGS[@]}" -p reader-ffi

HOST_SO="$JNI_OUT/$FIRST_ABI/libreader_ffi.so"
if [[ ! -f "$HOST_SO" ]]; then
  echo "Error: compiled library missing at $HOST_SO" >&2
  exit 1
fi

echo "Generating UniFFI Kotlin bindings from $HOST_SO ..."
rm -rf "$KT_OUT/uniffi"
cargo run --features bindgen-cli -p reader-ffi --bin uniffi-bindgen -- \
  generate --config "$REPO_ROOT/crates/reader-ffi/uniffi.toml" \
  --no-format --library "$HOST_SO" --language kotlin --out-dir "$KT_OUT"

GENERATED_KT="$KT_OUT/uniffi/reader_ffi/reader_ffi.kt"
if [[ ! -s "$GENERATED_KT" ]]; then
  echo "Error: UniFFI did not generate expected Kotlin bindings at $GENERATED_KT" >&2
  exit 1
fi

echo "Rust Android build and UniFFI binding generation complete."
