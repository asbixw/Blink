import AppKit
import BlinkCore
import Photos
import QuickLookUI

final class SearchPanel: NSPanel, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
  private let engine: SearchEngine, updates: Updates
  private let updateButton = NSButton(title: "", target: nil, action: nil); private var hintEnd: NSLayoutConstraint!
  private let field = NSTextField(), table = ResultTable(), scroll = NSScrollView(), preview = PreviewPane(), chips = NSStackView(), hint = NSTextField(labelWithString: ""), empty = NSTextField(labelWithString: "")
  private var items: [Item] = [], scope = Scope.all, generation = 0, moved = false, browsing = false
  private let fast = DispatchQueue(label: "blink.fast", qos: .userInteractive), slow = DispatchQueue(label: "blink.slow", qos: .userInitiated)
  private let genLock = NSLock(); private var latest = 0

  init(engine: SearchEngine, updates: Updates) {
    self.engine = engine; self.updates = updates
    super.init(contentRect: NSRect(x: 0, y: 0, width: 900, height: 540), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
    title = "Blink"; level = .modalPanel; isFloatingPanel = true; level = .modalPanel; hidesOnDeactivate = false; backgroundColor = .clear; isOpaque = false; hasShadow = true; isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]; animationBehavior = .none; delegate = self; build()
    engine.index.onChange = { [weak self] in if self?.isVisible == true { self?.updateHint() } }
    updates.onChange = { [weak self] in self?.showUpdate() }; showUpdate()
  }
  var onPresent: (() -> Void)?
  override var canBecomeKey: Bool { true }
  func toggle() { if isVisible && isKeyWindow { dismiss() } else { present() } }
  func present(query: String = "", scope s0: Scope = .all) {
    onPresent?()
    detach(); field.stringValue = query; scope = s0; browsing = false; updateChips(); updateHint(); refresh()
    engine.index.setActive(true) { [weak self] in guard let self, self.isVisible, !self.moved, self.picture == nil else { return }; self.refresh() }
    let s = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!, v = s.visibleFrame
    setFrameOrigin(NSPoint(x: v.midX - frame.width / 2, y: v.minY + (v.height - frame.height) * 0.62))
    makeKeyAndOrderFront(nil); makeFirstResponder(field); field.currentEditor()?.moveToEndOfDocument(nil)
  }
  func dismiss() { detach(); orderOut(nil); preview.show(nil, engine); items = []; table.reloadData(); engine.index.setActive(false) }
  func windowDidResignKey(_ n: Notification) { if isVisible { dismiss() } }

  private func build() {
    let bg = NSVisualEffectView(); bg.material = .popover; bg.state = .active; bg.blendingMode = .behindWindow; bg.wantsLayer = true; bg.layer?.cornerRadius = 18; bg.layer?.cornerCurve = .continuous; bg.layer?.masksToBounds = true
    bg.layer?.borderWidth = 0.5; bg.layer?.borderColor = NSColor.separatorColor.cgColor; contentView = bg
    let tint = Tint(frame: bg.bounds); tint.autoresizingMask = [.width, .height]; bg.addSubview(tint)
    glass.image = Self.magnifier; glass.imageScaling = .scaleProportionallyUpOrDown; glass.contentTintColor = .secondaryLabelColor
    field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none; field.font = .systemFont(ofSize: 24, weight: .regular); field.placeholderString = "Search everything on this Mac"; field.delegate = self; field.cell?.usesSingleLineMode = true; field.cell?.isScrollable = true
    field.setAccessibilityLabel("Search")
    chips.spacing = 4
    for s in Scope.allCases { let b = NSButton(title: s.title, target: self, action: #selector(pick(_:))); b.tag = s.rawValue; b.isBordered = false; b.font = .systemFont(ofSize: 12, weight: .medium); b.wantsLayer = true; b.layer?.cornerRadius = 11; b.refusesFirstResponder = true
      b.widthAnchor.constraint(equalToConstant: b.intrinsicContentSize.width + 20).isActive = true; b.heightAnchor.constraint(equalToConstant: 22).isActive = true; chips.addArrangedSubview(b) }
    let col = NSTableColumn(identifier: .init("c")); table.addTableColumn(col); table.headerView = nil; table.backgroundColor = .clear; table.style = .inset; table.intercellSpacing = .zero; table.dataSource = self; table.delegate = self; table.refusesFirstResponder = true; table.floatsGroupRows = false
    table.menuForRow = { [weak self] in self?.menu(row: $0) }; table.target = self; table.doubleAction = #selector(clicked); table.setDraggingSourceOperationMask(.copy, forLocal: false)
    scroll.documentView = table; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
    hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor; hint.lineBreakMode = .byTruncatingTail; empty.font = .systemFont(ofSize: 14); empty.textColor = .secondaryLabelColor; empty.isHidden = true
    let l1 = NSBox(), l2 = NSBox(), l3 = NSBox(); [l1, l2, l3].forEach { $0.boxType = .separator }
    for v in [glass, field, chips, l1, scroll, l2, preview, l3, hint, updateButton, empty] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; bg.addSubview(v) }
    updateButton.target = self; updateButton.action = #selector(startUpdate); updateButton.controlSize = .small; updateButton.bezelStyle = .rounded; updateButton.bezelColor = .controlAccentColor; updateButton.font = .systemFont(ofSize: 11, weight: .medium); updateButton.refusesFirstResponder = true
    hintEnd = hint.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -18)
    NSLayoutConstraint.activate([
      glass.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 20), glass.centerYAnchor.constraint(equalTo: field.centerYAnchor), glass.widthAnchor.constraint(equalToConstant: 24),
      field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 10), field.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -20), field.topAnchor.constraint(equalTo: bg.topAnchor, constant: 16), field.heightAnchor.constraint(equalToConstant: 32),
      chips.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 16), chips.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
      l1.topAnchor.constraint(equalTo: chips.bottomAnchor, constant: 10), l1.leadingAnchor.constraint(equalTo: bg.leadingAnchor), l1.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: l1.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: bg.leadingAnchor), scroll.widthAnchor.constraint(equalToConstant: 540), scroll.bottomAnchor.constraint(equalTo: l3.topAnchor),
      l2.leadingAnchor.constraint(equalTo: scroll.trailingAnchor), l2.topAnchor.constraint(equalTo: l1.bottomAnchor), l2.bottomAnchor.constraint(equalTo: l3.topAnchor), l2.widthAnchor.constraint(equalToConstant: 1),
      preview.leadingAnchor.constraint(equalTo: l2.trailingAnchor, constant: 14), preview.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -14), preview.topAnchor.constraint(equalTo: l1.bottomAnchor, constant: 14), preview.bottomAnchor.constraint(equalTo: l3.topAnchor, constant: -12),
      l3.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -28), l3.leadingAnchor.constraint(equalTo: bg.leadingAnchor), l3.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
      hint.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 18), hintEnd, updateButton.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -10), updateButton.centerYAnchor.constraint(equalTo: hint.centerYAnchor), hint.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -7),
      empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)])
    updateChips(); updateHint()
  }
  private func showUpdate() {
    let on = updates.available != nil || updates.working; updateButton.isHidden = !on; updateButton.title = updates.title; updateButton.isEnabled = !updates.working
    hintEnd.constant = on ? -(updateButton.intrinsicContentSize.width + 18) : -18
    if isVisible, field.stringValue.isEmpty, !moved, picture == nil { refresh() }
  }
  @objc private func startUpdate() { updates.press() }
  private func updateHint() { hint.stringValue = "↩ Open    ⌘↩ Show in Finder    ⌘C Copy    ← → Sections    esc Close          " + engine.index.status }
  private func updateChips() { for case let b as NSButton in chips.arrangedSubviews { let on = b.tag == scope.rawValue; b.layer?.backgroundColor = on ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor; b.contentTintColor = on ? .white : .secondaryLabelColor } }
  @objc private func pick(_ b: NSButton) { detach(); scope = Scope(rawValue: b.tag)!; updateChips(); refresh(); makeFirstResponder(field); field.currentEditor()?.moveToEndOfDocument(nil) }
  private func cycle(_ d: Int) { if picture != nil { return }; let n = Scope.allCases.count; scope = Scope(rawValue: (scope.rawValue + d + n) % n)!; updateChips(); refresh() }

  // MARK: searching
  private var newest: Int { genLock.lock(); defer { genLock.unlock() }; return latest }
  private func refresh() {
    generation += 1; let g = generation, q = field.stringValue, s = scope; genLock.lock(); latest = g; genLock.unlock(); moved = false
    let needsPaste = !ClipboardWatcher.allowed, new = updates.working ? nil : updates.available
    fast.async { [self] in
      guard g == newest else { return }; var r = engine.instant(q, scope: s)
      if q.isEmpty, s == .all {
        var n: [Item] = []; if !IndexService.hasFullDiskAccess { n.append(Item(.notice, "Let Blink see all your files", "Turn on Blink under Full Disk Access", target: Links.fullDisk)) }
        if needsPaste { n.append(Item(.notice, "Turn on clipboard history", "Set Blink to Allow under Paste from Other Apps", target: Links.pasteboard)) }
        if !n.isEmpty { r = [Item(.header, "Finish Setting Up")] + n + r }
        if let new { r = [Item(.header, "New Version"), Item(.notice, "Update to Blink \(new.version)", "Press Return to install. Blink closes and opens again", target: Links.update)] + r }
      }
      DispatchQueue.main.async { if g == self.generation { self.apply(r, final: q.isEmpty || !(s == .all || s == .inside || s == .images)) } }
      slow.async { guard g == self.newest else { return }; let d = self.engine.deep(q, scope: s); DispatchQueue.main.async { if g == self.generation, !q.isEmpty { self.append(d) } } }
    }
  }
  private func apply(_ r: [Item], final: Bool) {
    let ready = CACurrentMediaTime(); defer { if let f = onApplied { onApplied = nil; let a = CACurrentMediaTime(); table.layoutSubtreeIfNeeded(); let b = CACurrentMediaTime(); displayIfNeeded(); let c = CACurrentMediaTime(); CATransaction.flush(); let d = CACurrentMediaTime(); steps.append([a - ready, b - a, c - b, d - c].map { $0 * 1000 }); f(ready, d) } }
    show(r); empty.isHidden = !(r.isEmpty && final); empty.stringValue = field.stringValue.isEmpty ? (scope == .inside ? "Type words that appear inside a file" : scope == .web ? "Type a word or question, then press Return. You can paste a picture too" : "Nothing here yet") : "No results"
    if let f = items.firstIndex(where: { $0.kind != .header }) { select(f); table.scrollRowToVisible(0); preview.show(current, engine) } else if final { preview.show(nil, engine) }
  }
  /// Changes the rows already on screen instead of rebuilding them, which is most of the cost of a keystroke.
  private func show(_ r: [Item]) {
    let old = items; items = r
    NSAnimationContext.beginGrouping(); NSAnimationContext.current.duration = 0
    table.beginUpdates()
    if r.count < old.count { table.removeRows(at: IndexSet(r.count..<old.count), withAnimation: []) } else if r.count > old.count { table.insertRows(at: IndexSet(old.count..<r.count), withAnimation: []) }
    let resized = IndexSet((0..<min(old.count, r.count)).filter { (old[$0].kind == .header) != (r[$0].kind == .header) }); if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
    table.endUpdates()
    let q = field.stringValue
    table.enumerateAvailableRowViews { v, n in if r.indices.contains(n), let c = v.view(atColumn: 0) as? RowCell { c.fill(r[n], query: q) } }
    NSAnimationContext.endGrouping()
  }
  private func append(_ d: [Item]) {
    let had = items.contains { $0.kind != .header }
    let seen = Set(items.filter { $0.kind == .file }.map(\.target)); var add = d.filter { $0.kind != .inside || scope != .images || !seen.contains($0.target) }; if add.count == 1, add[0].kind == .header { add = [] }
    guard !add.isEmpty else { if items.isEmpty { empty.isHidden = false; empty.stringValue = "No results"; preview.show(nil, engine) }; return }
    let at = items.count; items += add; empty.isHidden = true; table.insertRows(at: IndexSet(at..<items.count)); if !had, let f = items.firstIndex(where: { $0.kind != .header }) { select(f) }
  }

  // MARK: timing (blink://bench types these words into the real window and writes bench.txt)
  private var steps: [[Double]] = []
  private var onApplied: ((Double, Double) -> Void)?
  func benchmark() {
    var typed: [String] = []; for w in ["telegram", "trash", "ielts writing", "downloads", "math", "readme.md"] { for n in 1...w.count { typed.append(String(w.prefix(n))) } }
    present(); var out: [(String, Double, Double)] = []
    func next(_ k: Int) {
      guard k < typed.count else {
        func stat(_ v: [Double]) -> String { let s = v.sorted(); return String(format: "median %.2f ms, 95%% %.2f ms, worst %.2f ms", s[s.count / 2], s[s.count * 95 / 100], s.last!) }
        let parts = ["reload", "layout", "draw", "commit"].enumerated().map { i, n in "\(n) \(stat(self.steps.map { $0[i] }))" }.joined(separator: "\n"); self.steps = []
        let t = parts + "\nresults ready: \(stat(out.map(\.1)))\non screen: \(stat(out.map(\.2)))\n" + out.map { String(format: "%-14@ %6.2f %6.2f", $0.0 as NSString, $0.1, $0.2) }.joined(separator: "\n") + "\n"
        try? t.write(toFile: IndexService.support + "/bench.txt", atomically: true, encoding: .utf8); dismiss(); return
      }
      let t0 = CACurrentMediaTime(); onApplied = { a, b in out.append((typed[k], (a - t0) * 1000, (b - t0) * 1000)); DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { next(k + 1) } }
      field.stringValue = typed[k]; refresh()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { next(0) }
  }

  // MARK: keyboard
  func controlTextDidChange(_ n: Notification) { if picture != nil { return }; browsing = false; refresh() }
  func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
    switch sel {
    case #selector(moveDown(_:)): step(1); case #selector(moveUp(_:)): step(-1)
    case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): step(8); case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): step(-8)
    case #selector(insertNewline(_:)): open(reveal: false); case #selector(insertTab(_:)): cycle(1); case #selector(insertBacktab(_:)): cycle(-1)
    case #selector(moveLeft(_:)), #selector(moveRight(_:)):
      let s = textView.selectedRange()
      guard picture == nil, !textView.hasMarkedText(), let d = SectionKeys.step(sel == #selector(moveRight(_:)) ? 1 : -1, length: (textView.string as NSString).length, caret: s.location, selected: s.length, browsing: browsing) else { return false }
      browsing = true; cycle(d)
    case #selector(deleteBackward(_:)) where picture != nil && field.stringValue.isEmpty: detach(); scope = .all; updateChips(); refresh()
    case #selector(cancelOperation(_:)): dismiss()
    default: return false }
    return true
  }
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    guard e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock]) == .command else { return super.performKeyEquivalent(with: e) }
    // key codes, so shortcuts also work in the Russian layout
    switch e.keyCode {
    case 36, 76: open(reveal: true); return true
    case 8: if let t = field.currentEditor(), t.selectedRange.length > 0 { t.copy(nil) } else { copyCurrent() }; return true
    case 13: dismiss(); return true
    case 9: paste(); return true
    case 18, 19, 20, 21, 23, 22, 26, 28, 25:   // 1...9 on the number row
      scope = Scope(rawValue: [18, 19, 20, 21, 23, 22, 26, 28, 25].firstIndex(of: e.keyCode)!)!; browsing = true; detach(); updateChips(); refresh(); return true
    default: return super.performKeyEquivalent(with: e) }
  }
  // MARK: pasting
  private static let magnifier = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 20, weight: .medium))!
  private let glass = NSImageView()
  /// While set, the search box holds a question about this picture instead of a search.
  private var picture: NSImage?
  private func attach(_ i: NSImage) {
    picture = i; glass.image = i; field.placeholderString = "Ask about this picture"; scope = .web; updateChips()
    generation += 1; genLock.lock(); latest = generation; genLock.unlock()   // drop results still on their way
    apply([], final: true); empty.stringValue = "Type a question and press Return, or just press Return"; preview.show(picture: i)
    makeFirstResponder(field); field.currentEditor()?.moveToEndOfDocument(nil)
  }
  private func detach() { if picture != nil { picture = nil; glass.image = Self.magnifier; field.placeholderString = "Search everything on this Mac" } }
  private func paste() {
    let p = NSPasteboard.general
    if let u = (p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
      if ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff", "bmp"].contains(u.pathExtension.lowercased()), let i = NSImage(contentsOf: u) { attach(i) } else { insert(u.lastPathComponent) }
    } else if let s = p.string(forType: .string), !s.isEmpty { insert(Paste.line(s)) }
    else if let i = NSImage(pasteboard: p) { attach(i) }
    else { NSSound.beep(); hint.stringValue = "Nothing on the clipboard that Blink can use" }
  }
  private func insert(_ s: String) {
    if scope == .web, picture == nil, field.stringValue.isEmpty, !s.isEmpty { dismiss(); openInChrome(Web.address(s) ?? Web.google(s)); return }
    makeFirstResponder(field); (field.currentEditor() as? NSTextView)?.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
  private func ask(_ i: NSImage) {
    let question = field.stringValue
    guard let c = i.cgImage(forProposedRect: nil, context: nil, hints: nil) else { NSSound.beep(); return }
    dismiss()
    DispatchQueue.global(qos: .userInitiated).async {
      let k = min(1, 1600 / Double(max(c.width, c.height))), w = max(1, Int(Double(c.width) * k)), h = max(1, Int(Double(c.height) * k))
      guard let x = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
      let all = CGRect(x: 0, y: 0, width: w, height: h); x.setFillColor(.white); x.fill(all); x.interpolationQuality = .high; x.draw(c, in: all)
      guard let small = x.makeImage(), let jpeg = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else { return }
      let page = NSTemporaryDirectory() + "blink-picture-\(UUID().uuidString).html"
      guard FileManager.default.createFile(atPath: page, contents: Data(Paste.uploadPage(jpeg: jpeg, question: question).utf8), attributes: [.posixPermissions: 0o600]) else { return }
      DispatchQueue.main.async { self.openInChrome(URL(fileURLWithPath: page)) }
      DispatchQueue.global().asyncAfter(deadline: .now() + 30) { try? FileManager.default.removeItem(atPath: page) }
    }
  }

  private func step(_ d: Int) {
    guard !items.isEmpty else { return }; moved = true; var r = max(0, min(items.count - 1, table.selectedRow + d)); let dir = d > 0 ? 1 : -1
    while items.indices.contains(r), items[r].kind == .header { r += dir }
    if !items.indices.contains(r) { if d < 0 { table.scrollRowToVisible(0) }; return }
    select(r); table.scrollRowToVisible(r)
  }
  private func select(_ r: Int) { table.selectRowIndexes([r], byExtendingSelection: false) }
  private var current: Item? { items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil }
  @objc private func clicked() { if table.clickedRow >= 0 { open(reveal: false) } }
  private func toPasteboard(_ s: String) { let p = NSPasteboard.general; p.clearContents(); p.setString(s, forType: .string) }

  private func open(reveal: Bool) {
    if let picture { ask(picture); return }
    guard let i = current else { return }; let url = URL(fileURLWithPath: i.target)
    switch i.kind {
    case .header: return
    case .app, .file, .inside:
      guard FileManager.default.fileExists(atPath: i.target) else { NSSound.beep(); return }
      engine.index.usage.record(i.target); engine.index.files.setBoost(path: i.target, UInt8(engine.index.usage.boost(i.target)))
      dismiss(); if reveal { NSWorkspace.shared.activateFileViewerSelecting([url]) } else if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      return
    case .photo:
      let id = i.target.dropFirst("photos://".count).replacingOccurrences(of: "\"", with: "")
      dismiss(); DispatchQueue.global().async { var e: NSDictionary?; NSAppleScript(source: "tell application \"Photos\"\nactivate\nspotlight media item id \"\(id)\"\nend tell")?.executeAndReturnError(&e); if e != nil { DispatchQueue.main.async { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) } } }; return
    case .clip(let id, let image):
      if image, let d = engine.index.clipboard?.image(id: id) { let p = NSPasteboard.general; p.clearContents(); p.setData(d, forType: .png) } else { toPasteboard(i.target) }
    case .calc: toPasteboard(i.target)
    case .notice where i.target == Links.update: dismiss(); updates.press(); return
    case .setting, .notice: if let u = URL(string: i.target) { NSWorkspace.shared.open(u) }
    case .web:
      guard let u = URL(string: i.target) else { return }; dismiss()
      openInChrome(u)
      return
    }
    dismiss()
  }
  private func openInChrome(_ u: URL) {
    if let c = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") { NSWorkspace.shared.open([u], withApplicationAt: c, configuration: NSWorkspace.OpenConfiguration()) } else { NSWorkspace.shared.open(u) }
  }
  private func copyCurrent() {
    guard let i = current else { return }
    switch i.kind { case .app, .file, .inside: let p = NSPasteboard.general; p.clearContents(); p.writeObjects([URL(fileURLWithPath: i.target) as NSURL]); dismiss(); case .clip, .calc: open(reveal: false); default: toPasteboard(i.title); dismiss() }
  }

  // MARK: right-click menu
  private func menu(row: Int) -> NSMenu? {
    guard picture == nil, items.indices.contains(row), items[row].kind != .header else { return nil }
    select(row); let i = items[row], url = URL(fileURLWithPath: i.target); var folder: ObjCBool = false
    let isFile = [.app, .file, .inside].contains(i.kind); if isFile, !FileManager.default.fileExists(atPath: i.target, isDirectory: &folder) { return nil }
    let running = i.kind == .app ? NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == i.target && $0.bundleIdentifier != "com.apple.finder" } : nil
    let m = NSMenu(); m.autoenablesItems = false
    for a in RowAction.offered(for: i, isFolder: folder.boolValue, isRunning: running != nil) {
      switch a {
      case .open: m.addItem(ActionItem(i.kind == .web ? "Open in Chrome" : "Open", "arrow.up.forward.app") { [weak self] in self?.open(reveal: false) })
      case .openWith: if let o = openWith(url) { m.addItem(o) }
      case .reveal: let x = ActionItem("Show in Finder", "folder") { [weak self] in self?.open(reveal: true) }; x.keyEquivalent = "\r"; m.addItem(x)
      case .terminal: m.addItem(ActionItem("Open in Terminal", "terminal") { [weak self] in self?.openInTerminal(url) })
      case .quit: m.addItem(ActionItem("Quit \(i.title)", "xmark.circle") { [weak self] in running?.terminate(); self?.dismiss() })
      case .copy: m.addItem(.separator()); let x = ActionItem("Copy", "doc.on.doc") { [weak self] in self?.copyCurrent() }; x.keyEquivalent = "c"; m.addItem(x)
      case .copyPath: m.addItem(ActionItem("Copy Path", "link") { [weak self] in self?.toPasteboard(i.target); self?.dismiss() })
      case .copyLink: m.addItem(ActionItem("Copy Link", "link") { [weak self] in self?.toPasteboard(i.target); self?.dismiss() })
      case .share: m.addItem(.separator()); m.addItem(NSSharingServicePicker(items: [url]).standardShareMenuItem)
      case .info: m.addItem(ActionItem("Get Info", "info.circle") { [weak self] in self?.getInfo(i.target) })
      case .google: m.addItem(ActionItem("Search with Chrome", "globe") { [weak self] in self?.dismiss(); let q = Paste.line(i.target); self?.openInChrome(Web.address(q) ?? Web.google(q)) })
      case .forget: m.addItem(.separator()); m.addItem(ActionItem("Delete from Clipboard History", "trash") { [weak self] in if case .clip(let id, _) = i.kind { self?.engine.index.clipboard?.delete(id: id) }; self?.refresh() })
      case .trash: m.addItem(.separator()); m.addItem(ActionItem("Move to Trash", "trash") { [weak self] in self?.moveToTrash(url) })
      }
    }
    if m.items.first?.isSeparatorItem == true { m.removeItem(at: 0) }
    return m
  }
  private func openWith(_ url: URL) -> NSMenuItem? {
    let main = NSWorkspace.shared.urlForApplication(toOpen: url), apps = NSWorkspace.shared.urlsForApplications(toOpen: url).filter { $0 != main }
    let list = ([main].compactMap { $0 } + apps).prefix(12); if list.isEmpty { return nil }
    let top = NSMenuItem(title: "Open With", action: nil, keyEquivalent: ""), sub = NSMenu(); top.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil); top.submenu = sub; sub.autoenablesItems = false
    for a in list {
      let name = FileManager.default.displayName(atPath: a.path).replacingOccurrences(of: ".app", with: ""), x = ActionItem(a == main ? name + " (default)" : name) { [weak self] in
        self?.engine.index.usage.record(url.path); self?.dismiss(); NSWorkspace.shared.open([url], withApplicationAt: a, configuration: NSWorkspace.OpenConfiguration()) }
      let icon = NSWorkspace.shared.icon(forFile: a.path); icon.size = NSSize(width: 16, height: 16); x.image = icon; sub.addItem(x); if a == main, list.count > 1 { sub.addItem(.separator()) }
    }
    return top
  }
  private func openInTerminal(_ url: URL) {
    dismiss(); let w = NSWorkspace.shared
    if let t = w.urlForApplication(withBundleIdentifier: "com.googlecode.iterm2") ?? w.urlForApplication(withBundleIdentifier: "com.apple.Terminal") { w.open([url], withApplicationAt: t, configuration: NSWorkspace.OpenConfiguration()) }
  }
  private func getInfo(_ path: String) {
    dismiss(); let p = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    DispatchQueue.global().async { var e: NSDictionary?; NSAppleScript(source: "tell application \"Finder\"\nactivate\nopen information window of (POSIX file \"\(p)\" as alias)\nend tell")?.executeAndReturnError(&e); if let e { NSLog("Blink: Get Info failed %@", e) } }
  }
  private func moveToTrash(_ url: URL) {
    NSWorkspace.shared.recycle([url]) { [weak self] _, error in
      DispatchQueue.global(qos: .userInitiated).async {
        self?.engine.index.files.sync(directory: url.deletingLastPathComponent().path); if url.pathExtension == "app" { self?.engine.index.apps.reload() }
        DispatchQueue.main.async { self?.refresh(); self?.hint.stringValue = error == nil ? "Moved “\(url.lastPathComponent)” to the Trash" : "Could not move “\(url.lastPathComponent)”: \(error!.localizedDescription)" }
      }
    }
  }

  // MARK: table
  func numberOfRows(in t: NSTableView) -> Int { items.count }
  func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { items[r].kind == .header ? 26 : 44 }
  func tableView(_ t: NSTableView, rowViewForRow r: Int) -> NSTableRowView? { ResultRow() }
  func tableView(_ t: NSTableView, shouldSelectRow r: Int) -> Bool { items[r].kind != .header }
  func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
    let i = items[r]
    let v = t.makeView(withIdentifier: .init("r"), owner: nil) as? RowCell ?? RowCell(); v.fill(i, query: field.stringValue); return v
  }
  func tableViewSelectionDidChange(_ n: Notification) { preview.show(current, engine) }
  func tableView(_ t: NSTableView, pasteboardWriterForRow r: Int) -> NSPasteboardWriting? { switch items[r].kind { case .app, .file, .inside: return URL(fileURLWithPath: items[r].target) as NSURL; default: return nil } }
}

/// Keeps text readable whatever is behind the window.
final class Tint: NSView { override var wantsUpdateLayer: Bool { true }; override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.82).cgColor } }
/// The search field keeps keyboard focus, so the table would otherwise draw its selection greyed out.
final class ResultRow: NSTableRowView { override var isEmphasized: Bool { get { true } set {} } }

final class ResultTable: NSTableView {
  var menuForRow: ((Int) -> NSMenu?)?
  override var acceptsFirstResponder: Bool { false }
  override func menu(for e: NSEvent) -> NSMenu? { let r = row(at: convert(e.locationInWindow, from: nil)); return r < 0 ? nil : menuForRow?(r) }
}

final class ActionItem: NSMenuItem {
  private let run: () -> Void
  init(_ title: String, _ symbol: String? = nil, _ run: @escaping () -> Void) {
    self.run = run; super.init(title: title, action: #selector(fire), keyEquivalent: ""); target = self; if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
  }
  required init(coder: NSCoder) { fatalError("not used") }
  @objc private func fire() { run() }
}

enum Icons {
  private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 120; return c }()
  private static let q = DispatchQueue(label: "blink.icons", qos: .userInitiated, attributes: .concurrent)
  private static var symbols: [String: NSImage] = [:]
  static func symbol(_ n: String) -> NSImage? {
    if let i = symbols[n] { return i }; let i = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 18, weight: .regular)); symbols[n] = i; return i
  }
  static func ready(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }
  static func load(_ path: String, _ done: @escaping (NSImage) -> Void) {
    q.async { let i = flat(NSWorkspace.shared.icon(forFile: path)); cache.setObject(i, forKey: path as NSString); DispatchQueue.main.async { done(i) } }
  }
  /// One finished bitmap at the size it is shown, so nothing is re-rendered while typing.
  private static func flat(_ icon: NSImage) -> NSImage {
    guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let c = NSGraphicsContext(bitmapImageRep: r) else { return icon }
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = c; c.imageInterpolation = .high; icon.draw(in: NSRect(x: 0, y: 0, width: 60, height: 60)); NSGraphicsContext.restoreGraphicsState()
    r.size = NSSize(width: 30, height: 30); let out = NSImage(size: r.size); out.addRepresentation(r); return out
  }
}
final class RowCell: NSTableCellView {
  private static let truncating: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingMiddle; return p }()
  private static let headerAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
  private static let font14 = NSFont.systemFont(ofSize: 14), bold14 = NSFont.systemFont(ofSize: 14, weight: .bold)
  private static let font11 = NSFont.systemFont(ofSize: 11), bold11 = NSFont.systemFont(ofSize: 11, weight: .bold)
  private let icon = NSImageView(), name = NSTextField(labelWithString: ""), sub = NSTextField(labelWithString: ""); private var token = ""
  init() {
    super.init(frame: .zero); identifier = .init("r"); name.lineBreakMode = .byTruncatingMiddle; sub.lineBreakMode = .byTruncatingMiddle; sub.font = Self.font11; sub.textColor = .secondaryLabelColor; icon.imageScaling = .scaleProportionallyUpOrDown
    for v in [icon, name, sub] as [NSView] { addSubview(v) }; textField = name
  }
  // plain frames: constraint solving for every row was most of the drawing time
  private var header = false
  override func layout() {
    super.layout(); let w = max(0, bounds.width - 52)
    if header { name.frame = NSRect(x: 4, y: 4, width: bounds.width - 8, height: 15); return }
    icon.frame = NSRect(x: 6, y: 7, width: 30, height: 30); name.frame = NSRect(x: 44, y: 20, width: w, height: 19); sub.frame = NSRect(x: 44, y: 5, width: w, height: 15) }
  required init?(coder: NSCoder) { nil }
  private var filled = ""
  func fill(_ i: Item, query: String) {
    let sig = "\(i.kind)|\(i.title)|\(i.subtitle)|\(i.target.prefix(200))|\(query)"; if sig == filled { return }; filled = sig; token = i.target
    let h = i.kind == .header; if h != header { header = h; icon.isHidden = h; sub.isHidden = h; needsLayout = true }
    if h { name.attributedStringValue = NSAttributedString(string: i.title, attributes: Self.headerAttrs); return }
    let inside = i.kind == .inside || i.kind == .photo
    name.attributedStringValue = Self.mark(i.title, inside ? "" : query, 14); sub.stringValue = i.subtitle; if inside { sub.attributedStringValue = Self.mark(i.subtitle, query, 11, .secondaryLabelColor) }
    icon.contentTintColor = .controlAccentColor
    switch i.kind {
    case .app, .file, .inside: let t = token; if let ready = Icons.ready(t) { icon.image = ready; break }; icon.image = nil; Icons.load(t) { [weak self] img in if self?.token == t { self?.icon.image = img } }
    case .clip(_, let im): icon.image = Icons.symbol(im ? "photo" : "doc.on.clipboard"); case .setting: icon.image = Icons.symbol("gearshape.fill"); case .calc: icon.image = Icons.symbol("equal.square.fill")
    case .web: icon.image = Icons.symbol("globe"); case .photo: icon.image = Icons.symbol("photo.on.rectangle"); case .notice: icon.image = Icons.symbol(i.target == Links.update ? "arrow.down.circle.fill" : "hand.raised.fill"); case .header: break }
  }
  static func mark(_ s: String, _ q: String, _ size: CGFloat, _ color: NSColor = .labelColor) -> NSAttributedString {
    let base = size == 14 ? font14 : font11, bold = size == 14 ? bold14 : bold11
    let a = NSMutableAttributedString(string: s, attributes: [.font: base, .foregroundColor: color, .paragraphStyle: truncating])
    for w in q.split(separator: " ") { let r = (s as NSString).range(of: String(w), options: [.caseInsensitive, .diacriticInsensitive]); if r.location != NSNotFound { a.addAttributes([.font: bold, .foregroundColor: NSColor.labelColor], range: r) } }
    return a
  }
}

final class PreviewPane: NSView {
  private var ql: QLPreviewView?; private let image = NSImageView(), textBox = NSTextView(), textScroll = NSScrollView(), title = NSTextField(wrappingLabelWithString: ""), info = NSTextField(wrappingLabelWithString: ""); private var work: DispatchWorkItem?, shown = ""
  private let stage = NSView()
  init() {
    super.init(frame: .zero); title.font = .systemFont(ofSize: 13, weight: .semibold); title.maximumNumberOfLines = 2; title.lineBreakMode = .byTruncatingMiddle; info.font = .systemFont(ofSize: 11); info.textColor = .secondaryLabelColor; info.maximumNumberOfLines = 6; info.isSelectable = true
    image.imageScaling = .scaleProportionallyDown; textBox.isEditable = false; textBox.drawsBackground = false; textBox.font = .monospacedSystemFont(ofSize: 11, weight: .regular); textBox.autoresizingMask = [.width]; textBox.textContainer?.widthTracksTextView = true; textScroll.documentView = textBox; textScroll.drawsBackground = false; textScroll.hasVerticalScroller = true
    for v in [stage, title, info] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }; for l in [title, info] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
    NSLayoutConstraint.activate([stage.topAnchor.constraint(equalTo: topAnchor), stage.leadingAnchor.constraint(equalTo: leadingAnchor), stage.trailingAnchor.constraint(equalTo: trailingAnchor), stage.bottomAnchor.constraint(equalTo: title.topAnchor, constant: -10),
      title.leadingAnchor.constraint(equalTo: leadingAnchor), title.trailingAnchor.constraint(equalTo: trailingAnchor), title.bottomAnchor.constraint(equalTo: info.topAnchor, constant: -4), info.leadingAnchor.constraint(equalTo: leadingAnchor), info.trailingAnchor.constraint(equalTo: trailingAnchor), info.bottomAnchor.constraint(equalTo: bottomAnchor)])
  }
  required init?(coder: NSCoder) { nil }
  private func put(_ v: NSView?) { stage.subviews.forEach { if $0 !== v { $0.removeFromSuperview() } }; if let v, v.superview == nil { v.frame = stage.bounds; v.autoresizingMask = [.width, .height]; stage.addSubview(v) } }
  func show(picture p: NSImage) { work?.cancel(); shown = "picture"; title.stringValue = "Pasted picture"; info.stringValue = "Sent to Google when you press Return"; image.image = p; put(image) }
  func show(_ i: Item?, _ engine: SearchEngine) {
    work?.cancel(); guard let i, i.kind != .header else { shown = ""; title.stringValue = ""; info.stringValue = ""; image.image = nil; textBox.string = ""; ql?.previewItem = nil; put(nil); return }
    let key = "\(i.kind)" + i.target; if key == shown { return }; shown = key; title.stringValue = i.title
    var facts: [String] = []; if let s = i.size { facts.append(Int64(s).formatted(.byteCount(style: .file))) }; if let d = i.date, d.timeIntervalSince1970 > 0 { facts.append(d.formatted(date: .abbreviated, time: .shortened)) }
    switch i.kind { case .app, .file, .inside: info.stringValue = (facts.isEmpty ? "" : facts.joined(separator: "  ·  ") + "\n") + SearchEngine.pretty(i.target); default: info.stringValue = i.subtitle }
    // Quick Look is the slow part, so it waits until the selection settles.
    let w = DispatchWorkItem { [weak self] in self?.load(i, engine) }; work = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
  }
  private func load(_ i: Item, _ engine: SearchEngine) {
    let key = shown; guard window?.isVisible == true else { return }
    switch i.kind {
    case .app: image.image = NSWorkspace.shared.icon(forFile: i.target); image.image?.size = NSSize(width: 160, height: 160); put(image)
    case .file, .inside: if ql == nil { ql = QLPreviewView(frame: stage.bounds, style: .compact); ql?.autostarts = false; ql?.shouldCloseWithWindow = false }; put(ql); ql?.previewItem = URL(fileURLWithPath: i.target) as NSURL
    case .clip(let id, true): image.image = engine.index.clipboard?.image(id: id).flatMap(NSImage.init(data:)); put(image)
    case .clip: textBox.textStorage?.setAttributedString(NSAttributedString(string: String(i.target.prefix(20_000)), attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.labelColor])); put(textScroll)
    case .photo:
      put(image); image.image = nil; guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [String(i.target.dropFirst(9))], options: nil).firstObject else { return }
      let o = PHImageRequestOptions(); o.isNetworkAccessAllowed = true; PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: 800, height: 800), contentMode: .aspectFit, options: o) { [weak self] im, _ in DispatchQueue.main.async { if self?.shown == key { self?.image.image = im } } }
    case .web where !i.detail.isEmpty: textBox.textStorage?.setAttributedString(NSAttributedString(string: i.detail, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])); textBox.scrollToBeginningOfDocument(nil); put(textScroll)
    default: put(nil) }
  }
}
