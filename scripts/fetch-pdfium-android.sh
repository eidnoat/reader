#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PDFIUM_TAG="${PDFIUM_RELEASE_TAG:-chromium/8179}"
ABIS="${ANDROID_ABIS:-arm64-v8a armeabi-v7a x86_64}"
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

abi_to_asset() {
  case "$1" in
    arm64-v8a) echo "pdfium-android-arm64.tgz" ;;
    armeabi-v7a) echo "pdfium-android-arm.tgz" ;;
    x86_64) echo "pdfium-android-x64.tgz" ;;
    x86) echo "pdfium-android-x86.tgz" ;;
    *)
      echo "Unsupported ABI: $1" >&2
      return 1
      ;;
  esac
}

TAG_URL_ENCODED="${PDFIUM_TAG//\//%2F}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

for abi in $ABIS; do
  DEST_DIR="$REPO_ROOT/android/app/src/main/jniLibs/$abi"
  DEST_FILE="$DEST_DIR/libpdfium.so"
  if [[ -f "$DEST_FILE" && "$FORCE" != "true" ]]; then
    echo "PDFium already present for $abi: $DEST_FILE"
    continue
  fi
  if [[ -n "$CACHE_DIR" && "$FORCE" != "true" ]]; then
    CACHED_FILE="$CACHE_DIR/$TAG_URL_ENCODED/$abi/libpdfium.so"
    if [[ -f "$CACHED_FILE" ]]; then
      mkdir -p "$DEST_DIR"
      cp -p "$CACHED_FILE" "$DEST_FILE"
      echo "Restored cached PDFium ($PDFIUM_TAG) for $abi: $DEST_FILE ($(wc -c < "$DEST_FILE") bytes)"
      continue
    fi
  fi
  ASSET="$(abi_to_asset "$abi")"
  URL="https://github.com/bblanchon/pdfium-binaries/releases/download/${TAG_URL_ENCODED}/${ASSET}"
  echo "Downloading PDFium ($PDFIUM_TAG) for $abi from $URL ..."
  ARCHIVE="$TMP_DIR/$ASSET"
  curl -fSL --connect-timeout 20 --speed-time 30 --speed-limit 1024 --retry 4 --retry-delay 2 "$URL" -o "$ARCHIVE"
  EXTRACT_DIR="$TMP_DIR/extract-$abi"
  mkdir -p "$EXTRACT_DIR" "$DEST_DIR"
  tar -xzf "$ARCHIVE" -C "$EXTRACT_DIR"
  FOUND_SO="$(find "$EXTRACT_DIR" -name 'libpdfium.so' | head -n 1)"
  if [[ -z "$FOUND_SO" ]]; then
    echo "Error: libpdfium.so not found inside $ASSET" >&2
    exit 1
  fi
  cp "$FOUND_SO" "$DEST_FILE"
  if [[ -n "$CACHE_DIR" ]]; then
    mkdir -p "$CACHE_DIR/$TAG_URL_ENCODED/$abi"
    cp -p "$DEST_FILE" "$CACHE_DIR/$TAG_URL_ENCODED/$abi/libpdfium.so"
  fi
  echo "Installed $DEST_FILE ($(wc -c < "$DEST_FILE") bytes)"
done
