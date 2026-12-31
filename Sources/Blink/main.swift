import AppKit
import BlinkCore

// blink --find "words" [--in documents]: same engine as the window, printed to the terminal.
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--find"), i + 1 < args.count {
  let scope = args.firstIndex(of: "--in").flatMap { j in j + 1 < args.count ? Scope.allCases.first { $0.title.lowercased() == args[j + 1].lowercased() } : nil } ?? .all
  if !NSRunningApplication.runningApplications(withBundleIdentifier: "local.baxtiyorov.blink").filter({ $0 != .current }).isEmpty { IndexService.requestSnapshot() }
  let service = IndexService(); service.history.reload(); let engine = SearchEngine(index: service), t = Date(), fast = engine.instant(args[i + 1], scope: scope), ms = Date().timeIntervalSince(t) * 1000
  let t2 = Date(), slow = engine.deep(args[i + 1], scope: scope), ms2 = Date().timeIntervalSince(t2) * 1000
  for r in fast + slow { print(r.kind == .header ? "\n\(r.title)" : "  \(r.title)  |  \(r.kind == .inside || r.kind == .photo ? r.subtitle + "  |  " : "")\(r.kind == .web ? "" : r.target.prefix(300))") }
  print(String(format: "\n%d results; names %.1f ms, contents %.1f ms", (fast + slow).filter { $0.kind != .header && $0.kind != .web }.count, ms, ms2)); exit(0)
}

// blink --update: the same update as the button, without the window. Quit and reopen Blink to use it.
if args.contains("--update") {
  Task {
    do { if let r = try await Updater.check() { try await Updater.install(r); print("updated to \(r.version)") } else { print("\(Updater.current) is the newest") }; exit(0) }
    catch { print("not updated: \(error.localizedDescription)"); exit(1) }
  }
  dispatchMain()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
