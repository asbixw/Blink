import Foundation

public struct AppEntry: Sendable {
  public let name, path: String, keys: [NameKey]
  init(name: String, path: String, aliases: [String]) { self.name = name; self.path = path; keys = ([name] + aliases).map(NameKey.init) }
}

/// A name prepared once, so matching it on every keystroke costs almost nothing.
public struct NameKey: Sendable {
  let full: String, words: [String], initials: String, squashed: String, count: Int
  public init(_ name: String) {
    full = foldText(name); words = full.split { !$0.isLetter && !$0.isNumber }.map(String.init); initials = String(words.compactMap(\.first)); squashed = full.filter { $0.isLetter || $0.isNumber }; count = full.count
  }
  public func score(_ q: String) -> Int {
    if q.isEmpty { return 0 }; let n = q.utf8.count
    if full == q { return 1000 }; if full.hasPrefix(q) { return 900 - min(count - q.count, 50) }
    if words.contains(where: { $0.hasPrefix(q) }) { return 800 - min(count, 50) }
    if n > 1, initials.hasPrefix(q) { return 780 }
    if q.utf8.contains(32) { let parts = q.split(separator: " "); if parts.count > 1, parts.allSatisfy({ p in words.contains { $0.hasPrefix(p) } }) { return 760 } }
    if n > 2, squashed.hasPrefix(q) { return 900 }
    if n > 1, full.contains(q) { return 500 }
    let c = q.count
    if c >= 4, ([full] + words).contains(where: { w in w.first == q.first && (AppCatalog.editDistance(w, q) <= 1 || (c >= 5 && w.count > c && AppCatalog.editDistance(String(w.prefix(c)), q) <= 1)) }) { return 400 }
    return 0
  }
}

public final class AppCatalog: @unchecked Sendable {
  private var apps: [AppEntry] = []; private let lock = NSLock()
  public init() { reload() }
  public static let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications"]
  public func reload() {
    let fm = FileManager.default; var seen = Set<String>(), out: [AppEntry] = []
    func add(_ p: String) {
      guard seen.insert(p).inserted else { return }
      let file = ((p as NSString).lastPathComponent as NSString).deletingPathExtension; var shown = fm.displayName(atPath: p); if shown.hasSuffix(".app") { shown = String(shown.dropLast(4)) }
      out.append(AppEntry(name: shown, path: p, aliases: shown == file ? [] : [file]))
    }
    for f in Self.folders { for n in (try? fm.contentsOfDirectory(atPath: f)) ?? [] {
      if n.hasSuffix(".app") { add(f + "/" + n) }
      else if f == "/Applications", !n.contains(".") || n.hasPrefix("Python"), let sub = try? fm.contentsOfDirectory(atPath: f + "/" + n) { for s in sub where s.hasSuffix(".app") { add(f + "/" + n + "/" + s) } }
    } }
    add("/System/Library/CoreServices/Finder.app")
    lock.lock(); apps = out; lock.unlock()
  }
  public var all: [AppEntry] { lock.lock(); defer { lock.unlock() }; return apps }
  public func search(_ q: String) -> [(AppEntry, Int)] {
    let f = foldText(q).trimmingCharacters(in: .whitespaces); guard !f.isEmpty else { return [] }; let alt = swapLayout(f).map(foldText)
    return all.compactMap { a -> (AppEntry, Int)? in
      var s = a.keys.map { $0.score(f) }.max() ?? 0
      if s == 0, let alt { s = a.keys.map { $0.score(alt) }.max() ?? 0 }
      return s > 0 ? (a, s) : nil
    }.sorted { $0.1 > $1.1 }
  }
  /// 0 means no match. `query` must already be folded.
  public static func score(name: String, query q: String) -> Int { NameKey(name).score(q) }
  static func editDistance(_ a: String, _ b: String) -> Int {   // counts a swapped pair as one edit
    let a = Array(a), b = Array(b); if abs(a.count - b.count) > 1 { return 9 }; if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
    var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
    for i in 0...a.count { d[i][0] = i }; for j in 0...b.count { d[0][j] = j }
    for i in 1...a.count { for j in 1...b.count {
      d[i][j] = min(d[i-1][j] + 1, d[i][j-1] + 1, d[i-1][j-1] + (a[i-1] == b[j-1] ? 0 : 1))
      if i > 1, j > 1, a[i-1] == b[j-2], a[i-2] == b[j-1] { d[i][j] = min(d[i][j], d[i-2][j-2] + 1) } } }
    return d[a.count][b.count]
  }
}

public final class UsageStore: @unchecked Sendable {
  private struct Use: Codable { var n: Double; var at: Double }
  private var uses: [String: Use], dirty = false; private let file: String, lock = NSLock()
  public init(file: String) { self.file = file; uses = (try? JSONDecoder().decode([String: Use].self, from: Data(contentsOf: URL(fileURLWithPath: file)))) ?? [:] }
  private func value(_ u: Use) -> Double { u.n * pow(0.5, (Date().timeIntervalSince1970 - u.at) / (14 * 86400)) }   // halves every two weeks
  public func record(_ k: String) { lock.lock(); uses[k] = Use(n: (uses[k].map(value) ?? 0) + 1, at: Date().timeIntervalSince1970); dirty = true; lock.unlock() }
  public func boost(_ k: String) -> Int { lock.lock(); defer { lock.unlock() }; return uses[k].map { min(60, Int((log2(1 + value($0)) * 15).rounded())) } ?? 0 }
  public func top(_ n: Int) -> [String] { lock.lock(); defer { lock.unlock() }; return uses.sorted { value($0.value) > value($1.value) }.prefix(n).map(\.key) }
  public func flush() {
    lock.lock(); guard dirty else { lock.unlock(); return }; dirty = false; let d = try? JSONEncoder().encode(uses); lock.unlock()
    try? d?.write(to: URL(fileURLWithPath: file), options: .atomic)
  }
}

public enum Calculator {
  public static func evaluate(_ s: String) -> Double? {
    let t = s.lowercased().replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".").filter { !$0.isWhitespace }
    guard t.contains(where: \.isNumber), t.contains(where: { "+-*/^%(".contains($0) }), t.range(of: #"^\d{1,4}-\d{1,2}-\d{1,4}$"#, options: .regularExpression) == nil else { return nil }
    var p = Parser(c: Array(t)); guard let v = p.sum(), p.i == p.c.count, v.isFinite else { return nil }; return v
  }
  private struct Parser {
    let c: [Character]; var i = 0
    mutating func eat(_ x: Character) -> Bool { if i < c.count, c[i] == x { i += 1; return true }; return false }
    mutating func sum() -> Double? { guard var v = product() else { return nil }; while true { if eat("+") { guard let r = product() else { return nil }; v += r } else if eat("-") { guard let r = product() else { return nil }; v -= r } else { return v } } }
    mutating func product() -> Double? { guard var v = unary() else { return nil }; while true { if eat("*") { guard let r = unary() else { return nil }; v *= r } else if eat("/") { guard let r = unary() else { return nil }; v /= r } else { return v } } }
    mutating func unary() -> Double? { if eat("-") { return unary().map { -$0 } }; if eat("+") { return unary() }; return power() }
    mutating func power() -> Double? { guard let b = atom() else { return nil }; if eat("^") { return unary().map { pow(b, $0) } }; return b }
    mutating func atom() -> Double? {
      var v: Double
      if eat("(") { guard let r = sum(), eat(")") else { return nil }; v = r }
      else if i < c.count, c[i].isLetter {
        let s = i; while i < c.count, c[i].isLetter { i += 1 }; let f = String(c[s..<i])
        if f == "pi" { v = .pi } else { guard eat("("), let a = sum(), eat(")") else { return nil }
          switch f { case "sqrt": v = a.squareRoot(); case "sin": v = sin(a); case "cos": v = cos(a); case "tan": v = tan(a); case "ln": v = log(a); case "log": v = log10(a); case "abs": v = abs(a); case "round": v = a.rounded(); default: return nil } }
      } else { let s = i; while i < c.count, c[i].isASCII, c[i].isNumber || c[i] == "." { i += 1 }; guard let n = Double(String(c[s..<i])) else { return nil }; v = n }
      while eat("%") { v /= 100 }; return v
    }
  }
}
