#!/bin/sh
# Builds dist/Blink.app. After installing a new build, macOS asks for Full Disk Access again.
set -e; cd "$(dirname "$0")"
swift build -c release --product Blink
A=dist/Blink.app; rm -rf dist; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" dist/Blink.iconset
cp "$(swift build -c release --show-bin-path)/Blink" "$A/Contents/MacOS/"; cp Info.plist "$A/Contents/"
swift icon.swift dist/Blink.iconset && iconutil -c icns dist/Blink.iconset -o "$A/Contents/Resources/Blink.icns"; rm -rf dist/Blink.iconset
codesign --force --options runtime --entitlements Blink.entitlements -s - "$A"; codesign --verify --strict "$A" && echo "built $PWD/$A"
