import Foundation
import BlinkCore

/// Exhaustive check: once every change is reported or known to be lost, and nothing is left to read,
/// the list of files matches the disk, whatever order things happened in. Two folders stand for the
/// disk; each holds a number that goes up when something in it changes.
private enum Bug: CaseIterable { case none, lostIgnoredDuringScan, reportsDroppedDuringScan, trashUpdateUnlocked }
private enum Step: Hashable { case change(Int), report(Int), lose(Int), scanBegin, scanRead(Int), scanEnd, syncBegin, syncRead(Int), syncApply(Int), trashRead(Int), trashApply }
private enum Queue: Hashable { case idle, scan, sync }     // the serial `work` queue
private struct Trash: Hashable { var folder: Int, saw: Int, oldList: Bool }

private struct World: Hashable {
  var disk = [0, 0], list = [0, 0], unreported = [false, false], ledger = ChangeLedger(), queue = Queue.idle
  var scan: [Int?] = [nil, nil], want = [false, false], saw: [Int?] = [nil, nil], trash: Trash?
  static let names = ["/a", "/b"], maxChanges = 3
  static let steps: [Step] = [0, 1].flatMap { [.change($0), .report($0), .lose($0), .scanRead($0), .syncRead($0), .syncApply($0), .trashRead($0)] } + [.scanBegin, .scanEnd, .syncBegin, .trashApply]
  var correct: Bool { unreported != [false, false] || queue != .idle || trash != nil || !ledger.settled || list == disk }

  func after(_ s: Step, _ bug: Bug) -> World? {
    var w = self
    // cs_sync_dir reads and applies one folder under a lock
    let locked = bug != .trashUpdateUnlocked && (saw != [nil, nil] || trash != nil)
    switch s {
    case .change(let d): guard disk[0] + disk[1] < Self.maxChanges else { return nil }; w.disk[d] += 1; w.unreported[d] = true
    case .report(let d): guard unreported[d] else { return nil }; w.unreported[d] = false
      if !(bug == .reportsDroppedDuringScan && ledger.scanning) { w.ledger.report([Self.names[d]]) }
    case .lose(let d): guard unreported[d] else { return nil }; w.unreported[d] = false
      if !(bug == .lostIgnoredDuringScan && ledger.scanning) { w.ledger.report([], lost: true) }
    case .scanBegin: guard queue == .idle else { return nil }; w.queue = .scan; w.scan = [nil, nil]; w.ledger.beginScan()
    case .scanRead(let d): guard queue == .scan, scan[d] == nil else { return nil }; w.scan[d] = disk[d]
    case .scanEnd: guard queue == .scan, let a = scan[0], let b = scan[1] else { return nil }
      w.list = [a, b]; w.scan = [nil, nil]; w.trash?.oldList = true; w.ledger.endScan(); w.queue = .idle
    case .syncBegin: guard queue == .idle else { return nil }; let t = w.ledger.take(); guard !t.isEmpty else { return nil }
      w.want = Self.names.map(t.contains); w.queue = .sync
    case .syncRead(let d): guard queue == .sync, want[d], saw[d] == nil, !locked else { return nil }; w.saw[d] = disk[d]
    case .syncApply(let d): guard let v = saw[d] else { return nil }; w.list[d] = v; w.saw[d] = nil; w.want[d] = false; if w.want == [false, false] { w.queue = .idle }
    case .trashRead(let d): guard trash == nil, !locked else { return nil }; w.trash = Trash(folder: d, saw: disk[d], oldList: false)
    case .trashApply: guard let t = trash else { return nil }; if !t.oldList { w.list[t.folder] = t.saw }; w.trash = nil
    }
    return w
  }
}

/// Visits every reachable state, nearest first, so a failure comes with its shortest story.
private func explore(_ bug: Bug) -> (states: Int, failure: [Step]?) {
  var all = [World()], from: [(Int, Step)?] = [nil], seen: Set<World> = [all[0]], i = 0
  while i < all.count {
    for s in World.steps {
      guard let w = all[i].after(s, bug), seen.insert(w).inserted else { continue }
      all.append(w); from.append((i, s))
      if !w.correct { var path: [Step] = [], k = all.count - 1; while let (p, s) = from[k] { path.append(s); k = p }; return (all.count, path.reversed()) }
    }
    i += 1
  }
  return (all.count, nil)
}

/// A random tree of folders and files whose names all contain "n", changed at random.
private struct Tree {
  let root = tempDir(), f = FileManager.default; var rng: SystemRandomNumberGenerator = .init(), stamp = 1_000_000_000.0
  mutating func grow(_ p: String, _ depth: Int = 0) throws {
    for k in 0..<4 {
      switch Int.random(in: 0..<4, using: &rng) {
      case 0: break
      case 1 where depth < 3: try f.createDirectory(atPath: "\(p)/n\(k)", withIntermediateDirectories: true); try grow("\(p)/n\(k)", depth + 1)
      default: write("\(p)/n\(k)", String(repeating: "x", count: Int.random(in: 0..<3, using: &rng)))
      }
    }
    stamp += 1; try f.setAttributes([.modificationDate: Date(timeIntervalSince1970: stamp)], ofItemAtPath: p)
  }
  func isFolder(_ p: String) -> Bool { var d: ObjCBool = false; return f.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
  func folders() -> [String] { [root] + (f.enumerator(atPath: root)?.compactMap { $0 as? String }.map { root + "/" + $0 }.filter(isFolder) ?? []) }
  /// One change, and the folders macOS reports for it: a move is reported only for the folder it happened in.
  mutating func change() throws -> [String] {
    let dir = folders().randomElement(using: &rng)!, a = "\(dir)/n\(Int.random(in: 0..<4, using: &rng))", b = "\(dir)/n\(Int.random(in: 0..<4, using: &rng))"
    switch Int.random(in: 0..<3, using: &rng) {
    case 0: if isFolder(a) { return [] }; write(a, "xxxx"); return [dir]
    case 1: guard f.fileExists(atPath: a) else { return [] }; let gone = folders().filter { $0 == a || $0.hasPrefix(a + "/") }; try f.removeItem(atPath: a); return gone + [dir]
    default: guard a != b, f.fileExists(atPath: a), f.fileExists(atPath: b) else { return [] }
      try f.moveItem(atPath: a, toPath: dir + "/n-aside"); try f.moveItem(atPath: b, toPath: a); try f.moveItem(atPath: dir + "/n-aside", toPath: b); return [dir]
    }
  }
}
private func contents(_ i: FileIndex) -> [String] { i.search("n", limit: 20_000).map { "\($0.path) \($0.isDirectory) \($0.size)" }.sorted() }

func changeModelTests() {
  let r = explore(.none)
  if let f = r.failure { print("  error: the list can stay wrong after: " + f.map { "\($0)" }.joined(separator: " > ")) }
  print("  ok   (\(r.states) states explored)")
  test("formal: a settled list always matches the disk") { r.failure == nil && r.states > 1000 }
  for b in Bug.allCases where b != .none { test("formal: the check catches \(b)") { explore(b).failure != nil } }
  test("a folder swapped for another of the same name shows the new contents") {
    let d = tempDir(), f = FileManager.default
    for (p, t) in [("a", 1e9), ("b", 1.1e9)] { try f.createDirectory(atPath: "\(d)/\(p)/sub", withIntermediateDirectories: true); write("\(d)/\(p)/sub/from-\(p)")
      for q in ["\(p)/sub", p] { try f.setAttributes([.modificationDate: Date(timeIntervalSince1970: t)], ofItemAtPath: "\(d)/\(q)") } }
    let i = FileIndex(); i.scan(roots: [d])
    try f.moveItem(atPath: d + "/a", toPath: d + "/old"); try f.moveItem(atPath: d + "/b", toPath: d + "/a"); i.sync(directory: d)
    return i.contains(d + "/a/sub/from-b") && !i.contains(d + "/a/sub/from-a") && i.contains(d + "/old/sub/from-a") }
  test("updating folder by folder ends where a fresh scan would, 300 random trees") {
    for n in 0..<300 {
      var t = Tree(); defer { try? FileManager.default.removeItem(atPath: t.root) }
      try t.grow(t.root); let i = FileIndex(); i.scan(roots: [t.root])
      var told = Set<String>(); for _ in 0..<Int.random(in: 1...6) { told.formUnion(try t.change()) }
      for d in told { i.sync(directory: d) }
      let fresh = FileIndex(); fresh.scan(roots: [t.root])
      if contents(i) != contents(fresh) { let a = Set(contents(i)), b = Set(contents(fresh)); print("  error: tree \(n): extra \(Array(a.subtracting(b)).prefix(3)) missing \(Array(b.subtracting(a)).prefix(3))"); return false }
    }
    return true }
}
