import Foundation

/// What to offer when something other than plain typing goes into the search box.
public enum Paste {
  public static func line(_ s: String) -> String { String(s.prefix(5000).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300)).trimmingCharacters(in: .whitespaces) }
  public static func items(words: [String], labels: [String]) -> [Item] {
    let q = line(words.joined(separator: " ")); let lens = Item(.lens, "Look up this picture in Chrome", "Google opens; press ⌘V there to add the picture"); var out = [Item(.header, "Pasted Picture")]
    if !q.isEmpty {
      out += [Item(.web, "Search “\(q)”", "Google, using the words in the picture", target: Web.google(String(q.prefix(200))).absoluteString), lens,
              Item(.findText, "Find these words on this Mac", "Looks in names and inside files", target: q), Item(.copyText, "Copy the words", "\(words.count) lines of text", target: words.joined(separator: "\n"))]
    } else { out.append(lens) }
    out += labels.prefix(2).map { Item(.web, "Search “\($0)”", "Google, from what the picture shows", target: Web.google($0).absoluteString) }
    return out
  }
}
