#!/bin/sh
# Publishes the version in Info.plist: ./release.sh notes.md
# Installed copies find it through its tag, so the tag always comes from Info.plist. They only accept
# the signing key in ~/Library/Application Support/Blink-signing: keep a backup of that folder.
set -e; cd "$(dirname "$0")"; [ -f "$1" ] || { echo "usage: ./release.sh notes.md"; exit 2; }
V=$(sed -n 's/.*CFBundleShortVersionString<\/key><string>\([^<]*\).*/\1/p' Info.plist)
[ -z "$(git status --porcelain)" ] || { echo "commit your changes first"; exit 1; }
gh release view "v$V" --repo asbixw/Blink >/dev/null 2>&1 && { echo "$V is already published; raise the version in Info.plist"; exit 1; }
./t.sh | grep -q ' 0 failed' || { echo "tests failed"; exit 1; }
./package.sh; git push -q origin main
gh release create "v$V" dist/Blink.dmg --repo asbixw/Blink --target "$(git rev-parse HEAD)" --title "Blink $V" --notes-file "$1"
