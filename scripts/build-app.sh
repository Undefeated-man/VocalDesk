#!/bin/bash
set -euo pipefail

usage() { printf 'Usage: %s [--release|--debug] [--private] [--version X.Y.Z] [--out PATH.app]\n' "$0"; }
configuration=release
version=0.4.0
private=0
target=""
while (( $# )); do
    case "$1" in
        --release|--debug) configuration="${1#--}" ;;
        --private) private=1 ;;
        --version)
            if [[ $# -lt 2 || ! "$2" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then usage >&2; exit 2; fi
            version="${2#v}"
            shift ;;
        --out)
            if [[ $# -lt 2 || "$2" != *.app || "$2" == -* ]]; then usage >&2; exit 2; fi
            target="$2"
            if [[ "$target" != /* ]]; then target="$PWD/$target"; fi
            shift ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

cd "$(dirname "$0")/.."
# A release must stay public even in a shell used for local development.
if [[ "$private" == 1 ]]; then
    export VOCALDESK_PRIVATE=1
    scratch=.build-private
    target="${target:-$PWD/dist/VocalDesk-Local.app}"
else
    unset VOCALDESK_PRIVATE
    scratch=.build
    target="${target:-$PWD/dist/VocalDesk.app}"
fi
if [[ -L "$target" ]] || { [[ -e "$target" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$target/Contents/Info.plist" 2>/dev/null || true)" != com.vocaldesk.app ]]; }; then
    printf 'Refusing to replace an unrelated destination: %s\n' "$target" >&2
    exit 1
fi
args=(-c "$configuration" --scratch-path "$scratch")
if [[ -n "${CODEX_SANDBOX:-}" ]]; then
    export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/$scratch/clang-cache}"
    export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$PWD/$scratch/swift-cache}"
    args+=(--disable-sandbox --manifest-cache local)
    # dsymutil cannot create a symbol bundle inside the restricted build host.
    if [[ "$configuration" == release ]]; then args+=(-debug-info-format none); fi
fi
swift build "${args[@]}" --product VocalDeskApp
bin="$(swift build "${args[@]}" --show-bin-path)"

parent="$(dirname "$target")"
mkdir -p "$parent"
stage="$(mktemp -d "$parent/.VocalDesk.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/VocalDesk.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
install -m 755 "$bin/VocalDeskApp" "$contents/MacOS/VocalDeskApp"

swift scripts/generate-icon.swift "$stage/AppIcon.iconset"
icon="$contents/Resources/AppIcon.icns"
if ! iconutil --convert icns "$stage/AppIcon.iconset" --output "$icon" 2>"$stage/iconutil.log"; then
    printf 'iconutil failed, assembling ICNS from the generated PNGs.\n' >&2
    swift scripts/generate-icon.swift "$stage/AppIcon.iconset" "$icon"
fi

cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.vocaldesk.app</string>
    <key>CFBundleName</key><string>VocalDesk</string>
    <key>CFBundleDisplayName</key><string>VocalDesk</string>
    <key>CFBundleExecutable</key><string>VocalDeskApp</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>4</string>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>VocalDesk 需要使用麦克风录制人声和测量音频设备的往返延迟。</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>VocalDesk 工程</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSTypeIsPackage</key><true/>
            <key>CFBundleTypeExtensions</key><array><string>vocaldesk</string></array>
            <key>LSItemContentTypes</key><array><string>com.vocaldesk.project</string></array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.vocaldesk.project</string>
            <key>UTTypeDescription</key><string>VocalDesk 工程</string>
            <key>UTTypeConformsTo</key><array><string>com.apple.package</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>vocaldesk</string></array></dict>
        </dict>
    </array>
</dict>
</plist>
PLIST
plutil -insert CFBundleShortVersionString -string "$version" "$contents/Info.plist"
if [[ "$private" == 1 ]]; then
    plutil -insert NSAudioCaptureUsageDescription -string "VocalDesk 需要录制所选音源的声音，用于制作伴奏轨。" "$contents/Info.plist"
fi
plutil -lint "$contents/Info.plist"

identity="${VOCALDESK_CODESIGN_ID:-}"
if [[ -z "$identity" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep '"VocalDesk Local Dev"' >/dev/null; then
        identity="VocalDesk Local Dev"
    else
        identity="-"
    fi
fi
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"

# Stage on the destination volume. RENAME_SWAP exchanges two complete bundles
# atomically. The EXIT trap then removes the old bundle at the staging path.
swift - "$app" "$target" <<'SWIFT'
import Darwin
let source = CommandLine.arguments[1], destination = CommandLine.arguments[2]
let flags = access(destination, F_OK) == 0 ? RENAME_SWAP : RENAME_EXCL
if renamex_np(source, destination, UInt32(flags)) != 0 {
    perror("Replacing VocalDesk.app")
    exit(1)
}
SWIFT
printf 'Built %s (%s)\n' "$target" "$configuration"
