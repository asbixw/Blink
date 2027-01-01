import Foundation
import BlinkCore

func fileIndexTests() {
  func make(_ paths: [String]) -> FileIndex { let i = FileIndex(); paths.forEach { i.add(path: $0) }; return i }
  test("finds a file by substring, ignoring case") {
    names(make(["/u/Docs/Budget 2026.xlsx", "/u/Docs/notes.txt"]), "budg") == ["Budget 2026.xlsx"] }
  test("nonsense finds nothing") { names(make(["/u/Docs/notes.txt"]), "qqqzzz").isEmpty }
  test("exact name ranks over prefix, prefix over middle") {
    names(make(["/u/myreport.txt", "/u/reporting.txt", "/u/report.txt"]), "report") == ["report.txt", "reporting.txt", "myreport.txt"] }
  test("every word must match, in name or parent folder") {
    names(make(["/u/Taxes/2025/invoice.pdf", "/u/Misc/invoice.pdf"]), "taxes invoice").count == 1 }
  test("word order does not matter") { names(make(["/u/annual budget plan.txt"]), "plan annual") == ["annual budget plan.txt"] }
  test("a parent-folder match alone does not list every child") {
    names(make(["/u/Taxes/a.pdf", "/u/Taxes/b.pdf"]), "taxes") == ["Taxes"] }
  test("cyrillic ignores case") { names(make(["/u/Отчёт Декабрь.docx"]), "отчет дек") == ["Отчёт Декабрь.docx"] }
  test("accents ignored, composed or decomposed") {
    names(make(["/u/Résumé.pdf", "/u/Re\u{301}sume\u{301} old.pdf"]), "resume").count == 2 }
  test("wrong keyboard layout still finds it") { names(make(["/u/budget.xlsx"]), "игвпуе") == ["budget.xlsx"] }
  test("one typo still finds it") { names(make(["/u/presentation.key"]), "presentaton") == ["presentation.key"] }
  test("kind filter") {
    names(make(["/u/cat.png", "/u/cat.txt"]), "cat", kinds: .image) == ["cat.png"] }
  test("extension filter in the query") { names(make(["/u/cat.png", "/u/cat.txt"]), "cat ext:txt") == ["cat.txt"] }
  test("real folders outrank node_modules and hidden folders") {
    names(make(["/u/p/node_modules/x/config.js", "/u/.cache/config.js", "/u/work/config.js"]), "config.js").count == 3 &&
    make(["/u/p/node_modules/x/config.js", "/u/.cache/config.js", "/u/work/config.js"]).search("config.js", kinds: .all, limit: 1).first?.path == "/u/work/config.js" }
  test("often-opened files rise") {
    let i = make(["/u/a/plan.txt", "/u/b/plan.txt"]); i.setBoost(path: "/u/b/plan.txt", 50)
    return i.search("plan", kinds: .all, limit: 5).first?.path == "/u/b/plan.txt" }
  test("scans a real folder tree") {
    let d = tempDir(); try FileManager.default.createDirectory(atPath: d + "/one/two", withIntermediateDirectories: true)
    write(d + "/one/two/deepfile.md", "hello"); let i = FileIndex(); i.scan(roots: [d])
    let r = i.search("deepfile", kinds: .all, limit: 5)
    return r.first?.path == d + "/one/two/deepfile.md" && r.first?.size == 5 }
  test("does not index inside app bundles") {
    let d = tempDir(); try FileManager.default.createDirectory(atPath: d + "/Foo.app/Contents", withIntermediateDirectories: true)
    let i = FileIndex(); i.scan(roots: [d]); return names(i, "contents").isEmpty && names(i, "foo") == ["Foo.app"] }
  test("sync picks up created, deleted and renamed files") {
    let d = tempDir(); write(d + "/old.txt"); let i = FileIndex(); i.scan(roots: [d])
    try FileManager.default.moveItem(atPath: d + "/old.txt", toPath: d + "/renamed.txt")
    try FileManager.default.createDirectory(atPath: d + "/newdir", withIntermediateDirectories: true); write(d + "/newdir/inner.txt")
    i.sync(directory: d)
    return names(i, "old.txt").isEmpty && names(i, "renamed") == ["renamed.txt"] && names(i, "inner") == ["inner.txt"] }
  test("deleting a folder removes everything in it") {
    let d = tempDir(); try FileManager.default.createDirectory(atPath: d + "/gone", withIntermediateDirectories: true); write(d + "/gone/child.txt")
    let i = FileIndex(); i.scan(roots: [d]); try FileManager.default.removeItem(atPath: d + "/gone"); i.sync(directory: d)
    return names(i, "child").isEmpty }
  test("snapshot survives save and load") {
    let d = tempDir(); let i = make(["/u/Docs/Budget.xlsx"]); guard i.save(to: d + "/s.idx"), let j = FileIndex(snapshot: d + "/s.idx") else { return false }
    return names(j, "budget") == ["Budget.xlsx"] && j.search("budget", kinds: .all, limit: 1)[0].path == "/u/Docs/Budget.xlsx" }
  test("a corrupt snapshot is refused") {
    let d = tempDir(); write(d + "/bad.idx", String(repeating: "garbage", count: 200)); return FileIndex(snapshot: d + "/bad.idx") == nil }
  test("cleanFiles skips junk and hidden folders, files(in:) lists one folder") {
    let i = FileIndex()
    for p in ["/u/Docs/a.pdf", "/u/Docs/sub/b.pdf", "/u/node_modules/x/c.pdf", "/u/.cache/d.pdf", "/u/Library/Mobile Documents/e.pdf"] { i.add(path: p, size: 100) }
    let clean = Set(i.cleanFiles(kinds: [.document]).map(\.path))
    let dir = Set(i.files(in: "/u/Docs", kinds: [.document]).map(\.path))
    return clean == ["/u/Docs/a.pdf", "/u/Docs/sub/b.pdf", "/u/Library/Mobile Documents/e.pdf"] && dir == ["/u/Docs/a.pdf"] }
  test("search still works after trimCache") {
    let i = make(["/u/Docs/telegram.txt", "/u/Docs/tel.txt"])
    _ = i.search("te", limit: 5); i.trimCache()
    return names(i, "tele") == ["telegram.txt"] }
}
