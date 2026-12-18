import SwiftUI
import FreefallCore

/// Click-through layer the agent can draw on.
@MainActor final class Overlay: ObservableObject {
    struct Shape: Identifiable {
        let id = UUID()
        let kind: String, a: CGPoint, b: CGPoint, text: String, color: Color
    }
    @Published var shapes: [Shape] = []
    private var window: NSWindow?

    func add(_ items: [JSON], scale: Double, on display: CGRect) {
        func n(_ v: Any?) -> Double? { (v as? NSNumber).map { $0.doubleValue * scale } }
        let colors: [String: Color] = ["red": .red, "yellow": .yellow, "green": .green, "blue": .blue, "white": .white]
        for i in items {
            let a = CGPoint(x: n(i["x"]) ?? 0, y: n(i["y"]) ?? 0)
            shapes.append(Shape(kind: i["kind"] as? String ?? "circle", a: a,
                                b: CGPoint(x: n(i["x2"]) ?? a.x + 60, y: n(i["y2"]) ?? a.y + 60),
                                text: i["text"] as? String ?? "", color: colors[i["color"] as? String ?? ""] ?? .red))
        }
        let w = window ?? {
            let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: OverlayView(model: self))
            window = w
            return w
        }()
        let top = NSScreen.screens.first?.frame.maxY ?? display.maxY   // CG is top-left, AppKit bottom-left
        w.setFrame(CGRect(x: display.minX, y: top - display.maxY, width: display.width, height: display.height), display: true)
        w.orderFrontRegardless()
    }

    func clear() { shapes = []; window?.orderOut(nil) }
}

struct OverlayView: View {
    @ObservedObject var model: Overlay
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(model.shapes) { s in
                if s.kind == "text" {
                    Text(s.text).font(.system(size: 17, weight: .semibold)).foregroundStyle(s.color == .white ? .white : s.color)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
                        .fixedSize().offset(x: s.a.x, y: s.a.y)
                } else {
                    path(s).stroke(s.color, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                        .shadow(color: .black.opacity(0.5), radius: 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }

    private func path(_ s: Overlay.Shape) -> Path {
        let r = CGRect(x: min(s.a.x, s.b.x), y: min(s.a.y, s.b.y), width: abs(s.b.x - s.a.x), height: abs(s.b.y - s.a.y))
        switch s.kind {
        case "circle": return Path(ellipseIn: r)
        case "rect": return Path(roundedRect: r, cornerRadius: 6)
        default:
            var p = Path()
            p.move(to: s.a); p.addLine(to: s.b)
            if s.kind == "arrow" {
                let t = atan2(s.b.y - s.a.y, s.b.x - s.a.x)
                for d in [0.5, -0.5] {
                    p.move(to: s.b)
                    p.addLine(to: CGPoint(x: s.b.x - 18 * cos(t + d), y: s.b.y - 18 * sin(t + d)))
                }
            }
            return p
        }
    }
}
