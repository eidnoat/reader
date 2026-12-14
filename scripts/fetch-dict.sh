#!/usr/bin/env bash
# Fetches ECDICT + Tatoeba sources and builds `dict.sqlite` for the vocabulary
# book. Shared by CI and local builds.
#
# Usage:
#   ./scripts/fetch-dict.sh                    # build into crates/reader-dict/assets
#   DICT_LIMIT=50000 ./scripts/fetch-dict.sh   # smaller database
#
# Environment:
#   DICT_DIR        Output directory (default: crates/reader-dict/assets)
#   DICT_LIMIT      Max headwords to keep (default: script's own default)
#   ECDICT_URL      Override the ECDICT CSV URL
#   TATOEBA_URL     Override the Tatoeba sentences URL ("" disables examples)
#   DICT_CACHE_DIR  Where downloads are cached (default: .cache/dict)
#
# The sources are large; CI caches both the downloads and the built database so
# this only runs for real when the inputs change.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DICT_DIR="${DICT_DIR:-$REPO_ROOT/crates/reader-dict/assets}"
DICT_CACHE_DIR="${DICT_CACHE_DIR:-$REPO_ROOT/.cache/dict}"

# ECDICT mirrors the CSV inside its repo and on GitHub releases. The release
# asset is a stable URL, which keeps CI reproducible.
ECDICT_URL="${ECDICT_URL:-https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv}"
TATOEBA_URL="${TATOEBA_URL:-}"

mkdir -p "$DICT_DIR" "$DICT_CACHE_DIR"

ECdict_CSV="$DICT_CACHE_DIR/ecdict.csv"
TATOEBA_TSV="$DICT_CACHE_DIR/tatoeba-eng.tsv"

download() {
  local url="$1" dest="$2"
  if [[ -s "$dest" ]]; then
    echo "Using cached $(basename "$dest")"
    return 0
  fi
  echo "Downloading $url"
  if ! curl -fSL --retry 3 --retry-delay 2 -o "$dest.part" "$url"; then
    rm -f "$dest.part"
    return 1
  fi
  mv "$dest.part" "$dest"
}

if [[ ! -s "$ECdict_CSV" ]]; then
  if ! download "$ECDICT_URL" "$ECdict_CSV"; then
    echo "warning: could not download ECDICT; skipping dictionary build." >&2
    echo "The vocabulary book will be disabled at runtime." >&2
    exit 0
  fi
fi

ARGS=(--ecdict "$ECdict_CSV" --out "$DICT_DIR/dict.sqlite")
if [[ -n "$TATOEBA_URL" ]] && download "$TATOEBA_URL" "$TATOEBA_TSV"; then
  ARGS+=(--tatoeba "$TATOEBA_TSV")
fi
if [[ -n "${DICT_LIMIT:-}" ]]; then
  ARGS+=(--limit "$DICT_LIMIT")
fi

python3 "$SCRIPT_DIR/build-dict.py" "${ARGS[@]}"

# A version marker lets the Android app skip re-extracting unchanged assets.
if [[ -f "$DICT_DIR/dict.sqlite.json" ]]; then
  python3 - "$DICT_DIR" <<'PY'
import json, pathlib, sys
base = pathlib.Path(sys.argv[1])
meta = json.loads((base / "dict.sqlite.json").read_text(encoding="utf-8"))
(base / "dict.version").write_text(meta.get("sha256", "unknown"), encoding="utf-8")
print("wrote dict.version =", meta.get("sha256", "")[:16], "...")
PY
fi

ls -lh "$DICT_DIR"
