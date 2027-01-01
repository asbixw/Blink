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
  s.utf8CString.withUnsafeBufferPointer { buf in
    let len = max(0, buf.count - 1)
    return withUnsafeTemporaryAllocation(of: CChar.self, capacity: len + 1) { out in
      let n = cs_fold(buf.baseAddress, len, out.baseAddress)
      out[n] = 0
      return String(cString: out.baseAddress!)
    }
  }
}

private let enToRu: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("`qwertyuiop[]asdfghjkl;'zxcvbnm,.", "ёйцукенгшщзхъфывапролджэячсмитьбю"))
private let ruToEn: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("ёйцукенгшщзхъфывапролджэячсмитьбю", "`qwertyuiop[]asdfghjkl;'zxcvbnm,."))

/// Text typed with the wrong Russian/English keyboard layout active, mapped to the other one.
public func swapLayout(_ s: String) -> String? {
  let l = s.lowercased(), cyr = l.contains { ruToEn[$0] != nil }, map = cyr ? ruToEn : enToRu
  let r = String(l.map { map[$0] ?? $0 })
  return r == l ? nil : r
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
  public func trimCache() { cs_trim_cache(x) }
  public func save(to file: String) -> Bool { cs_save(x, file) }

  /// Non-hidden, non-junk files of the given kinds, collected in a single low-overhead pass.
  public func cleanFiles(kinds: KindMask, limit: Int = 200_000) -> [FileHit] {
    var ids = [Int32](repeating: 0, count: limit)
    cs_rdlock(x); defer { cs_unlock(x) }
    let n = Int(cs_collect_clean(x, kinds.rawValue, &ids, Int32(limit)))
    return materialize(ids[..<n])
  }
  /// Direct child files of `directory` matching `kinds`.
  public func files(in directory: String, kinds: KindMask, limit: Int = 10_000) -> [FileHit] {
    var ids = [Int32](repeating: 0, count: limit)
    cs_rdlock(x); defer { cs_unlock(x) }
    let n = Int(cs_dir_files(x, directory, kinds.rawValue, &ids, Int32(limit)))
    return materialize(ids[..<n])
  }
  private func materialize(_ ids: ArraySlice<Int32>) -> [FileHit] {
    var buf = [CChar](repeating: 0, count: 4096)
    return ids.map { id in
      _ = cs_path(x, id, &buf, buf.count); let i = cs_info(x, id)
      return FileHit(path: String(cString: buf), size: i.size, modified: Date(timeIntervalSince1970: Double(i.mtime)), kind: KindMask(rawValue: i.kind), isDirectory: i.isDir, score: 0)
    }
  }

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
      _ = cs_path(x, h.idx, &buf, buf.count); let i = cs_info(x, h.idx)
      return FileHit(path: String(cString: buf), size: i.size,
                     modified: Date(timeIntervalSince1970: Double(i.mtime)), kind: KindMask(rawValue: i.kind), isDirectory: i.isDir, score: Int(h.score))
    }
  }
}
