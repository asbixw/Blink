import Foundation

public struct ContentHit: Sendable { public let path, title, snippet: String }

/// Full-text index of what is inside documents and pictures.
public final class ContentStore: @unchecked Sendable {
  private let db: Database
  public init?(file: String) {
    guard let d = Database(file: file) else { return nil }; db = d
    db.run("CREATE TABLE IF NOT EXISTS docs(id INTEGER PRIMARY KEY, path TEXT UNIQUE, modified INTEGER, title TEXT)")
    guard db.run("CREATE VIRTUAL TABLE IF NOT EXISTS ft USING fts5(body, tokenize=\"unicode61 remove_diacritics 2\", prefix='2 3')") else { return nil }
  }
  /// An empty body still records the file so it is not re-read until it changes.
  public func put(path: String, modified: Int, title: String? = nil, body: String) {
    db.atomically {
      remove(path: path)
      db.run("INSERT INTO docs(path, modified, title) VALUES(?,?,?)", [path, modified, title ?? (path as NSString).lastPathComponent]); let id = db.lastID
      if !body.isEmpty { db.run("INSERT INTO ft(rowid, body) VALUES(?,?)", [id, String(body.prefix(200_000))]) }
    }
  }
  public func remove(path: String) {
    db.run("DELETE FROM ft WHERE rowid IN (SELECT id FROM docs WHERE path=?)", [path]); db.run("DELETE FROM docs WHERE path=?", [path])
  }
  public func remove(paths: [String]) {
    guard !paths.isEmpty else { return }
    db.atomically { for p in paths { remove(path: p) } }
  }
  public func modified(path: String) -> Int? { var r: Int?; db.run("SELECT modified FROM docs WHERE path=?", [path]) { r = int($0, 0) }; return r }
  public func modified(under directory: String) -> [String: Int] {
    var r: [String: Int] = [:]
    db.run("SELECT path, modified FROM docs WHERE path >= ? AND path < ?", [directory + "/", directory + "0"]) { r[text($0, 0)] = int($0, 1) }
    return r
  }
  public func allModified() -> [String: Int] { var r: [String: Int] = [:]; db.run("SELECT path, modified FROM docs") { r[text($0, 0)] = int($0, 1) }; return r }
  public func releaseMemory() { db.releaseMemory() }
  public var count: Int { var r = 0; db.run("SELECT count(*) FROM docs") { r = int($0, 0) }; return r }
  public func search(_ q: String, limit: Int) -> [ContentHit] {
    let words = q.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    guard !words.isEmpty else { return [] }
    let m = words.enumerated().map { "\"\($1)\"" + ($0 == words.count - 1 || $1.count > 2 ? "*" : "") }.joined(separator: " ")
    var r: [ContentHit] = []
    // rank first, build snippets only for the rows shown
    db.run("SELECT d.path, d.title, snippet(ft, 0, '', '', '…', 14) FROM ft JOIN docs d ON d.id = ft.rowid WHERE ft MATCH ? ORDER BY rank LIMIT ?", [m, limit]) {
      r.append(ContentHit(path: text($0, 0), title: text($0, 1), snippet: text($0, 2).split(whereSeparator: \.isWhitespace).joined(separator: " "))) }
    return r
  }
}
