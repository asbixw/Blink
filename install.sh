#!/bin/sh
# Builds and replaces the installed copy.
set -e; cd "$(dirname "$0")"; ./build.sh
pkill -TERM -x Blink || true; for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Blink >/dev/null || break; sleep 0.5; done
rm -rf /Applications/Blink.app; ditto dist/Blink.app /Applications/Blink.app; open /Applications/Blink.app
