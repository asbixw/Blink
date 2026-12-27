import CScan
import Foundation

public struct KindMask: OptionSet, Sendable, Hashable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let all = KindMask(rawValue: .max)
  public static let folder = KindMask(rawValue: 2), app = KindMask(rawValue: 4), image = KindMask(rawValue: 8), video = KindMask(rawValue: 16)
  public static let audio = KindMask(rawValue: 32), document = KindMask(rawValue: 64), code = KindMask(rawValue: 128), archive = KindMask(rawValue: 256)
}

public struct FileHit: Sendable {
  public let path: String, size: UInt64, modified: Date, kind: KindMask, isDirectory: Bool, score: Int
  public var name: String { (path as NSString).lastPathComponent }
}

public func foldText(_ s: String) -> String {
  let u = Array(s.utf8CString.dropLast())
  var out = [CChar](repeating: 0, count: u.count + 1)
  let n = cs_fold(u, u.count, &out)
  return String(decoding: out[..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// Text typed with the wrong Russian/English keyboard layout active, mapped to the other one.
public func swapLayout(_ s: String) -> String? {
  let en = Array("`qwertyuiop[]asdfghjkl;'zxcvbnm,."), ru = Array("ёйцукенгшщзхъфывапролджэячсмитьбю")
  let l = Array(s.lowercased()), cyr = l.contains { ru.contains($0) }
  let map = Dictionary(uniqueKeysWithValues: cyr ? zip(ru, en) : zip(en, ru))
  let r = String(l.map { map[$0] ?? $0 })
  return r == s.lowercased() ? nil : r
}

public final class FileIndex: @unchecked Sendable {
  private let x: OpaquePointer
  public init() { x = cs_new() }
  public init?(snapshot: String) { guard let p = cs_load(snapshot) else { return nil }; x = p }
  deinit { cs_free(x) }

  public var deadCount: Int { Int(cs_dead(x)) }
  public var skipsLibrary = false { didSet { cs_skip_library(x, skipsLibrary) } }
  public var count: Int { Int(cs_count(x)) }
  public func add(path: String, modified: Date = .init(timeIntervalSince1970: 0), size: UInt64 = 0) { cs_add_path(x, path, UInt32(modified.timeIntervalSince1970), size) }
  public func scan(roots: [String]) {
    let c = roots.map { strdup($0) }; defer { c.forEach { free($0) } }
    let p = c.map { UnsafePointer($0) }; cs_scan(x, p, Int32(p.count))
  }
  public func sync(directory: String) { cs_sync_dir(x, directory) }
  public func contains(_ path: String) -> Bool { cs_lookup(x, path) >= 0 }
  public func setBoost(path: String, _ b: UInt8) { cs_set_boost(x, path, b) }
  public func setBoosts(_ b: [String: Int]) { cs_clear_boosts(x); for (p, v) in b { cs_set_boost(x, p, UInt8(max(0, min(255, v)))) } }
  public func save(to file: String) -> Bool { cs_save(x, file) }

  /// Tries the query as typed, then in the other keyboard layout, then allowing one typo per word.
  public func search(_ query: String, kinds: KindMask = .all, limit: Int) -> [FileHit] {
    let direct = run(query, kinds, limit, fuzzy: false)
    if !direct.isEmpty { return direct }
    if let s = swapLayout(query) { let r = run(s, kinds, limit, fuzzy: false); if !r.isEmpty { return r } }
    return run(query, kinds, limit, fuzzy: true)
  }

  private func run(_ query: String, _ kinds: KindMask, _ limit: Int, fuzzy: Bool) -> [FileHit] {
    var ext: String?, words: [String] = []
    for w in foldText(query).split(whereSeparator: { $0 == " " || $0 == "/" }) {
      if w.hasPrefix("ext:") { ext = String(w.dropFirst(4)) } else if w.hasPrefix("*."), w.count > 2 { ext = String(w.dropFirst(2)) } else { words.append(String(w)) }
    }
    if ext == "" { ext = nil }
    if words.isEmpty && ext == nil && kinds == .all { return [] }
    let c = words.map { strdup($0) }; defer { c.forEach { free($0) } }
    var hits = [CSHit](repeating: CSHit(), count: limit)
    cs_rdlock(x); defer { cs_unlock(x) }
    let n = cs_search(x, c.map { UnsafePointer($0) }, Int32(c.count), kinds.rawValue, ext, fuzzy, &hits, Int32(limit))
    var buf = [CChar](repeating: 0, count: 4096)
    return hits[..<Int(n)].map { h in
      let len = cs_path(x, h.idx, &buf, buf.count), i = cs_info(x, h.idx)
      return FileHit(path: String(decoding: buf[..<len].map { UInt8(bitPattern: $0) }, as: UTF8.self), size: i.size,
                     modified: Date(timeIntervalSince1970: Double(i.mtime)), kind: KindMask(rawValue: i.kind), isDirectory: i.isDir, score: Int(h.score))
    }
  }
}
