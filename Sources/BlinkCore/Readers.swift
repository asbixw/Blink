import AppKit
import ImageIO
import PDFKit
import Vision

public enum TextExtractor {
  static let rich: Set = ["docx", "doc", "rtf", "odt"], zipped: Set = ["pptx", "xlsx"]
  public static func text(path: String, limit: Int = 200_000) -> String? {
    let ext = (path as NSString).pathExtension.lowercased(), url = URL(fileURLWithPath: path)
    if ext == "pdf" {
      guard let d = PDFDocument(url: url) else { return nil }; var out = ""
      for i in 0..<min(d.pageCount, 400) { autoreleasepool { out += (d.page(at: i)?.string ?? "") + "\n" }; if out.utf8.count > limit { break } }
      return out
    }
    if rich.contains(ext) { return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string }
    if zipped.contains(ext) { return unzipText(path, ext == "pptx" ? ["ppt/slides/slide*.xml", "ppt/notesSlides/*.xml"] : ["xl/sharedStrings.xml", "xl/worksheets/sheet*.xml"]) }
    guard let h = FileHandle(forReadingAtPath: path) else { return nil }; defer { try? h.close() }
    guard var d = try? h.read(upToCount: limit), !d.isEmpty else { return nil }
    if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { return String(data: d, encoding: .utf16) }
    if d.contains(0) { return nil }
    if d.count == limit { while let l = d.last, l & 0xC0 == 0x80 { d.removeLast() }; if let l = d.last, l >= 0xC0 { d.removeLast() } }
    return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .windowsCP1251)
  }
  private static func unzipText(_ path: String, _ members: [String]) -> String? {
    let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); p.arguments = ["-p", path] + members; p.standardOutput = o; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let d = (try? o.fileHandleForReading.read(upToCount: 8_000_000)) ?? Data(); if p.isRunning { p.terminate() }
    return String(decoding: d, as: UTF8.self).replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
  }
}

public enum ImageReader {
  /// On-device: words visible in the picture plus what it shows ("dog", "beach").
  public static func describe(path: String) -> String? {
    guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return describe(source: s)
  }
  public static func describe(data: Data) -> String? {
    guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return describe(source: s)
  }
  private static func describe(source s: CGImageSource) -> String? {
    guard let img = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1800, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
    return describe(img)
  }
  public static func describe(_ img: CGImage) -> String? {
    guard let r = read(img) else { return nil }; return [r.words.joined(separator: "\n"), r.labels.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: "\n")
  }
  /// The lines of text in a picture, and what it shows, most certain first.
  public static func read(_ img: CGImage) -> (words: [String], labels: [String])? {
    guard img.width >= 48, img.height >= 48 else { return nil }
    let ocr = VNRecognizeTextRequest(); ocr.recognitionLevel = .accurate; ocr.recognitionLanguages = ["en-US", "ru-RU"]; ocr.usesLanguageCorrection = false
    let cls = VNClassifyImageRequest(), h = VNImageRequestHandler(cgImage: img)
    guard (try? h.perform([ocr])) != nil else { return nil }; try? h.perform([cls])
    return ((ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }, (cls.results ?? []).filter { $0.confidence > 0.35 }.prefix(12).map { $0.identifier.replacingOccurrences(of: "_", with: " ") })
  }
}
