import AppKit
let dir = CommandLine.arguments[1]
for (n, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
  let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!, s = CGFloat(px)
  NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
  let b = NSRect(x: s * 0.09, y: s * 0.09, width: s * 0.82, height: s * 0.82); NSGradient(colors: [NSColor(srgbRed: 1, green: 0.72, blue: 0.16, alpha: 1), NSColor(srgbRed: 0.95, green: 0.35, blue: 0.13, alpha: 1)])!.draw(in: NSBezierPath(roundedRect: b, xRadius: s * 0.185, yRadius: s * 0.185), angle: -90)
  let g = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: s * 0.42, weight: .bold).applying(.init(paletteColors: [.white])))!
  g.draw(in: NSRect(x: (s - g.size.width) / 2, y: (s - g.size.height) / 2, width: g.size.width, height: g.size.height)); NSGraphicsContext.restoreGraphicsState()
  try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(n).png"))
}
