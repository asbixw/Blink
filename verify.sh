#!/bin/sh
# Exhaustive check that Blink's file list catches up with the disk. See .hermes/skills/verify-blink-freshness.
cd "$(dirname "$0")" || exit 2
SYNC=$(sed -n 's/^Sync commit: `\(.*\)`$/\1/p' .hermes/skills/verify-blink-freshness/SKILL.md)
CHANGED=$(git diff --name-only "$SYNC" -- Sources/BlinkCore/ChangeLedger.swift Sources/BlinkCore/IndexService.swift Sources/BlinkCore/FileIndex.swift Sources/CScan/cscan.c Sources/BlinkTests/ChangeModel.swift Sources/Blink/SearchPanel.swift)
[ -n "$CHANGED" ] && printf 'changed since the sync commit, compare with the coverage table:\n%s\n' "$CHANGED"
swift run BlinkTests verify
