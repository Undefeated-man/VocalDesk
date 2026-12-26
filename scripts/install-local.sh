#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# This installer opts into the full local build. An explicit 0 is respected.
if [[ -f local.build.env ]]; then
    source ./local.build.env
fi
export VOCALDESK_CODESIGN_ID="${VOCALDESK_CODESIGN_ID:-}"
target=/Applications/VocalDesk.app
case "${VOCALDESK_PRIVATE:-1}" in
    1) ./scripts/build-app.sh --release --private --out "$target" ;;
    0) ./scripts/build-app.sh --release --out "$target" ;;
    *) printf 'VOCALDESK_PRIVATE must be 0 or 1.\n' >&2; exit 2 ;;
esac
codesign --verify --deep --strict --verbose=2 "$target"
printf 'Installed and verified %s\n' "$target"
