# Notes for AI agents

Blink is a fast, native Mac search app that replaces Spotlight: apps, files, text inside files, photos, Chrome items and clipboard history. Read README.md first.

## Commands
- `./t.sh`: tests
- `./verify.sh`: exhaustive check that file changes are not missed
- `./install.sh`: build, sign and install on this Mac
- `./release.sh notes.md`: publish; raise both version numbers in Info.plist first

All of these need macOS with Swift; Blink can't be built on Linux. Without a Mac, push to a branch: GitHub builds and tests every push on macOS 15 and 26 (`.github/workflows/test.yml`). Read the result with `gh run list` and `gh run view --log-failed`, and merge into `main` only when it passes. Those runs check that the app starts, not how its window looks or behaves.

Publish only from the owner's Mac: the signing key lives there. A build signed with another key still installs, but macOS may ask people for their permissions again. Never commit a signing key.

## State on 1 January 2027
- Released: 1.2.3, with the Update button and the low-power work. Updates come from this repo's releases and must be undamaged, be Blink and be newer. They are deliberately not tied to the signing key.
- While the window is hidden, changes are handled every 2 to 10 minutes and the file list is saved about hourly. Opening the window catches up at once.
- Rough background averages from short samples: CPU 2.4% to 0.6%, power 18 to 10 mW.

## Next
1. Short background bursts are most of the remaining power use; see `Sources/BlinkCore/IndexService.swift`. Measure before and after.
2. Not tested by hand: another person's Mac, or any macOS except 27.
3. Not notarized, so macOS may warn new users. That needs a paid Apple Developer account.

## Rules
- Don't break existing features. New files must be findable by name almost immediately.
- Use plain language with the owner and don't hand them maintenance chores.
- Don't launch test copies carrying the quarantine mark; macOS shows warnings on the user's screen.
- The owner's Mac has Command Line Tools only: no Xcode, xcodebuild or XCTest.
