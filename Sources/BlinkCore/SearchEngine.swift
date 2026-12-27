import Foundation

public enum Scope: Int, CaseIterable, Sendable {
  case all, web, apps, files, folders, documents, images, inside, clipboard
  public var title: String { ["All", "Chrome", "Apps", "Files", "Folders", "Documents", "Images", "Inside Files", "Clipboard"][rawValue] }
}
public struct Item: Sendable {
  public enum Kind: Sendable, Equatable { case header, app, file, inside, photo, clip(Int, image: Bool), setting, calc, web, notice, lens, findText, copyText }
  public var kind: Kind, title: String, subtitle = "", target = "", date: Date?, size: UInt64?, detail = ""
  public init(_ k: Kind, _ t: String, _ s: String = "", target: String = "", date: Date? = nil, size: UInt64? = nil) { kind = k; title = t; subtitle = s; self.target = target; self.date = date; self.size = size }
}

public final class SearchEngine: @unchecked Sendable {
  public let index: IndexService
  public init(index: IndexService) { self.index = index }
  static let home = NSHomeDirectory()
  public static func pretty(_ p: String) -> String { p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p }

  /// Hidden and generated files stay out of the mixed view when enough real files match; the Files filter still lists them.
  public static func declutter<T>(_ a: [T], keep: (T) -> Bool = { _ in false }, path: (T) -> String) -> [T] {
    let clean = a.filter { if keep($0) { return true }; let p = path($0); return !p.contains("/.") && !p.contains("/node_modules/") && !(p.contains("/Library/") && !p.contains("/Mobile Documents/")) && !p.contains("/site-packages/") && !p.hasPrefix("/opt/") }
    return clean.count >= 4 ? clean : a
  }
  func file(_ h: FileHit) -> Item { Item(.file, h.name, Self.pretty((h.path as NSString).deletingLastPathComponent), target: h.path, date: h.modified, size: h.isDirectory ? nil : h.size) }
  func app(_ a: AppEntry) -> Item { Item(.app, a.name, "Application", target: a.path) }
  func clip(_ c: Clip) -> Item {
    let one = c.text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? c.text
    return Item(.clip(c.id, image: c.isImage), String(one.prefix(200)), [c.app, c.date.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · "), target: c.text, date: c.date)
  }
  /// Everything answered from memory; fast enough to run on every keystroke.
  public func instant(_ raw: String, scope: Scope) -> [Item] {
    let q = raw.trimmingCharacters(in: .whitespacesAndNewlines), f = index.files
    if q.isEmpty { return idle(scope) }
    switch scope {
    case .web: return web(q)
    case .apps: return index.apps.search(q).map { app($0.0) }
    case .files: return f.search(q, kinds: KindMask(rawValue: ~KindMask.folder.rawValue), limit: 200).map(file)
    case .folders: return f.search(q, kinds: .folder, limit: 200).map(file)
    case .documents: return f.search(q, kinds: .document, limit: 200).map(file)
    case .images: return f.search(q, kinds: .image, limit: 200).map(file)
    case .clipboard: return clips(q, 200)
    case .inside: return []
    case .all: break
    }
    var out: [Item] = []
    if let v = Calculator.evaluate(q) { let s = v.formatted(.number.precision(.significantDigits(1...12)).grouping(.never)); out += [Item(.header, "Calculator"), Item(.calc, s, "\(q) =   press Return to copy", target: s)] }
    var quick = index.apps.search(q).map { (app($0.0), $0.1 + 3 * index.rank($0.0.path)) } + Places.search(q).map { ($0.0, $0.1 + 10 + 3 * index.rank($0.0.target)) }
    var settings = SystemSettings.search(q); if let s = settings.first, s.1 >= 850 { quick.append((s.0, s.1 - 20)) }
    quick.sort { $0.1 > $1.1 }
    let shown = Set(quick.map(\.0.target))
    var files = Self.declutter(f.search(q, limit: 60).filter { !shown.contains($0.path) && !($0.kind == .app && AppCatalog.folders.contains(($0.path as NSString).deletingLastPathComponent)) }, keep: { index.rank($0.path) > 0 }) { $0.path }
    if let a = quick.first, a.1 + 250 >= files.first?.score ?? 0 { out += [Item(.header, "Top Hit"), a.0]; quick.removeFirst(); settings.removeAll { $0.0.target == a.0.target } }
    else if let h = files.first, h.score > 0 { out += [Item(.header, "Top Hit"), file(h)]; files.removeFirst() }
    let apps = quick.filter { $0.0.kind == .app }.prefix(5), places = quick.filter { $0.0.kind == .file }
    if !apps.isEmpty { out.append(Item(.header, "Applications")); out += apps.map(\.0) }
    if !settings.isEmpty { out.append(Item(.header, "System Settings")); out += settings.prefix(3).map(\.0) }
    if !files.isEmpty || !places.isEmpty { out.append(Item(.header, "Files & Folders")); out += places.map(\.0) + files.prefix(12).map(file) }
    return out
  }
  /// Slower lookups on disk; appended under the instant results.
  public func deep(_ raw: String, scope: Scope) -> [Item] {
    let q = raw.trimmingCharacters(in: .whitespacesAndNewlines); guard !q.isEmpty, scope == .all || scope == .inside || scope == .images else { return [] }
    var out: [Item] = []
    let hits = q.count < (scope == .all ? 3 : 2) ? [] : (index.content?.search(q, limit: scope == .all ? 8 : 100) ?? []).filter { h in
      scope != .images || h.path.hasPrefix("photos://") || ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"].contains((h.path as NSString).pathExtension.lowercased()) }
    if !hits.isEmpty { out.append(Item(.header, scope == .images ? "In the Picture" : "Inside Documents & Pictures")); out += hits.map { Item($0.path.hasPrefix("photos://") ? .photo : .inside, $0.title, $0.snippet, target: $0.path) } }
    if scope == .all {
      let c = clips(q, 5); if !c.isEmpty { out.append(Item(.header, "Clipboard")); out += c }
      out += [Item(.header, "Web"), Item(.web, "Search “\(q)” with Chrome", "Google", target: Web.google(q).absoluteString)]
    }
    return out
  }
  func web(_ q: String) -> [Item] {
    var out = [Item(.header, "Chrome")]; let meaning = Web.definition(q), word = Web.term(q)
    if let u = Web.address(q) { out.append(Item(.web, "Open \(q)", "Website", target: u.absoluteString)) }
    out += [Item(.web, "Search “\(q)”", "Google", target: Web.google(q).absoluteString), Item(.web, "Meaning of “\(word)”", "Google", target: Web.google(word + " meaning").absoluteString),
            Item(.web, "Pictures of “\(q)”", "Google Images", target: Web.google(q, images: true).absoluteString), Item(.web, "Videos about “\(q)”", "YouTube", target: Web.youtube(q).absoluteString)]
    if let meaning { for k in out.indices { out[k].detail = meaning } }
    return out
  }
  func clips(_ q: String, _ n: Int) -> [Item] { index.clipboard?.search(q, limit: n).map(clip) ?? [] }
  func idle(_ s: Scope) -> [Item] {
    let f = index.files
    func recent(_ k: KindMask, _ n: Int) -> [Item] { f.search("", kinds: k, limit: n * 40).filter { $0.path.hasPrefix(Self.home) && !$0.path.contains("/.") && !$0.path.contains("/Library/") && !$0.path.contains("/node_modules/") }.prefix(n).map(file) }
    switch s {
    case .apps: return index.apps.all.sorted { (index.rank($0.path), $1.name) > (index.rank($1.path), $0.name) }.map(app)
    case .clipboard: return clips("", 200)
    case .folders: return recent(.folder, 50)
    case .documents: return recent(.document, 50)
    case .images: return recent(.image, 50)
    case .files: return recent(KindMask(rawValue: ~(KindMask.folder.rawValue | KindMask.app.rawValue)), 50)
    case .inside, .web: return []
    case .all:
      var out: [Item] = []; let top = index.top(8)
      if !top.isEmpty { out.append(Item(.header, "Recent & Often Used")); out += top.map { p in index.apps.all.first { $0.path == p }.map(app) ?? Item(.file, (p as NSString).lastPathComponent, Self.pretty((p as NSString).deletingLastPathComponent), target: p) } }
      let c = clips("", 3); if !c.isEmpty { out.append(Item(.header, "Clipboard")); out += c }
      let r = recent([.document, .image, .video], 8); if !r.isEmpty { out.append(Item(.header, "Recent Files")); out += r }
      return out
    }
  }
}

enum SystemSettings {
  static let panes: [(String, String, String)] = [
    ("Wi-Fi", "com.apple.wifi-settings-extension", "wifi internet network"), ("Bluetooth", "com.apple.BluetoothSettings", "headphones airpods"), ("Network", "com.apple.Network-Settings.extension", "dns ethernet firewall"),
    ("VPN", "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension", ""), ("Battery", "com.apple.Battery-Settings.extension", "power energy"), ("General", "com.apple.systempreferences.GeneralSettings", ""),
    ("Software Update", "com.apple.Software-Update-Settings.extension", "upgrade macos"), ("Storage", "com.apple.settings.Storage", "disk space"), ("Login Items", "com.apple.LoginItems-Settings.extension", "startup"),
    ("Accessibility", "com.apple.Accessibility-Settings.extension", "zoom voiceover"), ("Appearance", "com.apple.Appearance-Settings.extension", "dark light mode"), ("Desktop & Dock", "com.apple.Desktop-Settings.extension", "stage manager hot corners"),
    ("Displays", "com.apple.Displays-Settings.extension", "screen brightness resolution night shift"), ("Siri", "com.apple.Siri-Settings.extension", "apple intelligence"), ("Spotlight", "com.apple.Spotlight-Settings.extension", "search"),
    ("Wallpaper", "com.apple.Wallpaper-Settings.extension", "background"), ("Notifications", "com.apple.Notifications-Settings.extension", "alerts"), ("Sound", "com.apple.Sound-Settings.extension", "volume microphone speaker"),
    ("Focus", "com.apple.Focus-Settings.extension", "do not disturb"), ("Screen Time", "com.apple.Screen-Time-Settings.extension", ""), ("Lock Screen", "com.apple.Lock-Screen-Settings.extension", "screensaver"),
    ("Privacy & Security", "com.apple.settings.PrivacySecurity.extension", "permissions filevault camera"), ("Touch ID & Password", "com.apple.Touch-ID-Settings.extension", "fingerprint"), ("Users & Groups", "com.apple.Users-Groups-Settings.extension", "account"),
    ("Internet Accounts", "com.apple.Internet-Accounts-Settings.extension", "mail google"), ("Keyboard", "com.apple.Keyboard-Settings.extension", "shortcuts input language dictation"), ("Trackpad", "com.apple.Trackpad-Settings.extension", "gestures scroll"),
    ("Mouse", "com.apple.Mouse-Settings.extension", ""), ("Printers & Scanners", "com.apple.Print-Scan-Settings.extension", ""), ("Date & Time", "com.apple.Date-Time-Settings.extension", "clock timezone"), ("Language & Region", "com.apple.Localization-Settings.extension", "locale"), ("Sharing", "com.apple.Sharing-Settings.extension", "airdrop remote")]
  private static let keys = panes.map { (Item(.setting, $0.0, "System Settings", target: "x-apple.systempreferences:" + $0.1), NameKey($0.0), $0.2.split(separator: " ").map(String.init)) }
  static func search(_ q: String) -> [(Item, Int)] {
    let f = foldText(q); guard f.count > 1 else { return [] }
    return keys.compactMap { i, k, extra -> (Item, Int)? in let s = max(k.score(f), extra.contains { $0.hasPrefix(f) } ? 450 : 0); return s >= 450 ? (i, s) : nil }.sorted { $0.1 > $1.1 }
  }
}

/// Decides whether a left/right arrow switches section or moves the text cursor (nil).
public enum SectionKeys {
  public static func step(_ d: Int, length: Int, caret: Int, selected: Int, browsing: Bool) -> Int? {
    if selected > 0 { return nil }
    if d > 0 { return caret == length ? 1 : nil }
    return caret == 0 || (browsing && caret == length) ? -1 : nil
  }
}
