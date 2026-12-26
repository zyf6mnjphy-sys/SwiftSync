#!/bin/bash
# Build an ad hoc Apple Silicon bundle in a fresh destination. Never install or launch it.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 1 || "${1:-}" != /*.app || -e "$1" || -L "$1" ]]; then
    echo "Expected a new absolute path ending in .app" >&2
    exit 2
fi
[[ "$(uname -s)" == Darwin ]] || { echo "A macOS runner is required" >&2; exit 1; }
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

name=SwiftSync
destination="$1"
parent="$(dirname "$destination")"
mkdir -p "$parent"
stage="$(mktemp -d "$parent/.$name.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/$name.app"
bin="$app/Contents/MacOS"
resources="$app/Contents/Resources"
mkdir -p "$bin" "$resources"

swift build --arch arm64 -c release --product "$name"
products="$(swift build --arch arm64 -c release --show-bin-path)"
install -m 755 "$products/$name" "$bin/$name"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.personal.swiftsync</string>
    <key>CFBundleName</key><string>SwiftSync</string>
    <key>CFBundleDisplayName</key><string>SwiftSync</string>
    <key>CFBundleExecutable</key><string>SwiftSync</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleIconFile</key><string>SwiftSync</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")" == "$name" ]]

iconset="$stage/AppIcon.iconset"
mkdir -p "$iconset"
swift scripts/generate_icon.swift "$iconset"
iconutil -c icns "$iconset" -o "$resources/SwiftSync.icns"

codesign --force --sign - --timestamp=none --options runtime "$app"
codesign --verify --deep --strict "$app"
for binary in "$bin"/*; do
    [[ "$(lipo -archs "$binary")" == arm64 ]] || { echo "Unexpected architecture" >&2; exit 1; }
done
mv "$app" "$destination"
printf 'Built %s\n' "$destination"
