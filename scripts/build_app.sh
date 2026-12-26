#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release -Xswiftc -warnings-as-errors
BIN_DIR="$(swift build -c release --show-bin-path)"
mkdir -p dist
STAGING="$(mktemp -d "$PWD/dist/.package-XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/SwiftSync.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$STAGING/SwiftSync.iconset"
cp "$BIN_DIR/SwiftSync" "$APP/Contents/MacOS/SwiftSync"

swift scripts/generate_icon.swift "$STAGING/SwiftSync.iconset"
iconutil -c icns "$STAGING/SwiftSync.iconset" -o "$APP/Contents/Resources/SwiftSync.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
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

existing="/Applications/SwiftSync.app"
if [[ ! -e "$existing" && -d dist/SwiftSync.app ]]; then existing="$PWD/dist/SwiftSync.app"; fi
# Older checkouts used a per-app override. Prefer the shared signing configuration.
if [[ -z "${MAC_TOOLS_SIGN_IDENTITY:-}" && -n "${SWIFTSYNC_SIGN_IDENTITY:-}" ]] &&
   ! defaults read com.personal.toolhub SigningIdentitySHA1 >/dev/null 2>&1; then
    export MAC_TOOLS_SIGN_IDENTITY="$SWIFTSYNC_SIGN_IDENTITY"
fi
bash ./sign-mac-app.sh "$APP" "$existing" --options runtime --timestamp=none
plutil -lint "$APP/Contents/Info.plist"
rm -rf dist/SwiftSync.app
mv "$APP" dist/SwiftSync.app
printf 'Built and verified: %s/dist/SwiftSync.app\n' "$PWD"
