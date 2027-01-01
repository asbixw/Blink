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
  private var _files: FileIndex, stream: FSEventStreamRef?, ledger = ChangeLedger(), contentDirs = Set<String>(), fullContentScan = false, photosDirty = true, reading = false, lastScan = Date.distantPast, lastPhotos = Date.distantPast
  /// `active`: the window is open. `due`: when the planned background catch-up runs. `unsaved`: the snapshot is behind.
  private var active = false, due: Date?, unsaved = false, lastSave = Date.distantPast
  private var _status = "Starting…"
  public var onChange: (() -> Void)?
  private var contentDirty: Bool { fullContentScan || !contentDirs.isEmpty }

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
  public func start() {
    watch()
    let qos: DispatchQoS = files.count > 0 ? .background : .utility
    work.async(qos: qos, flags: .enforceQoS) { self.scan() }
    hourly()
  }

  private func scan() {
    let initial = files.count == 0
    lock.lock(); ledger.beginScan(); lock.unlock()
    let t = Date(); if initial { setStatus("Indexing your Mac…") }
    let i = FileIndex(); i.skipsLibrary = !Self.hasFullDiskAccess
    i.scan(roots: Self.roots(home))
    history.reload(); i.setBoosts(boosts())
    lock.lock(); _files = i; ledger.endScan(); lastScan = Date(); fullContentScan = true; contentDirs.removeAll(); photosDirty = true; lock.unlock()
    drain(); save(); apps.reload()
    NSLog("Blink: indexed %d items in %.1fs, full access %d", files.count, Date().timeIntervalSince(t), Self.hasFullDiskAccess ? 1 : 0)
    setStatus(files.count.formatted() + " items"); readContents(initial ? .utility : .background)
  }
  private func watch() {
    var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
      let me = Unmanaged<IndexService>.fromOpaque(info!).takeUnretainedValue(), p = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]; var overflow = false, changed: [String] = [], readable: [String] = [], photos = false
      for k in 0..<n {
        if flags[k] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { overflow = true }
        let d = p[k].count > 1 && p[k].hasSuffix("/") ? String(p[k].dropLast()) : p[k]
        if !d.hasPrefix(IndexService.support) { changed.append(d); if d.contains(".photoslibrary") { photos = true } else if IndexService.mayHoldContents(d, home: me.home) { readable.append(d) } }
      }
      me.lock.lock(); me.ledger.report(changed, lost: overflow); if !readable.isEmpty { me.contentDirs.formUnion(readable) }; if photos { me.photosDirty = true }; let now = me.active && !me.ledger.scanning; me.lock.unlock()
      if now { me.work.async(qos: .userInitiated) { me.catchUp() } } else { me.later() }
    }
    // 3s coalescing cuts background FSEvent wakeups; opening the window flushes the stream immediately.
    stream = FSEventStreamCreate(nil, cb, &ctx, Self.roots(home) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3.0, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot))
    if let s = stream { FSEventStreamSetDispatchQueue(s, DispatchQueue(label: "blink.events", qos: .background)); FSEventStreamStart(s) }
  }
  private func flushEvents() { if let s = stream { FSEventStreamFlushSync(s) } }
  /// Opening the window brings the list up to date at once; while it is hidden, changes wait and are read together.
  /// `fresh` runs on the main thread when the list and the open history are current.
  public func setActive(_ on: Bool, fresh: (() -> Void)? = nil) {
    lock.lock(); let was = active; active = on; lock.unlock()
    if !on {
      if was { DispatchQueue.global(qos: .background).async { self.usage.flush(); self.files.trimCache(); self.content?.releaseMemory(); self.clipboard?.releaseMemory() } }
      return
    }
    work.async(qos: .userInitiated, flags: .enforceQoS) { [self] in
      flushEvents(); catchUp(); if history.reload(maxAge: 300) { files.setBoosts(boosts()) }
      if let fresh { DispatchQueue.main.async(execute: fresh) }
    }
  }
  /// Plans one catch-up, together with reading new contents: within 2 minutes when the user's own files changed, within 10 for
  /// the caches and logs macOS keeps rewriting. A sooner plan replaces a later one.
  private func later() {
    lock.lock(); let at = Date() + (contentDirty || ledger.lost ? 120 : 600), go = due.map { at < $0 - 1 } ?? true; if go { due = at }; lock.unlock(); guard go else { return }
    work.asyncAfter(deadline: .now() + at.timeIntervalSinceNow, qos: .background, flags: .enforceQoS) { [self] in
      lock.lock(); let mine = due == at; if mine { due = nil }; lock.unlock(); guard mine else { return }; catchUp(scheduleContents: false); readContents(.background)
    }
  }
  private func hourly() {
    DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 3600) { [weak self] in
      guard let self else { return }
      let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      self.lock.lock()
      if (auth == .authorized || auth == .limited) && Date().timeIntervalSince(self.lastPhotos) >= 6 * 3600 { self.photosDirty = true }
      self.lock.unlock()
      self.work.async(qos: .background, flags: .enforceQoS) {
        self.catchUp(scheduleContents: false)
        self.lock.lock(); let needSave = self.unsaved; self.lock.unlock()
        if needSave { self.save() }
        self.readContents(.background)
      }
      self.usage.flush(); self.hourly()
    }
  }
  /// The snapshot only speeds up the next launch and serves the `blink` command, so it is written rarely.
  private func save() { lock.lock(); unsaved = false; lastSave = Date(); lock.unlock(); _ = files.save(to: snapshot) }
  /// Makes the snapshot current for the `blink` command, unless it was just written.
  public func saveForReader(_ done: @escaping () -> Void) {
    work.async(qos: .userInitiated, flags: .enforceQoS) { [self] in
      lock.lock(); let old = Date().timeIntervalSince(lastSave) > 20; lock.unlock()
      if old { flushEvents(); catchUp(); lock.lock(); let go = unsaved; lock.unlock(); if go { save() } }; done()
    }
  }
  /// Reads what changed, or everything when reports were lost. Rescans wait a minute between them; `later` picks up one that had to wait.
  private func catchUp(scheduleContents: Bool = true) {
    lock.lock(); let rescan = ledger.lost && Date().timeIntervalSince(lastScan) > 60; lock.unlock()
    if rescan { scan() } else { drain(); let f = files; if f.deadCount > max(50_000, f.count / 3) { scan() } }
    lock.lock(); let more = ledger.lost || (scheduleContents && (contentDirty || photosDirty)); lock.unlock(); if more { later() }
  }
  private func drain() {
    lock.lock(); let p = ledger.take(); if !p.isEmpty { unsaved = true }; lock.unlock()
    let f = files; for d in p { f.sync(directory: d) }
    if p.contains(where: { $0.hasPrefix("/Applications") || $0 == home + "/Applications" }) { apps.reload() }
  }
  public func shutdown() { usage.flush(); lock.lock(); let go = unsaved || !FileManager.default.fileExists(atPath: snapshot); lock.unlock(); if go { save() } }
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
    lock.lock()
    let full = fullContentScan, dirs = contentDirs, photos = photosDirty
    let go = (full || !dirs.isEmpty || photos) && !reading
    if go { fullContentScan = false; contentDirs.removeAll(); photosDirty = false; reading = true }
    lock.unlock()
    guard go, let store = content else { return }
    reader.async(qos: qos, flags: .enforceQoS) { [self] in readChanged(store, full: full, dirs: dirs, photosToo: photos, qos: qos) }
  }
  private func readChanged(_ store: ContentStore, full: Bool, dirs: Set<String>, photosToo: Bool, qos: DispatchQoS) {
    var showedProgress = false
    defer {
      store.releaseMemory()
      lock.lock(); reading = false; lock.unlock()
      if showedProgress { setStatus(files.count.formatted() + " items") }
    }
    if full || !dirs.isEmpty { showedProgress = readFiles(store, full: full, dirs: dirs, f: files, qos: qos) }
    if photosToo { readPhotos(store) }
  }
  private func readFiles(_ store: ContentStore, full: Bool, dirs: Set<String>, f: FileIndex, qos: DispatchQoS) -> Bool {
    let kinds: KindMask = [.document, .image, .code]
    var known: [String: Int] = [:], candidates: [FileHit] = []
    if full {
      known = store.allModified()
      store.remove(paths: known.keys.filter { !$0.hasPrefix("photos://") && !f.contains($0) })
      candidates = f.cleanFiles(kinds: kinds)
    } else {
      var dead: [String] = []
      for d in dirs {
        for (p, m) in store.modified(under: d) { if f.contains(p) { known[p] = m } else { dead.append(p) } }
        candidates += f.files(in: d, kinds: kinds)
      }
      store.remove(paths: dead)
    }
    let todo = candidates.filter { wanted($0) && known[$0.path] != Int($0.modified.timeIntervalSince1970) }
    guard !todo.isEmpty else { return false }
    let showProgress = todo.count >= 10
    func process(_ h: FileHit, _ n: Int) {
      if showProgress, n % 25 == 0 { setStatus("Reading contents: \(n.formatted()) of \(todo.count.formatted())") }
      while ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { sleep(30) }
      autoreleasepool {
        var st = stat(); guard lstat(h.path, &st) == 0, st.st_flags & 0x4000_0000 == 0 else { return }   // cloud-only: do not download
        let body = h.kind == .image ? ImageReader.describe(path: h.path) : TextExtractor.text(path: h.path)
        store.put(path: h.path, modified: Int(h.modified.timeIntervalSince1970), body: body ?? "")
      }
    }
    if qos == .background || todo.count <= 2 {
      for (n, h) in todo.enumerated() { process(h, n) }
    } else {
      let next = NSLock(); var taken = 0
      DispatchQueue.concurrentPerform(iterations: min(4, todo.count)) { _ in
        while true {
          next.lock(); let n = taken; taken += 1; next.unlock(); guard n < todo.count else { return }
          process(todo[n], n)
        }
      }
    }
    NSLog("Blink: read contents of %d files", todo.count)
    return showProgress
  }
  private func readPhotos(_ store: ContentStore) {
    var ok = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    if ok == .notDetermined { let s = DispatchSemaphore(value: 0); PHPhotoLibrary.requestAuthorization(for: .readWrite) { ok = $0; s.signal() }; s.wait() }
    guard ok == .authorized || ok == .limited else { return }
    lock.lock(); lastPhotos = Date(); lock.unlock()
    let known = store.modified(under: "photos:/")
    let all = PHAsset.fetchAssets(with: .image, options: nil), o = PHImageRequestOptions(); o.isSynchronous = true; o.deliveryMode = .highQualityFormat; o.isNetworkAccessAllowed = false
    var alive = Set<String>()
    for i in 0..<all.count { autoreleasepool {
      let a = all.object(at: i), key = "photos://" + a.localIdentifier, m = Int((a.modificationDate ?? a.creationDate ?? .distantPast).timeIntervalSince1970); alive.insert(key); if known[key] == m { return }
      while ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { sleep(30) }
      let name = PHAssetResource.assetResources(for: a).first?.originalFilename ?? "Photo", day = a.creationDate?.formatted(date: .long, time: .shortened) ?? ""
      var words = ""; PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: o) { img, _ in
        if let c = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) { words = ImageReader.describe(c) ?? "" } }
      store.put(path: key, modified: m, title: name, body: [name, day, words].joined(separator: "\n"))
    } }
    store.remove(paths: known.keys.filter { !alive.contains($0) })
  }
}
