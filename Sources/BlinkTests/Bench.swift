import Foundation
import BlinkCore

/// swift run -c release BlinkTests bench: types words letter by letter against the live index.
func bench() {
  let s = IndexService(); s.history.reload(); let e = SearchEngine(index: s), f = s.files
  func time(_ n: String, _ body: (String) -> Void) {
    var v: [Double] = []
    for _ in 0..<5 { for w in ["telegram", "trash", "ielts writing", "downloads", "math", "readme.md"] { for k in 1...w.count { let q = String(w.prefix(k)), t = DispatchTime.now().uptimeNanoseconds; body(q); v.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6) } } }
    v.sort(); print(String(format: "%-10@ median %6.3f ms  95%% %6.3f  worst %6.3f", n as NSString, v[v.count / 2], v[v.count * 95 / 100], v.last!))
  }
  print("\(f.count) items")
  time("names") { _ = f.search($0, limit: 60) }; time("apps") { _ = s.apps.search($0) }; time("places") { _ = Places.search($0) }; time("maths") { _ = Calculator.evaluate($0) }; time("all") { _ = e.instant($0, scope: .all) }; time("contents") { _ = e.deep($0, scope: .all) }
}
