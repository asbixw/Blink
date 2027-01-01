import AppKit
import BlinkCore

func storeTests() {
  func store() -> ContentStore { ContentStore(file: tempDir() + "/c.db")! }
  test("finds words inside a document, with a snippet") {
    let s = store(); s.put(path: "/u/a.txt", modified: 1, body: "The quarterly invoice was paid in Tashkent"); let r = s.search("invoice tash", limit: 5)
    return r.count == 1 && r[0].path == "/u/a.txt" && r[0].snippet.contains("invoice") }
  test("cyrillic text inside documents") { let s = store(); s.put(path: "/u/a.txt", modified: 1, body: "Договор аренды"); return s.search("договор", limit: 5).count == 1 }
  test("re-indexing replaces the old text") {
    let s = store(); s.put(path: "/u/a", modified: 1, body: "alpha"); s.put(path: "/u/a", modified: 2, body: "beta")
    return s.search("alpha", limit: 5).isEmpty && s.search("beta", limit: 5).count == 1 && s.modified(path: "/u/a") == 2 }
  test("removed documents disappear") { let s = store(); s.put(path: "/u/a", modified: 1, body: "alpha"); s.remove(path: "/u/a"); return s.search("alpha", limit: 5).isEmpty }
  test("quotes and operators in a query are harmless") {
    let s = store(); s.put(path: "/u/a", modified: 1, body: "say hello AND goodbye"); return s.search("\"hello\" AND (", limit: 5).count == 1 && s.search("\" * (", limit: 5).isEmpty }
  func clips() -> ClipboardStore { ClipboardStore(file: tempDir() + "/k.db", limit: 3)! }
  test("clipboard returns newest first") { let c = clips(); c.add(text: "one", app: nil); c.add(text: "two", app: nil); return c.search("", limit: 9).map(\.text) == ["two", "one"] }
  test("copying the same thing again moves it up instead of duplicating") {
    let c = clips(); c.add(text: "one", app: nil); c.add(text: "two", app: nil); c.add(text: "one", app: nil); return c.search("", limit: 9).map(\.text) == ["one", "two"] }
  test("clipboard history stays within its limit") { let c = clips(); for i in 0..<6 { c.add(text: "n\(i)", app: nil) }; return c.search("", limit: 9).count == 3 }
  test("clipboard search ignores case, cyrillic too") { let c = clips(); c.add(text: "Привет Мир", app: nil); return c.search("привет", limit: 9).count == 1 }
  test("password-manager copies are never recorded") {
    !ClipboardStore.shouldRecord(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]) && !ClipboardStore.shouldRecord(types: ["org.nspasteboard.TransientType"]) && ClipboardStore.shouldRecord(types: ["public.utf8-plain-text"]) }
  test("clipboard file is private to the user") {
    let f = tempDir() + "/k.db"; let c = ClipboardStore(file: f, limit: 3)!; c.add(text: "x", app: nil)
    return (try FileManager.default.attributesOfItem(atPath: f)[.posixPermissions] as? Int) == 0o600 }
  test("reads text in the old Windows cyrillic encoding") {
    let f = tempDir() + "/w.txt"; try "Привет, это старый файл".data(using: .windowsCP1251)!.write(to: URL(fileURLWithPath: f)); return TextExtractor.text(path: f)?.contains("старый файл") == true }
  test("reads docx") {
    let f = tempDir() + "/w.docx"; let a = NSAttributedString(string: "Contract with Orbit")
    try a.data(from: NSRange(location: 0, length: a.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: URL(fileURLWithPath: f))
    return TextExtractor.text(path: f)?.contains("Contract with Orbit") == true }
  test("binary data is not treated as text") { let f = tempDir() + "/b.txt"; try Data([0, 1, 2, 0, 255, 0, 3, 0]).write(to: URL(fileURLWithPath: f)); return TextExtractor.text(path: f) == nil }
  test("reads the words in a picture") {
    let img = NSImage(size: NSSize(width: 900, height: 200)); img.lockFocus(); NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 900, height: 200).fill()
    ("Boarding pass Samarkand" as NSString).draw(at: NSPoint(x: 30, y: 70), withAttributes: [.font: NSFont.systemFont(ofSize: 60), .foregroundColor: NSColor.black]); img.unlockFocus()
    let png = NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    let f = tempDir() + "/i.png"; try png.write(to: URL(fileURLWithPath: f))
    return ImageReader.describe(path: f)?.contains("Samarkand") == true && ImageReader.describe(data: png)?.contains("Samarkand") == true }
  test("directory prefix lookup and batch remove only touch that folder") {
    let s = store()
    s.put(path: "/u/docs/a.txt", modified: 1, body: "alpha"); s.put(path: "/u/docs/sub/b.txt", modified: 2, body: "beta"); s.put(path: "/u/docs2/c.txt", modified: 3, body: "gamma")
    let sub = s.modified(under: "/u/docs")
    s.remove(paths: ["/u/docs/a.txt", "/u/docs/sub/b.txt"]); s.releaseMemory()
    return sub == ["/u/docs/a.txt": 1, "/u/docs/sub/b.txt": 2] && s.count == 1 && s.modified(path: "/u/docs2/c.txt") == 3 }
}
func appTests() {
  func menu(_ k: Item.Kind, _ t: String, folder: Bool = false, running: Bool = false) -> [RowAction] { RowAction.offered(for: Item(k, "x", target: t), isFolder: folder, isRunning: running) }
  test("right-clicking a file offers Finder, copying and the Trash") { let m = menu(.file, "/u/a.pdf"); return [.open, .openWith, .reveal, .copy, .copyPath, .share, .info, .trash].allSatisfy(m.contains) && !m.contains(.terminal) && !m.contains(.quit) }
  test("folders open in Terminal, running apps can quit") { menu(.file, "/u/dir", folder: true).contains(.terminal) && menu(.app, "/Applications/A.app", running: true).contains(.quit) && !menu(.app, "/Applications/A.app").contains(.quit) }
  test("system apps and your main folders can never be moved to the Trash") {
    let h = NSHomeDirectory(); return ["/System/Applications/TV.app", "/Applications", "/Library/x", h, h + "/Downloads", h + "/Documents/", h + "/Library", h + "/.Trash", h + "/.Trash/old.pdf"].allSatisfy { !menu(.file, $0, folder: true).contains(.trash) } && menu(.file, h + "/Downloads/a.pdf").contains(.trash) }
  test("clipboard and web rows have their own menus") { menu(.clip(1, image: false), "hi") == [.copy, .google, .forget] && menu(.clip(1, image: true), "hi") == [.copy, .forget] && menu(.web, "https://a.uz") == [.open, .copyLink] && menu(.header, "").isEmpty }
  test("pasted text becomes one tidy line") { Paste.line("  what is\n\tobliterate \r\n") == "what is obliterate" && Paste.line(String(repeating: "word ", count: 500)).count <= 300 }
  test("a question travels with the picture, safely quoted") {
    let h = Paste.uploadPage(jpeg: Data([1]), question: " что \"это\" <b> & "); return h.contains("name=\"q\" value=\"что &quot;это&quot; &lt;b&gt; &amp;\"") && !Paste.uploadPage(jpeg: Data([1]), question: "  ").contains("name=\"q\"") }
  test("a pasted picture becomes a page that sends itself to Google") {
    let h = Paste.uploadPage(jpeg: Data([1, 2, 3])); return h.contains("https://lens.google.com/v3/upload") && h.contains("AQID") && h.contains(".submit()") }
  func pos(_ i: FileIndex, _ q: String) -> String? { i.search(q, limit: 5).first?.path }
  test("a document you opened beats a code file with the exact name") {
    let i = FileIndex(); ["/u/plan.rb", "/u/plan for school.pdf"].forEach { i.add(path: $0) }; i.setBoosts(["/u/plan for school.pdf": 40]); return pos(i, "plan") == "/u/plan for school.pdf" }
  test("an unopened code file loses to a folder of the same name") { let i = FileIndex(); ["/u/x/trash.rb", "/u/y/trash"].forEach { i.add(path: $0) }; return pos(i, "trash") == "/u/y/trash" }
  test("setting boosts replaces the old ones") {
    let i = FileIndex(); ["/u/a/note.txt", "/u/b/note.txt"].forEach { i.add(path: $0) }; i.setBoosts(["/u/a/note.txt": 50]); i.setBoosts(["/u/b/note.txt": 50]); return pos(i, "note") == "/u/b/note.txt" }
  test("typing letter by letter gives the same results as searching at once") {
    let words = ["report", "rep", "trash", "Track", "отчёт", "re-port", "xreport", "a", "Repo.git"]
    func make() -> FileIndex { let f = FileIndex(); for d in 0..<40 { for w in words { f.add(path: "/u/\(d)/\(w)\(d % 7).txt") } }; return f }
    let i = make()
    for w in ["report3", "trash", "отчет", "report", "track1", "re"] { for n in 1...w.count { let q = String(w.prefix(n)); if i.search(q, limit: 30).map(\.path) != make().search(q, limit: 30).map(\.path) { print("differs at", q); return false } } }
    return true }
  test("a file created while typing still shows up") { let i = FileIndex(); i.add(path: "/u/tel.txt"); _ = i.search("te", limit: 5); i.add(path: "/u/telegram.txt"); return i.search("tele", limit: 5).map(\.path) == ["/u/telegram.txt"] }
  test("Trash is a place, from its first letters and in Russian") { ["trash", "Trash", "tras", "корзина"].allSatisfy { Places.search($0).first?.0.title == "Trash" } && Places.search("xyz").isEmpty }
  test("recent and frequent use both raise the rank") {
    let now = Date(); func r(_ n: Int, _ d: Double) -> Int { OpenHistory.rank(uses: n, last: now.addingTimeInterval(-d * 86400), now: now) }
    return r(5, 0.1) > r(5, 20) && r(200, 20) > r(2, 20) && r(1, 300) > 0 }
  test("opened files stay visible even in hidden folders") { SearchEngine.declutter(["/u/a", "/u/b", "/u/c", "/u/d", "/u/.config/e"], keep: { $0.hasSuffix("e") }) { $0 }.count == 5 }
  test("a version counts as newer by its numbers, not its letters") {
    Updater.newer("1.10", than: "1.9") && Updater.newer("1.2", than: "1.1.9") && Updater.newer("2", than: "1.9.9") && !Updater.newer("1.2", than: "1.2.0") && !Updater.newer("1.1", than: "1.2") && !Updater.newer("1.3-beta", than: "1.2") && !Updater.newer("", than: "1.2") }
  test("a release is read from its version file, and only GitHub is trusted for the download") {
    func reply(_ tag: String, _ url: String, _ name: String = "Blink.dmg") -> Data { Data("{\"tag_name\":\"\(tag)\",\"assets\":[{\"name\":\"\(name)\",\"digest\":\"sha256:ab\",\"browser_download_url\":\"\(url)\"}]}".utf8) }
    let good = Updater.parse(reply("v1.2", "https://github.com/a/b/Blink.dmg"))
    return good?.version == "1.2" && good?.sha256 == "ab" && Updater.parse(reply("v1.2", "http://github.com/a")) == nil && Updater.parse(reply("v1.2", "https://evil.example/Blink.dmg")) == nil
      && Updater.parse(reply("v1.2", "https://github.com/a", "Other.zip")) == nil && Updater.parse(Data("{}".utf8)) == nil }
  test("only changes near the user's own files start a reading of contents") {
    func m(_ p: String) -> Bool { IndexService.mayHoldContents(p, home: "/Users/me") }
    return m("/Users/me") && m("/Users/me/Documents/IELTS") && m("/Users/me/Library/Mobile Documents/com~apple~CloudDocs") && !m("/Users/me/Library/Caches/x") && !m("/Users/me/.hermes/state")
      && !m("/Users/me/p/node_modules/a") && !m("/Library/Preferences") && !m("/Users/meg/Documents") }
  test("Chrome is the second section") { Scope.allCases[1].title == "Chrome" && Scope.allCases.count == 9 }
  test("web search address is encoded safely") { Web.google("c++ & это").absoluteString == "https://www.google.com/search?q=c%2B%2B%20%26%20%D1%8D%D1%82%D0%BE" }
  test("web addresses open directly, words and files do not") {
    Web.address("github.com")?.absoluteString == "https://github.com" && Web.address("https://a.uz/x")?.absoluteString == "https://a.uz/x" && Web.address("obliterate") == nil && Web.address("readme.md") == nil && Web.address("what is a.com") == nil }
  test("the word is picked out of a question") { ["obliterate", "define obliterate", "meaning of obliterate", "obliterate meaning"].allSatisfy { Web.term($0) == "obliterate" } }
  test("the Mac dictionary explains a word offline") { Web.definition("meaning of obliterate")?.lowercased().contains("destroy") == true && Web.definition("qzxjwv") == nil }
  test("access check survives one missing location") { let d = tempDir(); return IndexService.canOpenAny([d + "/gone.db", d]) && !IndexService.canOpenAny([d + "/gone.db"]) }
  func arrow(_ d: Int, _ len: Int, _ caret: Int, sel: Int = 0, browsing: Bool = false) -> Int? { SectionKeys.step(d, length: len, caret: caret, selected: sel, browsing: browsing) }
  test("arrows switch sections when the box is empty") { arrow(1, 0, 0) == 1 && arrow(-1, 0, 0) == -1 }
  test("right at the end of the text switches section") { arrow(1, 5, 5) == 1 }
  test("arrows inside the text move the cursor") { arrow(1, 5, 2) == nil && arrow(-1, 5, 3) == nil && arrow(-1, 5, 5) == nil }
  test("left goes back after switching with an arrow") { arrow(-1, 5, 5, browsing: true) == -1 }
  test("left at the start of the text switches section") { arrow(-1, 5, 0) == -1 }
  test("arrows leave selected text alone") { arrow(1, 5, 0, sel: 5) == nil && arrow(-1, 5, 0, sel: 5, browsing: true) == nil }
  test("a settings page matches without its hyphen") { s("Wi-Fi", "wifi") >= 900 }
  test("buried system files give way once real files match") {
    let real = ["/u/a.py", "/u/b.py", "/u/c.py", "/u/d.py"], junk = ["/u/.vscode/a.py", "/u/x/node_modules/a.py", "/u/Library/a.py"]
    return SearchEngine.declutter(real + junk) { $0 } == real && SearchEngine.declutter(["/u/a.py"] + junk) { $0 }.count == 4 }
  func s(_ n: String, _ q: String) -> Int { AppCatalog.score(name: n, query: foldText(q)) }
  test("app initials match") { s("Visual Studio Code", "vsc") > 0 }
  test("app prefix beats middle") { s("Chrome", "chr") > s("Google Chrome", "chr") && s("Google Chrome", "chr") > s("Synchro", "chr") }
  test("unrelated app does not match") { s("Telegram", "xcode") == 0 }
  test("one typo in an app name") { s("Telegram", "telegarm") > 0 && s("Telegram", "telegrm") > 0 }
  test("calculator precedence") { Calculator.evaluate("2+3*4") == 14 && Calculator.evaluate("(2+3)*4") == 20 && Calculator.evaluate("-2^2") == -4 }
  test("calculator percent, decimals and symbols") { Calculator.evaluate("200*15%") == 30 && Calculator.evaluate("1,5×2") == 3 && Calculator.evaluate("sqrt(81)") == 9 }
  test("plain text and lone numbers are not maths") { Calculator.evaluate("2026") == nil && Calculator.evaluate("hello") == nil && Calculator.evaluate("3/") == nil && Calculator.evaluate("1/0") == nil && Calculator.evaluate("2026-12-27") == nil }
  test("usage ranking grows with use and survives restart") {
    let f = tempDir() + "/u.json"; let u = UsageStore(file: f); u.record("/a"); u.record("/a"); u.record("/b"); u.flush(); let v = UsageStore(file: f); return v.boost("/a") > v.boost("/b") && v.boost("/b") > 0 && v.boost("/c") == 0 }
}
