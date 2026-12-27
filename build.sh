#!/bin/sh
# Builds dist/Blink.app, signed with a local certificate so macOS keeps its permissions across updates.
set -e; cd "$(dirname "$0")"
swift build -c release --product Blink
A=dist/Blink.app; rm -rf dist; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" dist/Blink.iconset
cp "$(swift build -c release --show-bin-path)/Blink" "$A/Contents/MacOS/"; cp Info.plist "$A/Contents/"
strip -Sx "$A/Contents/MacOS/Blink"   # no build paths in the shipped app
swift icon.swift dist/Blink.iconset && iconutil -c icns dist/Blink.iconset -o "$A/Contents/Resources/Blink.icns"; rm -rf dist/Blink.iconset
. ./signing.sh
codesign --force --options runtime --entitlements Blink.entitlements --keychain "$KC" -s "$ID" "$A"; restore_keychains; codesign --verify --strict "$A" && echo "built $PWD/$A"
