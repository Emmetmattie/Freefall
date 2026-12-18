import SwiftUI

/// A brief glow around the edge of the screen when Freefall wakes up. Click-through.
@MainActor final class WakeGlow {
    private var window: NSWindow?
    private var lastPlayed = Date.distantPast

    func play() {
        guard Date().timeIntervalSince(lastPlayed) > 2 else { return }   // once per wake
        lastPlayed = Date()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        window?.orderOut(nil)
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: GlowView(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
        w.setFrame(screen.frame, display: true)
        w.orderFrontRegardless()
        window = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self, weak w] in
            w?.orderOut(nil)
            if self?.window === w { self?.window = nil }
        }
    }
}

private struct GlowView: View {
    let reduceMotion: Bool
    @State private var on = false
    @State private var turn = 0.0
    private let colors: [Color] = [.cyan, .blue, .purple, .pink, .orange, .yellow, .cyan]

    var body: some View {
        let gradient = AngularGradient(colors: colors, center: .center, angle: .degrees(turn))
        ZStack {
            RoundedRectangle(cornerRadius: 22).strokeBorder(gradient, lineWidth: on ? 26 : 6).blur(radius: on ? 28 : 8)
            RoundedRectangle(cornerRadius: 22).strokeBorder(gradient, lineWidth: on ? 5 : 1).blur(radius: 1.5)
        }
        .opacity(on ? 1 : 0)
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeOut(duration: 0.35)) { on = true }
            if !reduceMotion { withAnimation(.linear(duration: 2)) { turn = 300 } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(.easeIn(duration: 0.6)) { on = false }
            }
        }
    }
}

/// The panel's status dot. A ring ripples out of it while Freefall is listening or talking.
struct PulseDot: View {
    let color: Color
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            if active, !reduceMotion {
                Circle().stroke(color.opacity(0.7), lineWidth: 2)
                    .scaleEffect(pulse ? 2.4 : 1).opacity(pulse ? 0 : 1)
            }
            Circle().fill(color)
        }
        .frame(width: 9, height: 9)
        .onAppear(perform: restart)
        .onChange(of: active) { restart() }
    }

    private func restart() {
        pulse = false
        guard active else { return }
        withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { pulse = true }
    }
}
