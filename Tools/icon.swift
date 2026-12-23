import AppKit
import SwiftUI
// Draws the app icon. build.sh compiles it with Sources/Midair/Bloom.swift: icon <out.iconset>

struct IconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 1, green: 0.97, blue: 0.93), Color(red: 1, green: 0.86, blue: 0.72)], startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824)
            Canvas { ctx, size in
                Bloom.paint(ctx, CGPoint(x: size.width / 2, y: size.height / 2), 325, turn: -.pi / 2, glow: 0.4, pointer: true)
            }
            .frame(width: 824, height: 824).clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))
        }
        .frame(width: 1024, height: 1024)
    }
}

@main struct Icon {
    @MainActor static func main() throws {
        let out = CommandLine.arguments[1]
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        for (pt, s) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
            let r = ImageRenderer(content: IconView()); r.scale = CGFloat(pt * s) / 1024
            let rep = NSBitmapImageRep(cgImage: r.cgImage!)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(s == 2 ? "@2x" : "").png"))
        }
    }
}
