import AppKit
// Draws the Windows and Linux icon: swift desktop-icon.swift <out.png>
let d: CGFloat = 512
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 512, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGradient(starting: NSColor(red: 0.05, green: 0.32, blue: 0.40, alpha: 1), ending: NSColor(red: 0.98, green: 0.55, blue: 0.35, alpha: 1))!
    .draw(in: NSBezierPath(roundedRect: CGRect(x: 16, y: 16, width: d - 32, height: d - 32), xRadius: 100, yRadius: 100), angle: 90)
NSColor.black.setFill()
NSBezierPath(roundedRect: CGRect(x: 96, y: 120, width: 320, height: 250), xRadius: 120, yRadius: 120).fill()
NSColor.white.setFill()
for x in [176.0, 296.0] { NSBezierPath(roundedRect: CGRect(x: x, y: 236, width: 40, height: 72), xRadius: 20, yRadius: 20).fill() }
let smile = NSBezierPath()
smile.appendArc(withCenter: CGPoint(x: 256, y: 216), radius: 40, startAngle: 200, endAngle: 340)
smile.lineWidth = 16; smile.lineCapStyle = .round
NSColor.white.setStroke(); smile.stroke()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
