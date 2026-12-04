#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DEV_SUFFIX=""
if [[ "${1:-}" == "--dev" ]]; then
  DEV_SUFFIX="-dev"
fi

CARGO_VERSION="$(grep -m1 '^version = ' "$REPO_ROOT/Cargo.toml" | sed -E 's/version = "([^"]+)"/\1/' || echo "0.1.0")"
CARGO_VERSION="${CARGO_VERSION%%-*}"

LATEST_TAG="$(git -C "$REPO_ROOT" tag -l "v[0-9]*.[0-9]*.[0-9]*" --sort=-v:refname | head -n1 || true)"
if [[ -n "$LATEST_TAG" ]]; then
  TAG_VERSION="${LATEST_TAG#v}"
  TAG_VERSION="${TAG_VERSION%%-*}"
  BASE_VERSION="$(printf '%s\n%s\n' "$CARGO_VERSION" "$TAG_VERSION" | sort -V | tail -n1)"
else
  BASE_VERSION="$CARGO_VERSION"
fi

BUILD_NUMBER="$(git -C "$REPO_ROOT" rev-list --count HEAD 2>/dev/null || echo "1")"
APP_VERSION="${BASE_VERSION}${DEV_SUFFIX}"

printf 'APP_VERSION=%s\nBUILD_NUMBER=%s\n' "$APP_VERSION" "$BUILD_NUMBER"
