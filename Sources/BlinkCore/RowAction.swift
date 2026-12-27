import Foundation

/// What right-clicking a result offers, in menu order.
public enum RowAction: Sendable {
  case open, openWith, reveal, terminal, quit, copy, copyPath, copyLink, share, info, google, forget, trash

  public static func offered(for i: Item, isFolder: Bool, isRunning: Bool) -> [RowAction] {
    switch i.kind {
    case .header: return []
    case .app: return [.open] + (isRunning ? [.quit] : []) + [.reveal, .copy, .copyPath, .share, .info] + (canTrash(i.target) ? [.trash] : [])
    case .file, .inside: return [.open, .openWith, .reveal] + (isFolder ? [.terminal] : []) + [.copy, .copyPath, .share, .info] + (canTrash(i.target) ? [.trash] : [])
    case .clip(_, let image): return image ? [.copy, .forget] : [.copy, .google, .forget]
    case .web: return [.open, .copyLink]
    case .calc: return [.copy]
    case .photo, .setting, .notice: return [.open]
    }
  }
  /// Never the system, a main folder, or something already in the Trash.
  public static func canTrash(_ path: String) -> Bool {
    let p = (path as NSString).standardizingPath, h = NSHomeDirectory()
    if ["/System/", "/Library/", "/usr/", "/bin/", "/sbin/", "/private/", h + "/.Trash/"].contains(where: { (p + "/").hasPrefix($0) }) { return false }
    let main = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications", "Library/Mobile Documents", "Library/Mobile Documents/com~apple~CloudDocs"].map { h + "/" + $0 }
    return p != h && !main.contains(p) && p.split(separator: "/").count > 1 && (p as NSString).deletingLastPathComponent != "/Users"
  }
}
