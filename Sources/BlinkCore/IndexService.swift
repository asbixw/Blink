import CoreServices
import Foundation
import Photos

/// Owns the live index: loads the last snapshot, rescans, follows file changes, and reads contents in the background.
public final class IndexService: @unchecked Sendable {
  public static let support: String = {
    let d = NSHomeDirectory() + "/Library/Application Support/Blink"
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); return d
  }()
  public let content = ContentStore(file: support + "/content.db"), clipboard = ClipboardStore(file: support + "/clipboard.db")
  public let usage = UsageStore(file: support + "/usage.json"), apps = AppCatalog(), history = OpenHistory()
  private let snapshot = support + "/files.idx", home = NSHomeDirectory()
  private let lock = NSLock(), work = DispatchQueue(label: "blink.index", qos: .utility), reader = DispatchQueue(label: "blink.reader", qos: .utility)
  private var _files: FileIndex, stream: FSEventStreamRef?, ledger = ChangeLedger(), dirty = false, photosDirty = true, reading = false, lastScan = Date.distantPast
  /// `active`: the window is open. `due`: when the planned background catch-up runs. `unsaved`: the snapshot is behind.
  private var active = false, due: Date?, unsaved = false, lastSave = Date.distantPast
  private var _status = "Starting…"
  public var onChange: (() -> Void)?

  private static func roots(_ home: String) -> [String] { [home, "/Applications", "/System/Applications", "/Library", "/Users/Shared", "/opt", "/usr/local"] }

  public static let wantSnapshot = Notification.Name("local.baxtiyorov.blink.wantSnapshot"), snapshotReady = Notification.Name("local.baxtiyorov.blink.snapshotReady")
  /// For the `blink` command: asks the running app to bring the snapshot up to date, and waits briefly for it.
  public static func requestSnapshot() {
    var ready = false; let c = DistributedNotificationCenter.default(), o = c.addObserver(forName: snapshotReady, object: nil, queue: nil) { _ in ready = true }; defer { c.removeObserver(o) }
    c.postNotificationName(wantSnapshot, object: nil, deliverImmediately: true)
    let end = Date() + 3; while !ready, Date() < end { RunLoop.current.run(mode: .default, before: Date() + 0.05) }
  }

  public init() { _files = FileIndex(snapshot: snapshot) ?? FileIndex() }
  public var files: FileIndex { lock.lock(); defer { lock.unlock() }; return _files }
  public var status: String { lock.lock(); defer { lock.unlock() }; return _status }
  private func setStatus(_ s: String) { lock.lock(); _status = s; lock.unlock(); DispatchQueue.main.async { self.onChange?() } }

  public static var hasFullDiskAccess: Bool {
    canOpenAny(["/Library/Application Support/com.apple.TCC/TCC.db", NSHomeDirectory() + "/Library/Safari", NSHomeDirectory() + "/Library/Mail"])
  }
  /// Several places only Full Disk Access unlocks, because macOS moves or removes them between versions.
  public static func canOpenAny(_ paths: [String]) -> Bool { paths.contains { let fd = open($0, O_RDONLY); if fd >= 0 { close(fd) }; return fd >= 0 } }
  public func start() { watch(); work.async { self.scan() }; hourly() }

  private func scan() {
    lock.lock(); ledger.beginScan(); lock.unlock()
    let t = Date(); if files.count == 0 { setStatus("Indexing your Mac…") }
    let i = FileIndex(); i.skipsLibrary = !Self.hasFullDiskAccess
    i.scan(roots: Self.roots(home))
    history.reload(); i.setBoosts(boosts())
    lock.lock(); _files = i; ledger.endScan(); lastScan = Date(); dirty = true; photosDirty = true; lock.unlock()
    drain(); save(); apps.reload()
    NSLog("Blink: indexed %d items in %.1fs, full access %d", files.count, Date().timeIntervalSince(t), Self.hasFullDiskAccess ? 1 : 0)
    setStatus(files.count.formatted() + " items"); readContents()
  }
  private func watch() {
    var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
      let me = Unmanaged<IndexService>.fromOpaque(info!).takeUnretainedValue(), p = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]; var overflow = false, changed: [String] = [], readable = false, photos = false
      for k in 0..<n {
        if flags[k] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { overflow = true }
        let d = p[k].count > 1 && p[k].hasSuffix("/") ? String(p[k].dropLast()) : p[k]
        if !d.hasPrefix(IndexService.support) { changed.append(d); if d.contains(".photoslibrary") { photos = true } else if IndexService.mayHoldContents(d, home: me.home) { readable = true } }
      }
      me.lock.lock(); me.ledger.report(changed, lost: overflow); if readable { me.dirty = true }; if photos { me.photosDirty = true }; let now = me.active && !me.ledger.scanning; me.lock.unlock()
      if now { me.work.async(qos: .userInitiated) { me.catchUp() } } else { me.later() }
    }
    stream = FSEventStreamCreate(nil, cb, &ctx, Self.roots(home) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.7, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot))
    if let s = stream { FSEventStreamSetDispatchQueue(s, DispatchQueue(label: "blink.events", qos: .utility)); FSEventStreamStart(s) }
  }
  /// Opening the window brings the list up to date at once; while it is hidden, changes wait and are read together.
  /// `fresh` runs on the main thread when the list and the open history are current.
  public func setActive(_ on: Bool, fresh: (() -> Void)? = nil) {
    lock.lock(); let was = active; active = on; lock.unlock()
    if !on { if was { DispatchQueue.global(qos: .utility).async { self.usage.flush() } }; return }
    work.async(qos: .userInitiated, flags: .enforceQoS) { [self] in
      catchUp(); if history.reload(maxAge: 15) { files.setBoosts(boosts()) }
      if let fresh { DispatchQueue.main.async(execute: fresh) }
    }
  }
  /// Plans one catch-up, together with reading new contents: within 2 minutes when the user's own files changed, within 10 for
  /// the caches and logs macOS keeps rewriting. A sooner plan replaces a later one.
  private func later() {
    lock.lock(); let at = Date() + (dirty || ledger.lost ? 120 : 600), go = due.map { at < $0 - 1 } ?? true; if go { due = at }; lock.unlock(); guard go else { return }
    work.asyncAfter(deadline: .now() + at.timeIntervalSinceNow, qos: .background, flags: .enforceQoS) { [self] in
      lock.lock(); let mine = due == at; if mine { due = nil }; lock.unlock(); guard mine else { return }; catchUp(); readContents(.background)
    }
  }
  private func hourly() {
    DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 3600) { [weak self] in
      guard let self else { return }
      self.lock.lock(); self.photosDirty = true; self.lock.unlock()
      self.work.async(qos: .background, flags: .enforceQoS) { self.catchUp(); self.save(); self.readContents(.background) }; self.usage.flush(); self.hourly()
    }
  }
  /// The snapshot only speeds up the next launch and serves the `blink` command, so it is written rarely.
  private func save() { lock.lock(); unsaved = false; lastSave = Date(); lock.unlock(); _ = files.save(to: snapshot) }
  /// Makes the snapshot current for the `blink` command, unless it was just written.
  public func saveForReader(_ done: @escaping () -> Void) {
    work.async(qos: .userInitiated, flags: .enforceQoS) { [self] in
      lock.lock(); let old = Date().timeIntervalSince(lastSave) > 20; lock.unlock()
      if old { catchUp(); lock.lock(); let go = unsaved; lock.unlock(); if go { save() } }; done()
    }
  }
  /// Reads what changed, or everything when reports were lost. Rescans wait a minute between them; `later` picks up one that had to wait.
  private func catchUp() {
    lock.lock(); let rescan = ledger.lost && Date().timeIntervalSince(lastScan) > 60; lock.unlock()
    if rescan { scan() } else { drain(); let f = files; if f.deadCount > max(50_000, f.count / 3) { scan() } }
    lock.lock(); let more = ledger.lost || dirty || photosDirty; lock.unlock(); if more { later() }
  }
  private func drain() {
    lock.lock(); let p = ledger.take(); if !p.isEmpty { unsaved = true }; lock.unlock()
    let f = files; for d in p { f.sync(directory: d) }
    if p.contains(where: { $0.hasPrefix("/Applications") || $0 == home + "/Applications" }) { apps.reload() }
  }
  public func shutdown() { usage.flush(); save() }
  /// How much the user uses something: macOS history plus Blink's own.
  public func rank(_ p: String) -> Int { min(120, history.rank(p) + usage.boost(p)) }
  private func boosts() -> [String: Int] { var b = history.all; for p in usage.top(500) { b[p] = min(120, (b[p] ?? 0) + usage.boost(p)) }; return b }
  public func top(_ n: Int) -> [String] {
    Array(boosts().sorted { ($0.value, $1.key) > ($1.value, $0.key) }.lazy.map(\.key).filter { !$0.hasPrefix("/System/Library") && FileManager.default.fileExists(atPath: $0) }.prefix(n))
  }
  public func rescan() { work.async { self.scan() } }

  // MARK: contents
  static let junk: Set = ["node_modules", "Library", "site-packages", "__pycache__", "venv", "DerivedData", "Pods", "vendor", "dist", "build", "target"]
  /// Whether files directly in this folder are the kind whose contents are read: the user's own, not hidden or generated.
  public static func mayHoldContents(_ folder: String, home: String) -> Bool {
    // Bytes, not characters: this runs for every file on the Mac.
    let p = folder.utf8, h = home.utf8; guard p.starts(with: h) else { return false }; let rest = p.dropFirst(h.count); guard rest.isEmpty || rest.first == 47 else { return false }
    let parts = rest.split(separator: 47)
    if !parts.contains(where: { $0.first == 46 || ($0.count <= 13 && junk.contains(String(Substring($0)))) }) { return true }
    return parts.count > 1 && parts[0].elementsEqual("Library".utf8) && parts[1].elementsEqual("Mobile Documents".utf8)
  }
  private func wanted(_ h: FileHit) -> Bool {
    guard !h.isDirectory, h.size > 0, let cut = h.path.utf8.lastIndex(of: 47) else { return false }
    let folder = String(h.path[..<cut]); guard Self.mayHoldContents(folder, home: home) else { return false }
    if folder.utf8.dropFirst(home.utf8.count).starts(with: "/Library/".utf8) { return true }
    if h.kind == .image { return h.size > 8_000 && h.size < 60_000_000 && !h.path.hasSuffix(".svg") }
    return h.kind == .code ? h.size < 500_000 : h.size < 80_000_000
  }
  /// The first reading runs at normal background speed; later ones stay on the efficiency cores.
  private func readContents(_ qos: DispatchQoS = .utility) {
    lock.lock(); let files = dirty, photos = photosDirty, go = (files || photos) && !reading; if go { dirty = false; photosDirty = false; reading = true }; lock.unlock()
    guard go, let store = content else { return }
    reader.async(qos: qos, flags: .enforceQoS) { [self] in readChanged(store, files, photos) }
  }
  private func readChanged(_ store: ContentStore, _ filesToo: Bool, _ photosToo: Bool) {
    defer { lock.lock(); reading = false; lock.unlock(); setStatus(files.count.formatted() + " items") }
    let known = store.allModified()
    if filesToo { readFiles(store, known, files) }
    if photosToo { readPhotos(store, known) }
  }
  private func readFiles(_ store: ContentStore, _ known: [String: Int], _ f: FileIndex) {
    for p in known.keys where !p.hasPrefix("photos://") && !f.contains(p) { store.remove(path: p) }
    var todo: [FileHit] = []
    for k in [KindMask.document, .image, .code] { todo += f.search("", kinds: k, limit: 60_000).filter { wanted($0) && known[$0.path] != Int($0.modified.timeIntervalSince1970) } }
    let list = todo, next = NSLock(); var taken = 0
    DispatchQueue.concurrentPerform(iterations: 4) { _ in
      while true {
        next.lock(); let n = taken; taken += 1; next.unlock(); guard n < list.count else { return }; let h = list[n]
        if n % 25 == 0 { setStatus("Reading contents: \(n.formatted()) of \(list.count.formatted())") }
        while ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { sleep(30) }
        autoreleasepool {
          var st = stat(); guard lstat(h.path, &st) == 0, st.st_flags & 0x4000_0000 == 0 else { return }   // cloud-only: do not download
          let body = h.kind == .image ? ImageReader.describe(path: h.path) : TextExtractor.text(path: h.path)
          store.put(path: h.path, modified: Int(h.modified.timeIntervalSince1970), body: body ?? "")
        }
      }
    }
    if !todo.isEmpty { NSLog("Blink: read contents of %d files", todo.count) }
  }
  private func readPhotos(_ store: ContentStore, _ known: [String: Int]) {
    var ok = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    if ok == .notDetermined { let s = DispatchSemaphore(value: 0); PHPhotoLibrary.requestAuthorization(for: .readWrite) { ok = $0; s.signal() }; s.wait() }
    guard ok == .authorized || ok == .limited else { return }
    let all = PHAsset.fetchAssets(with: .image, options: nil), o = PHImageRequestOptions(); o.isSynchronous = true; o.deliveryMode = .highQualityFormat; o.isNetworkAccessAllowed = false
    var alive = Set<String>()
    for i in 0..<all.count { autoreleasepool {
      let a = all.object(at: i), key = "photos://" + a.localIdentifier, m = Int((a.modificationDate ?? a.creationDate ?? .distantPast).timeIntervalSince1970); alive.insert(key); if known[key] == m { return }
      let name = PHAssetResource.assetResources(for: a).first?.originalFilename ?? "Photo", day = a.creationDate?.formatted(date: .long, time: .shortened) ?? ""
      var words = ""; PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: o) { img, _ in
        if let c = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) { words = ImageReader.describe(c) ?? "" } }
      store.put(path: key, modified: m, title: name, body: [name, day, words].joined(separator: "\n"))
    } }
    for p in known.keys where p.hasPrefix("photos://") && !alive.contains(p) { store.remove(path: p) }
  }
}
