import CoreServices
import Foundation

public enum Web {
  public static func google(_ q: String, images: Bool = false) -> URL { url("https://www.google.com/search?q=", q, images ? "&udm=2" : "") }
  public static func youtube(_ q: String) -> URL { url("https://www.youtube.com/results?search_query=", q, "") }
  private static func url(_ base: String, _ q: String, _ tail: String) -> URL {
    let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"); return URL(string: base + (q.addingPercentEncoding(withAllowedCharacters: ok) ?? "") + tail)!
  }
  /// Set when the text is itself a web address.
  public static func address(_ s: String) -> URL? {
    if s.contains(where: \.isWhitespace) { return nil }; if s.hasPrefix("https://") || s.hasPrefix("http://") { return URL(string: s) }
    let host = s.split(separator: "/").first.map(String.init) ?? "", tld = host.split(separator: ".").last.map { $0.lowercased() } ?? ""
    let known: Set = ["com", "org", "net", "edu", "gov", "io", "uz", "ru", "kz", "dev", "app", "ai", "co", "uk", "me", "tv", "info", "de"]
    return host.contains(".") && !host.hasPrefix(".") && known.contains(tld) ? URL(string: "https://" + s) : nil
  }
  public static func term(_ q: String) -> String { q.replacingOccurrences(of: #"^(define|definition of|meaning of|what does)\s+|\s+(meaning|definition|mean)\??$"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces) }
  /// From the dictionaries turned on in the Mac's Dictionary app; works offline.
  public static func definition(_ q: String) -> String? {
    let t = term(q); guard !t.isEmpty, t.split(separator: " ").count <= 4 else { return nil }
    return DCSCopyTextDefinition(nil, t as CFString, CFRange(location: 0, length: (t as NSString).length))?.takeRetainedValue() as String?
  }
}
