# Blink

A fast search app for macOS that takes over ⌘Space and the F4 search key from Spotlight while it runs, and gives them back when it quits.

It searches apps, files, folders, settings, text inside documents and pictures, and clipboard history. Results are ranked by what you open most and most recently. The index stays on your Mac.

## Download

**[Download Blink.dmg](https://github.com/asbixw/Blink/releases/latest/download/Blink.dmg)**

Needs a Mac with Apple silicon (M1 or later) and macOS 15 or later. Only tested on macOS 27.

1. Open `Blink.dmg` and drag Blink into Applications.
2. Open Blink. macOS will say it can't verify the app, because Blink isn't registered with Apple. Click **Done**.
3. Go to System Settings → Privacy & Security, scroll down, click **Open Anyway** next to Blink, and confirm.
4. In Privacy & Security → Full Disk Access, turn on Blink so it can search all your files.

**Updates:** Blink looks for a new version once a day. When there is one, click **Update** in the search window or the menu-bar icon, and Blink replaces itself and opens again. Versions 1.0 and 1.1 don't have this, so download Blink once more to get it.

Only do step 3 for apps you trust. If you'd rather not, read the code and build it yourself.

Blink starts at login. You can turn that off, or quit Blink, from its lightning-bolt icon in the menu bar. Clipboard history can be paused or cleared there too.

## Privacy

The search index and clipboard history stay on your Mac, in `~/Library/Application Support/Blink`. Google and YouTube searches open in Chrome, or your default browser if you don't have Chrome. A pasted picture is sent to Google only when you press Return. Once a day Blink asks GitHub for the newest version number; nothing about you or your files is sent.

## Build it yourself

Needs Apple's Command Line Tools (`xcode-select --install`).

```sh
./install.sh
```

This builds Blink, signs it with a certificate created on your Mac, and puts it in Applications. A copy you built yourself can't install my updates, because they are signed with a different certificate; run `./install.sh` again instead.

## Keys

| Key | Action |
| --- | --- |
| ← → or Tab | Switch section |
| ⌘1 to ⌘9 | Jump to a section |
| ↑ ↓, Return | Choose and open |
| ⌘Return | Show in Finder |
| Right-click | Open With, Show in Finder, Copy Path, Share, Get Info, Move to Trash and more |
| ⌘V | Paste text, or a picture to ask Google about |

## Code

- `Sources/CScan`: the file-name index and matching, in C
- `Sources/BlinkCore`: indexing, ranking, document text, clipboard, in Swift
- `Sources/Blink`: the window and shortcuts
- `./t.sh`: runs the tests
- `./verify.sh`: checks every order in which file changes and rescans can overlap
- `./package.sh`: builds the download, `./release.sh notes.md` publishes it
