import Foundation

/// Turns what is pasted into the search box into a search.
public enum Paste {
  public static func line(_ s: String) -> String { String(s.prefix(5000).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300)).trimmingCharacters(in: .whitespaces) }
  /// A one-off page that hands the picture to Google's image search as soon as it opens.
  public static func uploadPage(jpeg: Data) -> String {
    """
    <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>Searching…</title><body style="font:16px system-ui;padding:40px">Searching Google for your picture…
    <form id="f" method="post" enctype="multipart/form-data" action="https://lens.google.com/v3/upload"><input id="i" type="file" name="encoded_image" hidden></form>
    <script>
    const b = Uint8Array.from(atob("\(jpeg.base64EncodedString())"), c => c.charCodeAt(0)), d = new DataTransfer();
    d.items.add(new File([b], "picture.jpg", {type: "image/jpeg"})); document.getElementById("i").files = d.files; document.getElementById("f").submit();
    </script>
    """
  }
}
