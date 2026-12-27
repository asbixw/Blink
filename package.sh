#!/bin/sh
# Builds dist/Blink.dmg for sharing. Apple silicon only: the matching code uses NEON.
set -e; cd "$(dirname "$0")"; ./build.sh
S=$(mktemp -d); trap 'rm -rf "$S"' EXIT
ditto dist/Blink.app "$S/Blink.app"; ln -s /Applications "$S/Applications"
hdiutil create -quiet -ov -volname Blink -srcfolder "$S" -format UDZO dist/Blink.dmg; echo "packaged $PWD/dist/Blink.dmg"
