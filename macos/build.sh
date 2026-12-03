#!/bin/bash
# Builds MacRemote.app — a menu bar app, ad-hoc signed.
#
# Usage: ./build.sh [output-dir]
set -euo pipefail

cd "$(dirname "$0")"
OUT="${1:-build}"
APP="$OUT/MacRemote.app"

rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -target arm64-apple-macos14.0 \
    -framework AppKit -framework CoreBluetooth -framework MediaPlayer \
    Sources/main.swift -o "$APP/Contents/MacOS/MacRemote"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>MacRemote</string>
	<key>CFBundleIdentifier</key>
	<string>com.example.macremote</string>
	<key>CFBundleName</key>
	<string>MacRemote</string>
	<key>CFBundleDisplayName</key>
	<string>MacRemote</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSBluetoothAlwaysUsageDescription</key>
	<string>Connects to your iPhone to control playback.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" 2>/dev/null || true
echo "built: $APP"
echo "run:   open $APP"
