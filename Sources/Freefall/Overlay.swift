import SwiftUI
import FreefallCore

/// Click-through layer the agent can draw on.
@MainActor final class Overlay: ObservableObject {
    struct Shape: Identifiable {
        let id = UUID()
        let kind: String, a: CGPoint, b: CGPoint, text: String, color: Color
    }
    struct Card { let text: String, color: Color, background: Color }
    @Published var shapes: [Shape] = []
    @Published var card: Card?
    private var fade: Task<Void, Never>?

    /// A text answer near the bottom of the screen. It stays long enough to read, then goes.
    func show(_ text: String, color: String?, background: String?, on display: CGRect) {
        let t = String(text.prefix(1200))
        fade?.cancel()
        guard !t.isEmpty else { hideCard(); return }
        card = Card(text: t, color: Self.color(color) ?? .white, background: Self.color(background) ?? .black.opacity(0.85))
        place(on: display)
        let seconds = min(60, 6 + Double(t.count) / 12)
        fade = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.hideCard() }
        }
    }
    private func hideCard() { card = nil; if shapes.isEmpty { window?.orderOut(nil) } }

    static func color(_ s: String?) -> Color? {
        guard let s = s?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty else { return nil }
        if s.hasPrefix("#"), s.count == 7, let v = UInt32(s.dropFirst(), radix: 16) {
            return Color(red: Double(v >> 16) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
        }
        let names: [String: Color] = ["red": .red, "orange": .orange, "yellow": .yellow, "green": .green, "blue": .blue, "purple": .purple, "pink": .pink,
                                      "white": .white, "black": .black, "gray": .gray, "grey": .gray, "teal": .teal, "cyan": .cyan, "brown": .brown, "mint": .mint, "indigo": .indigo]
        return names[s]
    }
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
        place(on: display)
    }

    private func place(on display: CGRect) {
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

    func clear() { fade?.cancel(); shapes = []; card = nil; window?.orderOut(nil) }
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
        .overlay(alignment: .bottom) {
            if let c = model.card {
                Text(c.text).font(.system(size: 22, weight: .medium)).foregroundStyle(c.color)
                    .padding(.horizontal, 24).padding(.vertical, 16)
                    .background(c.background, in: RoundedRectangle(cornerRadius: 18))
                    .shadow(radius: 12).frame(maxWidth: 720).padding(.bottom, 110)
            }
        }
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
