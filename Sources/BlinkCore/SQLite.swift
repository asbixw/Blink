import Foundation
import SQLite3

let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal serialized SQLite wrapper.
final class Database: @unchecked Sendable {
  private var db: OpaquePointer?
  private let lock = NSRecursiveLock()
  init?(file: String) {
    // create with private permissions before SQLite touches it
    let fd = open(file, O_CREAT | O_RDWR, 0o600); if fd >= 0 { close(fd) }
    chmod(file, 0o600)
    guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return nil }
    sqlite3_busy_timeout(db, 3000); run("PRAGMA journal_mode=WAL"); run("PRAGMA synchronous=NORMAL"); run("PRAGMA cache_size=-1000")
  }
  deinit { sqlite3_close_v2(db) }
  func releaseMemory() { lock.lock(); defer { lock.unlock() }; sqlite3_db_release_memory(db) }
  @discardableResult func run(_ sql: String, _ args: [Any?] = [], row: ((OpaquePointer) -> Void)? = nil) -> Bool {
    lock.lock(); defer { lock.unlock() }
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let s = st else { return false }
    defer { sqlite3_finalize(s) }
    for (i, a) in args.enumerated() {
      let n = Int32(i + 1)
      switch a {
      case let v as String: sqlite3_bind_text(s, n, v, -1, sqliteTransient)
      case let v as Int: sqlite3_bind_int64(s, n, Int64(v))
      case let v as Double: sqlite3_bind_double(s, n, v)
      case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(s, n, $0.baseAddress, Int32(v.count), sqliteTransient) }
      default: sqlite3_bind_null(s, n)
      }
    }
    while true { switch sqlite3_step(s) { case SQLITE_ROW: row?(s); case SQLITE_DONE: return true; default: return false } }
  }
  func atomically(_ body: () -> Void) { lock.lock(); run("BEGIN"); body(); run("COMMIT"); lock.unlock() }
  var lastID: Int { Int(sqlite3_last_insert_rowid(db)) }
}
func text(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
func int(_ s: OpaquePointer, _ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
