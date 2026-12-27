# Blink

A fast search app for macOS that takes over ⌘Space and the F4 search key from Spotlight while it runs, and gives them back when it quits.

It searches apps, files, folders, settings, text inside documents and pictures, and clipboard history. Results are ranked by what you open most and most recently. The index stays on your Mac.

## Install

Needs macOS 15 or later and Apple's Command Line Tools (`xcode-select --install`). Only tested on Apple silicon with macOS 27.

```sh
./install.sh
```

This builds Blink, signs it with a certificate created on your Mac, and puts it in Applications. Then turn on Blink in System Settings → Privacy & Security → Full Disk Access.

## Keys

| Key | Action |
| --- | --- |
| ← → or Tab | Switch section |
| ⌘1 to ⌘9 | Jump to a section |
| ↑ ↓, Return | Choose and open |
| ⌘Return | Show in Finder |
| Right-click | Open With, Show in Finder, Copy Path, Share, Get Info, Move to Trash and more |
| ⌘V | Paste text, or a picture to ask Google about |

Google and YouTube searches open in Chrome and need the internet. A pasted picture is sent to Google only when you press Return.

## Code

- `Sources/CScan`: the file-name index and matching, in C
- `Sources/BlinkCore`: indexing, ranking, document text, clipboard, in Swift
- `Sources/Blink`: the window and shortcuts
- `./t.sh`: runs the tests
