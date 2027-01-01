import AppKit
import BlinkCore
import Carbon.HIToolbox
import IOKit.hidsystem
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let index = IndexService(), updates = Updates()
  private(set) lazy var panel: SearchPanel = {
    let p = SearchPanel(engine: SearchEngine(index: index), updates: updates)
    p.onPresent = { [weak self] in self?.clips?.pollNow() }
    return p
  }()
  private var item: NSStatusItem!, statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: ""), clips: ClipboardWatcher?

  func applicationDidFinishLaunching(_ n: Notification) {
    let same = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != .current }
    if !same.isEmpty { NSApp.terminate(nil); return }
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Blink")
    let m = NSMenu(); m.delegate = self; m.autoenablesItems = false; statusLine.isEnabled = false
    m.addItem(withTitle: "Search…", action: #selector(show), keyEquivalent: " ").keyEquivalentModifierMask = .command
    m.addItem(.separator()); m.addItem(statusLine)
    m.addItem(withTitle: "Full Disk Access…", action: #selector(openAccess), keyEquivalent: "")
    m.addItem(withTitle: "Pause Clipboard History", action: #selector(toggleClips), keyEquivalent: "")
    m.addItem(withTitle: "Clear Clipboard History", action: #selector(clearClips), keyEquivalent: "")
    m.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
    m.addItem(withTitle: updates.title, action: #selector(update), keyEquivalent: "")
    m.addItem(.separator()); m.addItem(withTitle: "Quit Blink (⌘Space returns to Spotlight)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    m.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
    item.menu = m
    // Standard editing shortcuts need a main menu even in a menu-bar app.
    let main = NSMenu(), e = NSMenuItem(), em = NSMenu(title: "Edit"); main.addItem(e); e.submenu = em
    em.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z"); em.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    em.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"); em.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"); NSApp.mainMenu = main

    if !UserDefaults.standard.bool(forKey: "setup") { UserDefaults.standard.set(true, forKey: "setup"); try? SMAppService.mainApp.register() }
    HotKey.takeCommandSpace { [weak self] in self?.panel.toggle() }
    updates.start(); index.start(); if let c = index.clipboard { clips = ClipboardWatcher(store: c); clips?.start() }
    signal(SIGTERM, SIG_IGN); let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); s.setEventHandler { NSApp.terminate(nil) }; s.resume(); term = s
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(readerWaiting), name: IndexService.wantSnapshot, object: nil, suspensionBehavior: .deliverImmediately)
    if CommandLine.arguments.contains("--show") { show() }
  }
  private var term: DispatchSourceSignal?
  func applicationWillTerminate(_ n: Notification) { guard item != nil else { return }; HotKey.giveBack(); index.shutdown() }
  func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { panel.present(); return false }
  func menuNeedsUpdate(_ m: NSMenu) {
    statusLine.title = index.status
    m.items.first { $0.action == #selector(openAccess) }?.isHidden = IndexService.hasFullDiskAccess
    if let u = m.items.first(where: { $0.action == #selector(update) }) { u.title = updates.title; u.isEnabled = !updates.working }
    m.items.first { $0.action == #selector(toggleClips) }?.state = clips?.paused == true ? .on : .off
    m.items.first { $0.action == #selector(toggleLogin) }?.state = SMAppService.mainApp.status == .enabled ? .on : .off
  }
  /// blink://search?q=words&in=clipboard
  func application(_ a: NSApplication, open urls: [URL]) {
    guard let u = urls.first, let c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return }
    if u.host == "bench" { panel.benchmark(); return }
    func v(_ n: String) -> String { c.queryItems?.first { $0.name == n }?.value ?? "" }
    panel.present(query: v("q"), scope: Scope.allCases.first { $0.title.lowercased() == v("in").lowercased() } ?? .all)
  }
  @objc func readerWaiting() { index.saveForReader { DistributedNotificationCenter.default().postNotificationName(IndexService.snapshotReady, object: nil, deliverImmediately: true) } }
  @objc func show() { panel.present() }
  @objc func update() { updates.press() }
  @objc func openAccess() { NSWorkspace.shared.open(URL(string: Links.fullDisk)!) }
  @objc func toggleClips() { clips?.paused.toggle() }
  @objc func clearClips() { index.clipboard?.clear() }
  @objc func toggleLogin() { let s = SMAppService.mainApp; if s.status == .enabled { try? s.unregister() } else { try? s.register() } }
}

enum Links {
  static let fullDisk = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
  static let update = "blink-update"
  static let pasteboard = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard"
}

/// Moves ⌘Space from Spotlight to Blink while Blink runs, and hands it back on quit.
enum HotKey {
  /// The magnifier key (F4) goes straight to Spotlight and never arrives as a normal key press, so it is remapped to F18, which Blink listens for.
  private static let searchUsages: [UInt64] = [0xC_0000_0221, 0xFF01_0000_0001], f18: UInt64 = 0x7_0000_006D
  private static var searchKey: EventHotKeyRef?
  private static func remapSearchKey(_ on: Bool) {
    let c = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault), k = "UserKeyMapping" as CFString, src = "HIDKeyboardModifierMappingSrc", dst = "HIDKeyboardModifierMappingDst"
    var m = (IOHIDEventSystemClientCopyProperty(c, k) as? [[String: NSNumber]] ?? []).filter { !searchUsages.contains($0[src]?.uint64Value ?? 0) }   // keep other remaps
    if on { m += searchUsages.map { [src: NSNumber(value: $0), dst: NSNumber(value: f18)] } }
    if !IOHIDEventSystemClientSetProperty(c, k, m as CFArray) { NSLog("Blink: could not remap the search key") }
  }
  private static var ref: EventHotKeyRef?, action: (() -> Void)?
  static func takeCommandSpace(_ f: @escaping () -> Void) {
    action = f; setSpotlight(false)
    var t = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in HotKey.action?(); return noErr }, 1, &t, nil, nil)
    let r = RegisterEventHotKey(UInt32(kVK_Space), UInt32(cmdKey), EventHotKeyID(signature: 0x424C_4E4B, id: 1), GetApplicationEventTarget(), 0, &ref)
    let r2 = RegisterEventHotKey(UInt32(kVK_F18), 0, EventHotKeyID(signature: 0x424C_4E4B, id: 2), GetApplicationEventTarget(), 0, &searchKey)
    if r != noErr || r2 != noErr { NSLog("Blink: hot key failed %d %d", r, r2) }
    remapSearchKey(true)
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in remapSearchKey(true) }
  }
  static func giveBack() { for r in [ref, searchKey] { if let r { UnregisterEventHotKey(r) } }; remapSearchKey(false); setSpotlight(true) }
  private static func setSpotlight(_ on: Bool) {
    let d = "com.apple.symbolichotkeys" as CFString, k = "AppleSymbolicHotKeys" as CFString
    guard var all = CFPreferencesCopyAppValue(k, d) as? [String: Any] else { return }   // never overwrite what could not be read
    all["64"] = ["enabled": on, "value": ["parameters": [32, 49, 1_048_576], "type": "standard"]]
    CFPreferencesSetAppValue(k, all as CFDictionary, d); CFPreferencesAppSynchronize(d)
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"); p.arguments = ["-u"]; try? p.run(); p.waitUntilExit()
  }
}

final class ClipboardWatcher {
  let store: ClipboardStore; private var last = NSPasteboard.general.changeCount, timer: Timer?, asked = false
  var paused = false { didSet { last = NSPasteboard.general.changeCount } }
  init(store: ClipboardStore) { self.store = store }
  static var allowed: Bool { if #available(macOS 15.4, *) { return NSPasteboard.general.accessBehavior == .alwaysAllow }; return true }
  /// macOS has no notice for a copy, so the count is checked: every second in use, every 5s after 30s away, every 15s after 2 min away,
  /// not at all with the screen off or locked, and immediately when switching apps or opening Blink.
  func start() {
    let w = NSWorkspace.shared.notificationCenter, d = DistributedNotificationCenter.default()
    for (c, off, on) in [(w, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification), (w, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification), (d as NotificationCenter, .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"))] {
      c.addObserver(forName: off, object: nil, queue: .main) { [weak self] _ in self?.away.insert(off.rawValue); self?.pace() }
      c.addObserver(forName: on, object: nil, queue: .main) { [weak self] _ in self?.away.remove(off.rawValue); self?.poll(); self?.pace() }
    }
    w.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.poll(); self?.pace() }
    pace()
  }
  func pollNow() { poll(); pace() }
  private var away = Set<String>(), every = 0.0
  private func pace() {
    let e: Double
    if !away.isEmpty { e = 0 }
    else {
      let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
      e = idle > 120 ? 15 : idle > 30 ? 5 : 1
    }
    guard e != every else { return }; every = e; timer?.invalidate(); timer = nil; if e == 0 { return }
    timer = Timer.scheduledTimer(withTimeInterval: e, repeats: true) { [weak self] _ in self?.poll(); self?.pace() }; timer?.tolerance = e * 0.5
  }
  private func poll() {
    let p = NSPasteboard.general; guard !paused, p.changeCount != last else { return }; last = p.changeCount
    // Without permission every read shows a system alert, so ask at most once per launch.
    if !Self.allowed { if asked { return }; asked = true }
    let types = p.types ?? []; guard ClipboardStore.shouldRecord(types: types.map(\.rawValue)) else { return }
    let from = NSWorkspace.shared.frontmostApplication?.localizedName
    if let u = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { store.add(text: u.map(\.path).joined(separator: "\n"), app: from) }
    else if let s = p.string(forType: .string), !s.isEmpty { store.add(text: s, app: from) }
    else if let d = p.data(forType: .png) ?? p.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }), d.count < 8_000_000 {
      let app = from; DispatchQueue.global(qos: .background).async { [store] in
        let t = ImageReader.describe(data: d) ?? ""
        store.add(text: t.isEmpty ? "Image" : "Image: " + t, app: app, png: d); store.releaseMemory() }
    }
  }
}
