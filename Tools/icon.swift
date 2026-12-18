import AppKit
// Draws the app icon: swift icon.swift <out.iconset>
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (pt, s) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let px = pt * s, d = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = CGRect(x: d * 0.1, y: d * 0.1, width: d * 0.8, height: d * 0.8)
    NSGradient(starting: NSColor(red: 0.05, green: 0.32, blue: 0.40, alpha: 1), ending: NSColor(red: 0.98, green: 0.55, blue: 0.35, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: box, xRadius: d * 0.18, yRadius: d * 0.18), angle: 90)
    let cfg = NSImage.SymbolConfiguration(pointSize: d * 0.42, weight: .semibold).applying(.init(paletteColors: [.white]))
    let sym = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
    sym.draw(in: CGRect(x: (d - sym.size.width) / 2, y: (d - sym.size.height) / 2, width: sym.size.width, height: sym.size.height))
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(s == 2 ? "@2x" : "").png"))
}
