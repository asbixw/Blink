import Foundation
import BlinkCore

var passed = 0, failed = 0
func test(_ name: String, _ body: () throws -> Bool) {
  let ok = (try? body()) ?? false
  if ok { passed += 1; print("  ok   \(name)") } else { failed += 1; print("  FAIL \(name)") }
}
func names(_ i: FileIndex, _ q: String, kinds: KindMask = .all) -> [String] {
  i.search(q, kinds: kinds, limit: 20).map(\.name)
}
func tempDir() -> String {
  let d = NSTemporaryDirectory() + "blink-" + UUID().uuidString
  try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
  return URL(fileURLWithPath: d).resolvingSymlinksInPath().path
}
func write(_ p: String, _ s: String = "x") { FileManager.default.createFile(atPath: p, contents: Data(s.utf8)) }

if CommandLine.arguments.contains("bench") { bench(); exit(0) }
changeModelTests()
if CommandLine.arguments.contains("verify") { print("\(passed) passed, \(failed) failed"); exit(failed == 0 ? 0 : 1) }
fileIndexTests()
storeTests()
appTests()
print("\(passed) passed, \(failed) failed"); exit(failed == 0 ? 0 : 1)
