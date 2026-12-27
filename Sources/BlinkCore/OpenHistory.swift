import CoreServices
import Foundation

/// What the user opens, from any app: macOS records a last-used date and a use count per file. Nothing leaves this Mac.
public final class OpenHistory: @unchecked Sendable {
  private let lock = NSLock(); private var ranks: [String: Int] = [:], loaded = Date.distantPast
  public init() {}
  /// 1...90: up to 45 for how recently, up to 45 for how often.
  public static func rank(uses: Int, last: Date, now: Date = Date()) -> Int {
    let days = now.timeIntervalSince(last) / 86400, recent = days < 1 ? 45 : days < 3 ? 38 : days < 7 ? 30 : days < 30 ? 18 : days < 90 ? 8 : 1
    return recent + min(45, Int(log2(Double(1 + max(0, uses))) * 4.5))
  }
  public func rank(_ p: String) -> Int { lock.lock(); defer { lock.unlock() }; return ranks[p] ?? 0 }
  public var all: [String: Int] { lock.lock(); defer { lock.unlock() }; return ranks }
  /// Returns false when loaded less than `maxAge` ago or nothing could be read.
  @discardableResult public func reload(maxAge: TimeInterval = 0) -> Bool {
    lock.lock(); let fresh = Date().timeIntervalSince(loaded) < maxAge; if !fresh { loaded = Date() }; lock.unlock(); if fresh { return false }
    guard let q = MDQueryCreate(nil, "kMDItemLastUsedDate >= $time.today(-365)" as CFString, nil, nil), MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return false }
    var r: [String: Int] = [:]
    for i in 0..<MDQueryGetResultCount(q) {
      guard let raw = MDQueryGetResultAtIndex(q, i) else { continue }; let m = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
      guard let p = MDItemCopyAttribute(m, kMDItemPath) as? String, let d = MDItemCopyAttribute(m, kMDItemLastUsedDate) as? Date else { continue }
      r[p] = Self.rank(uses: (MDItemCopyAttribute(m, "kMDItemUseCount" as CFString) as? Int) ?? 1, last: d)
    }
    if r.isEmpty { return false }
    lock.lock(); ranks = r; lock.unlock(); return true
  }
}

/// Folders people look for by name, whatever they are called on disk.
public enum Places {
  private static let list: [(Item, [NameKey])] = {
    let h = NSHomeDirectory()
    let rows: [(String, String, [String])] = [("Trash", h + "/.Trash", ["Bin", "Корзина"]), ("Downloads", h + "/Downloads", ["Загрузки"]), ("Desktop", h + "/Desktop", ["Рабочий стол"]), ("Documents", h + "/Documents", ["Документы"]),
      ("Pictures", h + "/Pictures", ["Изображения"]), ("Movies", h + "/Movies", ["Фильмы"]), ("Music", h + "/Music", ["Музыка"]), ("Applications", "/Applications", ["Программы"]), ("Home", h, [(h as NSString).lastPathComponent]),
      ("iCloud Drive", h + "/Library/Mobile Documents/com~apple~CloudDocs", [])]
    return rows.map { (Item(.file, $0.0, "Folder", target: $0.1), ([$0.0] + $0.2).map(NameKey.init)) }
  }()
  public static func search(_ q: String) -> [(Item, Int)] {
    let f = foldText(q).trimmingCharacters(in: .whitespaces)
    return list.compactMap { i, k -> (Item, Int)? in let s = k.map { $0.score(f) }.max() ?? 0; return s >= 750 ? (i, s) : nil }.sorted { $0.1 > $1.1 }
  }
}
