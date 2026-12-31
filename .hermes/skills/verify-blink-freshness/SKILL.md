---
name: verify-blink-freshness
description: Use when changing how Blink follows disk changes (ChangeLedger, rescans, cs_sync_dir). Checks every order of events.
---

# Verify that Blink's file list catches up with the disk

**Property:** once every change is reported or known to be lost, and nothing is left to read, the file list matches the disk.
**Harm if it breaks:** search silently misses a new file or offers a deleted one, often until Blink is reopened.

## When to use it

Run it when a change touches anything in this table, or when `verify.sh` says a covered file changed.

| Step in `ChangeModel.swift` | Code |
| --- | --- |
| `report`, `lose` | `ChangeLedger.report`, called by the FSEvents callback in `IndexService.watch` |
| `scanBegin`, `scanEnd` | `ChangeLedger.beginScan` and `endScan` in `IndexService.scan` |
| `scanRead` | `cs_scan` in `cscan.c` |
| `syncBegin` | `ChangeLedger.take` in `IndexService.drain` |
| `syncRead`, `syncApply` | `sync_dir` in `cscan.c`, under the `sm` lock |
| `trashRead`, `trashApply` | `SearchPanel.moveToTrash`, which calls `FileIndex.sync` from outside the queue |

The model calls the app's own `ChangeLedger`. `scan` and `drain` run only on the serial `work` queue, which `Queue` stands for.

## Run it

```sh
./verify.sh
```

It needs only Apple's Command Line Tools and takes under a minute. It visits every reachable state, checks that three planted
mistakes are caught, and compares `FileIndex.sync` with a fresh scan on 300 random folder trees on the real disk.

## Reading a failure

- **"a settled list always matches the disk" fails:** the line above it lists the shortest order of events that leaves the list
  wrong. Follow it through the table. If the app can really do each step in that order, it is a bug: report it and fix the code,
  not the property. If it cannot, a step no longer describes its code: fix the step.
- **"the check catches ..." fails:** the model can no longer fail. Do not trust a pass until this is fixed.
- **"300 random trees" or "swapped" fails:** `sync_dir` is wrong; the message names the extra and missing files.

## Bounds

Two folders, at most three changes in total, one Move to Trash at a time, any order. Not covered: whether macOS reports or
flags every change; how soon changes are read (at once when the window opens,
otherwise together after two to ten minutes; `catchUp` waits a minute between rescans and `later` retries); two
swapped folders whose modification dates match to the second; clipboard, contents and search ranking.

## When a change is intended

Update the model step and the table together, and plant a mistake for each new rule. Run `./verify.sh`. Move the sync commit
forward only after confirming that every row still describes the code at the new commit.

Sync commit: `5da5409c4f4e14287ca7022b3c6f0ed3a4f43597`
