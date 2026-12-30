import CryptoKit
import Foundation
import Security

public struct Release: Equatable, Sendable { public let version: String, url: URL, sha256: String? }

/// Finds a newer release on GitHub and puts it in place of the running app. The new copy must carry the
/// same signing key as this one, so a changed download, or one from anybody else, is refused.
public enum Updater {
  public enum Failure: LocalizedError {
    case unreachable, damaged, notOurs, cannotReplace(String)
    public var errorDescription: String? {
      switch self {
      case .unreachable: "Blink couldn’t get the update from GitHub. Check your internet connection and try again."
      case .damaged: "The download was incomplete or damaged. Nothing was changed."
      case .notOurs: "The download isn’t signed with the same key as this copy of Blink, so it wasn’t installed."
      case .cannotReplace(let why): "Blink couldn’t replace itself. \(why)" }
    }
  }
  public static let page = URL(string: "https://github.com/asbixw/Blink/releases/latest")!
  /// BLINK_FEED points at a local file when testing. The signature is checked either way.
  private static let testFeed = ProcessInfo.processInfo.environment["BLINK_FEED"].flatMap(URL.init(string:))
  public static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

  public static func newer(_ a: String, than b: String) -> Bool {
    func parts(_ s: String) -> [Int]? { let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }; return p.contains(nil) ? nil : p.compactMap { $0 } }
    guard var x = parts(a), var y = parts(b) else { return false }
    while x.count < y.count { x.append(0) }; while y.count < x.count { y.append(0) }
    return y.lexicographicallyPrecedes(x)
  }
  public static func parse(_ json: Data, anyURL: Bool = false) -> Release? {
    struct Asset: Decodable { let name: String, browser_download_url: URL, digest: String? }
    struct Reply: Decodable { let tag_name: String, assets: [Asset] }
    guard let r = try? JSONDecoder().decode(Reply.self, from: json), r.tag_name.hasPrefix("v"), let a = r.assets.first(where: { $0.name == "Blink.dmg" }),
          anyURL || (a.browser_download_url.scheme == "https" && a.browser_download_url.host == "github.com") else { return nil }
    return Release(version: String(r.tag_name.dropFirst()), url: a.browser_download_url, sha256: a.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil })
  }

  /// The newest release, or nil when this copy is already up to date.
  public static func check() async throws -> Release? {
    // release.sh attaches this file. GitHub's own API allows 60 requests an hour per internet address, which people behind one provider share.
    let q = URLRequest(url: testFeed ?? URL(string: "https://github.com/asbixw/Blink/releases/latest/download/latest.json")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    guard let (d, reply) = try? await URLSession.shared.data(for: q), (reply as? HTTPURLResponse)?.statusCode ?? 200 == 200, let r = parse(d, anyURL: testFeed != nil) else { throw Failure.unreachable }
    return newer(r.version, than: current) ? r : nil
  }

  /// Downloads `r`, checks it and swaps it in. This process keeps running the old copy until it quits.
  public static func install(_ r: Release) async throws {
    let app = Bundle.main.bundleURL, f = FileManager.default
    guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/"), !app.path.hasPrefix("/Volumes/") else { throw Failure.cannotReplace("Drag Blink into Applications first, then open it from there.") }
    guard f.isWritableFile(atPath: app.deletingLastPathComponent().path) else { throw Failure.cannotReplace("Your account can’t change that folder.") }
    guard let (dmg, reply) = try? await URLSession.shared.download(from: r.url) else { throw Failure.unreachable }
    defer { try? f.removeItem(at: dmg) }
    guard (reply as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { throw Failure.unreachable }
    if let want = r.sha256 { guard let d = try? Data(contentsOf: dmg), SHA256.hash(data: d).map({ String(format: "%02x", $0) }).joined() == want.lowercased() else { throw Failure.damaged } }

    // On the app's own disk, so the final swap is a rename and never leaves half an app behind.
    let stage: URL
    do { stage = try f.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) } catch { throw Failure.cannotReplace(error.localizedDescription) }
    defer { try? f.removeItem(at: stage) }
    let mount = stage.appendingPathComponent("disk"), new = stage.appendingPathComponent("Blink.app")
    try? f.createDirectory(at: mount, withIntermediateDirectories: true)
    guard run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path]) else { throw Failure.damaged }
    let copied = run("/usr/bin/ditto", [mount.path + "/Blink.app", new.path])
    _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path])
    guard copied else { throw Failure.damaged }
    try verify(new, version: r.version)
    do { _ = try f.replaceItemAt(app, withItemAt: new, options: .usingNewMetadataOnly) } catch { throw Failure.cannotReplace(error.localizedDescription) }
  }

  private static func verify(_ new: URL, version: String) throws {
    var me: SecCode?, mine: SecStaticCode?, rule: SecRequirement?, code: SecStaticCode?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
          SecCodeCopyDesignatedRequirement(mine, [], &rule) == errSecSuccess, let rule,
          SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code,
          SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode), rule) == errSecSuccess else { throw Failure.notOurs }
    // An old release served as a new one would carry a valid signature, so its own version has to match too.
    let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
    guard info?["CFBundleShortVersionString"] as? String == version, newer(version, than: current) else { throw Failure.damaged }
  }
  private static func run(_ tool: String, _ args: [String]) -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return false }; p.waitUntilExit(); return p.terminationStatus == 0
  }
  /// Opens the app again once this process has gone.
  public static func reopenAfterQuit() {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\" --args --show", "sh", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
    p.environment = ProcessInfo.processInfo.environment.filter { $0.key != "BLINK_FEED" }; try? p.run()
  }
}
