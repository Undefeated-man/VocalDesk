#!/bin/bash
set -euo pipefail
export LC_ALL=C

if [[ $# -gt 1 ]]; then printf 'Usage: %s [PATH.app]\n' "$0" >&2; exit 2; fi
app="${1:-$(dirname "$0")/../dist/VocalDesk.app}"
plist="$app/Contents/Info.plist"
forbidden='AudioHardwareCreateProcessTap|CATapDescription|ProcessTap|NSAudioCapture|SystemAudioCapture|ProcessAudioScanner|SilenceTrimmer|CaptureSession|CapturePopover|CaptureButton|startCapture'
fail() { printf 'Release audit failed: %s\n' "$*" >&2; exit 1; }
[[ -d "$app/Contents" && -f "$plist" ]] || fail "invalid bundle: $app"
name="$(plutil -extract CFBundleExecutable raw -o - "$plist")" || fail "invalid executable name"
[[ -n "$name" && "$name" != */* && -x "$app/Contents/MacOS/$name" ]] || fail "missing executable"
work="$(mktemp -d "${TMPDIR:-/tmp}/VocalDesk-audit.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Inspect complete tool output. Never treat a failed inspector or a SIGPIPE
# from an early grep match as a clean result.
inspect() {
    "$@" > "$work/report" || fail "could not run $*"
    if grep -Eo "$forbidden" "$work/report" > "$work/matches"; then
        sort -u "$work/matches" >&2
        fail "forbidden content in $*"
    else
        [[ $? == 1 ]] || fail "could not read audit output"
    fi
}
inspect plutil -p "$plist"
inspect nm -a "$app/Contents/MacOS/$name"
find "$app/Contents" -type f -print0 > "$work/files" || fail "cannot enumerate bundle"
while IFS= read -r -d '' file; do
    inspect strings -a "$file"
done < "$work/files"
printf 'Release audit passed: %s\n' "$app"
