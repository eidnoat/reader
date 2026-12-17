#!/usr/bin/env bash
# Builds everything the extension needs that is not checked in.
#
# `dict-data.js` is generated from `crates/reader-dict/assets/dict.sqlite`,
# which is itself a build artifact (see scripts/fetch-dict.sh). Both are
# intentionally ignored by git to keep the repository small.
#
# Usage (from the repository root):
#   ./extension/scripts/build.sh          # build the dictionary index
#   SKIP_FETCH=1 ./extension/scripts/build.sh   # assume dict.sqlite exists
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DICT_SQLITE="$REPO_ROOT/crates/reader-dict/assets/dict.sqlite"

if [[ ! -f "$DICT_SQLITE" ]]; then
  if [[ "${SKIP_FETCH:-0}" == "1" ]]; then
    echo "error: $DICT_SQLITE is missing and SKIP_FETCH=1" >&2
    exit 1
  fi
  echo "dict.sqlite not found; building it (this downloads ~90 MB once)"
  (cd "$REPO_ROOT" && ./scripts/fetch-dict.sh)
fi

python3 "$SCRIPT_DIR/build-icons.py"
python3 "$SCRIPT_DIR/build-dict-index.py"

echo
echo "Extension is ready to load: chrome://extensions -> Load unpacked -> extension/"
