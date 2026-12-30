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
  private var _files: FileIndex, stream: FSEventStreamRef?, ledger = ChangeLedger(), dirty = false, reading = false, lastScan = Date.distantPast
  private var _status = "Starting…"
  public var onChange: (() -> Void)?

  private static func roots(_ home: String) -> [String] { [home, "/Applications", "/System/Applications", "/Library", "/Users/Shared", "/opt", "/usr/local"] }

  public init() { _files = FileIndex(snapshot: snapshot) ?? FileIndex() }
  public var files: FileIndex { lock.lock(); defer { lock.unlock() }; return _files }
  public var status: String { lock.lock(); defer { lock.unlock() }; return _status }
  private func setStatus(_ s: String) { lock.lock(); _status = s; lock.unlock(); DispatchQueue.main.async { self.onChange?() } }

  public static var hasFullDiskAccess: Bool {
    canOpenAny(["/Library/Application Support/com.apple.TCC/TCC.db", NSHomeDirectory() + "/Library/Safari", NSHomeDirectory() + "/Library/Mail"])
  }
  /// Several places only Full Disk Access unlocks, because macOS moves or removes them between versions.
  public static func canOpenAny(_ paths: [String]) -> Bool { paths.contains { let fd = open($0, O_RDONLY); if fd >= 0 { close(fd) }; return fd >= 0 } }
  public func start() { watch(); work.async { self.scan() }; tick() }

  private func scan() {
    lock.lock(); ledger.beginScan(); lock.unlock()
    let t = Date(); if files.count == 0 { setStatus("Indexing your Mac…") }
    let i = FileIndex(); i.skipsLibrary = !Self.hasFullDiskAccess
    i.scan(roots: Self.roots(home))
    history.reload(); i.setBoosts(boosts())
    lock.lock(); _files = i; ledger.endScan(); lastScan = Date(); dirty = true; lock.unlock()
    drain(); _ = files.save(to: snapshot); apps.reload()
    NSLog("Blink: indexed %d items in %.1fs, full access %d", files.count, Date().timeIntervalSince(t), Self.hasFullDiskAccess ? 1 : 0)
    setStatus(files.count.formatted() + " items"); readContents()
  }
  private func watch() {
    var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
      let me = Unmanaged<IndexService>.fromOpaque(info!).takeUnretainedValue(), p = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]; var overflow = false, changed: [String] = []
      for k in 0..<n {
        if flags[k] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { overflow = true }
        let d = p[k].count > 1 && p[k].hasSuffix("/") ? String(p[k].dropLast()) : p[k]
        if !d.hasPrefix(IndexService.support) { changed.append(d) }
      }
      me.lock.lock(); me.ledger.report(changed, lost: overflow); let busy = me.ledger.scanning; me.lock.unlock()
      if !busy { me.work.async { me.catchUp() } }   // a running scan finishes with its own drain
    }
    stream = FSEventStreamCreate(nil, cb, &ctx, Self.roots(home) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.7, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot))
    if let s = stream { FSEventStreamSetDispatchQueue(s, DispatchQueue(label: "blink.events", qos: .utility)); FSEventStreamStart(s) }
  }
  /// Reads what changed, or everything when reports were lost. Rescans wait a minute between them; `tick` picks up one that had to wait.
  private func catchUp() {
    lock.lock(); let rescan = ledger.lost && Date().timeIntervalSince(lastScan) > 60; lock.unlock()
    if rescan { scan() } else { drain() }
  }
  private func drain() {
    lock.lock(); let p = ledger.take(); if !p.isEmpty { dirty = true }; lock.unlock()
    let f = files; for d in p { f.sync(directory: d) }
    if p.contains(where: { $0.hasPrefix("/Applications") || $0 == home + "/Applications" }) { apps.reload() }
  }
  private func tick() {
    DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 120) { [weak self] in
      guard let self else { return }
      self.work.async { self.catchUp(); let f = self.files; if f.deadCount > max(50_000, f.count / 3) { self.scan() } else { _ = f.save(to: self.snapshot); self.readContents() } }
      self.refreshHistory(); self.usage.flush(); self.tick()
    }
  }
  public func shutdown() { usage.flush(); _ = files.save(to: snapshot) }
  /// How much the user uses something: macOS history plus Blink's own.
  public func rank(_ p: String) -> Int { min(120, history.rank(p) + usage.boost(p)) }
  private func boosts() -> [String: Int] { var b = history.all; for p in usage.top(500) { b[p] = min(120, (b[p] ?? 0) + usage.boost(p)) }; return b }
  /// Cheap enough to call each time the window opens.
  public func refreshHistory() { DispatchQueue.global(qos: .utility).async { if self.history.reload(maxAge: 15) { self.files.setBoosts(self.boosts()) } } }
  public func top(_ n: Int) -> [String] {
    Array(boosts().sorted { ($0.value, $1.key) > ($1.value, $0.key) }.lazy.map(\.key).filter { !$0.hasPrefix("/System/Library") && FileManager.default.fileExists(atPath: $0) }.prefix(n))
  }
  public func rescan() { work.async { self.scan() } }

  // MARK: contents
  static let junk: Set = ["node_modules", "Library", "site-packages", "__pycache__", "venv", "DerivedData", "Pods", "vendor", "dist", "build", "target"]
  private func wanted(_ h: FileHit) -> Bool {
    guard !h.isDirectory, h.size > 0, h.path.hasPrefix(home + "/") else { return false }
    let parts = h.path.dropFirst(home.count + 1).split(separator: "/")
    if parts.dropLast().contains(where: { $0.hasPrefix(".") || Self.junk.contains(String($0)) }) { return h.path.hasPrefix(home + "/Library/Mobile Documents/") }
    if h.kind == .image { return h.size > 8_000 && h.size < 60_000_000 && !h.path.hasSuffix(".svg") }
    return h.kind == .code ? h.size < 500_000 : h.size < 80_000_000
  }
  private func readContents() {
    lock.lock(); let go = dirty && !reading; if go { dirty = false; reading = true }; lock.unlock()
    guard go, let store = content else { return }
    reader.async { [self] in
      defer { lock.lock(); reading = false; lock.unlock(); setStatus(files.count.formatted() + " items") }
      let f = files, known = store.allModified()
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
      readPhotos(store, known)
    }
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
