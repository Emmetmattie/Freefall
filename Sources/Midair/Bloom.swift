import SwiftUI

/// Midair's mark: a glassy orange cloud wrapped around a pointer. Used at the cursor, in the
/// panel and for the app icon, so they always match.
enum Bloom {
    static let accent = Color(red: 1, green: 0.48, blue: 0.1)

    /// A cloud of round petals. Each petal breathes a little on its own when `wobble` moves.
    static func path(_ c: CGPoint, _ r: CGFloat, turn: Double = 0, wobble: Double = 0, petals n: Int = 7) -> Path {
        var p = Path()
        let d = 0.56, q = 0.45, step = 2 * Double.pi / Double(n), count = 280
        for i in 0..<count {
            let a = Double(i) / Double(count) * 2 * .pi
            let k = (a / step).rounded(), off = a - k * step
            let edge = d * cos(off) + (max(0, q * q - pow(d * sin(off), 2))).squareRoot()
            let drift = wobble == 0 ? 0 : 0.022 * sin(2 * a + wobble * 1.3) + 0.016 * sin(3 * a - wobble * 0.9)
            let rr = Double(r) * (edge + drift)
            let pt = CGPoint(x: c.x + CGFloat(cos(a + turn) * rr), y: c.y + CGFloat(sin(a + turn) * rr))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }

    /// `clear` is how much of the screen shows through the middle (0 solid, 1 see-through).
    static func paint(_ ctx: GraphicsContext, _ c: CGPoint, _ r: CGFloat, turn: Double = 0, wobble: Double = 0,
                      deep: Color = Color(red: 0.93, green: 0.2, blue: 0.02), glow: Double = 0.5, clear: Double = 0, pointer: Bool = false) {
        let shape = path(c, r, turn: turn, wobble: wobble)
        ctx.drawLayer { g in
            g.addFilter(.blur(radius: r * 0.28))
            g.fill(path(c, r * 1.06, turn: turn, wobble: wobble), with: .color(accent.opacity(glow)))
        }
        ctx.drawLayer { g in
            g.opacity = 1 - clear
            g.clip(to: shape)
            let box = CGRect(x: c.x - r * 1.1, y: c.y - r * 1.1, width: r * 2.2, height: r * 2.2)
            g.fill(Path(box), with: .linearGradient(Gradient(colors: [Color(red: 1, green: 0.8, blue: 0.35), Color(red: 1, green: 0.55, blue: 0.14)]),
                                                   startPoint: CGPoint(x: c.x + r * 0.4, y: box.minY), endPoint: CGPoint(x: c.x - r * 0.3, y: box.maxY)))
            let low = CGPoint(x: c.x + r * 0.08, y: c.y + r * 0.3)     // colour pools low in the middle
            g.fill(Path(box), with: .radialGradient(Gradient(stops: [.init(color: deep.opacity(0.95), location: 0), .init(color: deep.opacity(0.55), location: 0.45),
                                                                     .init(color: deep.opacity(0), location: 1)]), center: low, startRadius: 0, endRadius: r * 0.85))
        }
        ctx.drawLayer { g in                                           // thick soft light inside the edge
            g.clip(to: shape)
            g.addFilter(.blur(radius: r * 0.07))
            g.stroke(shape, with: .color(Color(red: 1, green: 0.97, blue: 0.9)), lineWidth: r * 0.24)
        }
        ctx.stroke(shape, with: .color(.white.opacity(0.9)), lineWidth: max(0.6, r * 0.02))
        if pointer {
            let p = arrow(at: CGPoint(x: c.x - r * 0.21, y: c.y - r * 0.33), size: r * 0.68)
            let ink = GraphicsContext.Shading.linearGradient(Gradient(colors: [Color(red: 0.42, green: 0.15, blue: 0.03), Color(red: 0.2, green: 0.03, blue: 0.02)]),
                                                             startPoint: CGPoint(x: c.x, y: c.y - r * 0.4), endPoint: CGPoint(x: c.x, y: c.y + r * 0.4))
            ctx.fill(p, with: ink)
            ctx.stroke(p, with: ink, style: StrokeStyle(lineWidth: r * 0.13, lineCap: .round, lineJoin: .round))
        }
    }

    /// A plain upright pointer; the stroke in `paint` rounds its corners.
    static func arrow(at o: CGPoint, size s: CGFloat) -> Path {
        var p = Path()
        p.addLines([o, CGPoint(x: o.x, y: o.y + s * 0.95), CGPoint(x: o.x + s * 0.25, y: o.y + s * 0.7), CGPoint(x: o.x + s * 0.65, y: o.y + s * 0.66)])
        p.closeSubpath()
        return p
    }
}

/// The mark on its own, turning gently while something is going on.
struct BloomMark: View {
    var active = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active || still)) { tl in
            let t = active && !still ? tl.date.timeIntervalSinceReferenceDate : 0
            Canvas { ctx, size in
                Bloom.paint(ctx, CGPoint(x: size.width / 2, y: size.height / 2), min(size.width, size.height) * 0.42,
                            turn: t * 0.8, wobble: t * 2, glow: 0.35, pointer: true)
            }
        }
        .accessibilityHidden(true)
    }
}
