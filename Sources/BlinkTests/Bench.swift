import Foundation
import BlinkCore

func bench() {
  let home = NSHomeDirectory(), t = Date(), i = FileIndex()
  i.scan(roots: [home, "/Applications", "/System/Applications", "/Library", "/Users/Shared", "/opt", "/usr/local"])
  print(String(format: "scan: %d items in %.2fs", i.count, Date().timeIntervalSince(t)))
  let f = NSTemporaryDirectory() + "bench.idx"; var s = Date(); _ = i.save(to: f); print(String(format: "save %.0fms", Date().timeIntervalSince(s) * 1000))
  s = Date(); let j = FileIndex(snapshot: f)!; print(String(format: "load %.0fms", Date().timeIntervalSince(s) * 1000)); try? FileManager.default.removeItem(atPath: f)
  for q in ["a", "main", "todo list", "orbit index", "anatomy", "readme.md", "chrome", "qzxjwv", "presentaton", "дек"] {
    var ms: [Double] = [], r: [FileHit] = []
    for _ in 0..<15 { let s = Date(); r = j.search(q, limit: 50); ms.append(Date().timeIntervalSince(s) * 1000) }
    ms.sort(); print(String(format: "%-12@ median %5.1fms  worst %5.1fms  %d hits", q as NSString, ms[7], ms[14], r.count)); for h in r.prefix(3) { print("     \(h.score) \(h.path.replacingOccurrences(of: home, with: "~"))") }
  }
}
