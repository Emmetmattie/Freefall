import SwiftUI
import AppKit

/// notch: a Siri-style blob that drops out of the notch. cloud: a glowing cloud around the pointer,
/// like Skydive. cartoon: the little yellow guy beside it.
enum BuddyStyle: String, CaseIterable { case orb, notch, cloud, cartoon }

/// Where the notch is (or, on a screen without one, where it would be), in screen coordinates.
enum Notch {
    static var screen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main }
    static func rect(on s: NSScreen) -> CGRect {
        let top = s.frame.maxY
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            return CGRect(x: l.maxX, y: top - s.safeAreaInsets.top, width: r.minX - l.maxX, height: s.safeAreaInsets.top)
        }
        let h = max(24, s.frame.maxY - s.visibleFrame.maxY)   // menu bar height
        return CGRect(x: s.frame.midX - 90, y: top - h, width: 180, height: h)
    }
}

/// How the buddy feels, from what Midair is doing.
enum Mood: Equatable { case hello, idle, listening, thinking, talking, working, happy, confused, asking }

/// A little cartoon helper that rides next to the cursor. It is click-through, and the agent's
/// screenshots leave it out (they exclude all of Midair's windows).
@MainActor final class Buddy: ObservableObject {
    @Published private(set) var mood: Mood = .idle
    @Published private(set) var shown = false
    @Published private(set) var anchor: UnitPoint = .topLeading
    @Published private(set) var tilt: Double = 0
    @Published private(set) var mouth: CGFloat = 0

    /// The mood right now, and whether anything is going on at all.
    var state: () -> (mood: Mood, busy: Bool) = { (.idle, false) }
    /// How loud Midair's voice is at this moment (RMS).
    var voiceLevel: () -> Float = { 0 }
    /// How loud the user is right now (RMS), so the cloud breathes with their voice.
    var micLevel: () -> Float = { 0 }
    /// Text for the orb's bubble: your words as you say them, then what Midair is doing.
    var bubble: () -> String = { "" }
    @Published private(set) var bubbleText = ""
    /// What Midair is doing, shown in a pill beside the notch so it doesn't cover your work.
    var status: () -> String = { "" }
    private let pill = NotchPill()
    /// The orb sits left of the pointer near the screen's right edge, with its bubble on the left.
    @Published private(set) var orbFlip = false
    @Published var style: BuddyStyle = .notch {
        didSet { window?.setContentSize(size); pos = .zero; drop = 0; dropSpeed = 0 }
    }
    var size: CGSize {
        switch style {
        case .notch: CGSize(width: 420, height: 230)
        case .orb: CGSize(width: OrbView.width, height: OrbView.height)
        case .cloud: CGSize(width: 120, height: 120)
        case .cartoon: Self.size
        }
    }
    /// How far the notch blob has dropped: 0 tucked into the notch, 1 fully out (springs past it).
    @Published private(set) var drop: CGFloat = 0
    private var dropSpeed: CGFloat = 0
    /// The notch's size, for drawing.
    @Published private(set) var notch = CGSize(width: 190, height: 32)
    var enabled = true { didSet { if !enabled { hide() } } }

    static let size = CGSize(width: 100, height: 108)
    private var window: NSWindow?
    private var timer: Timer?
    private var pos = CGPoint.zero
    private var flashing: (mood: Mood, until: Date)?
    private var quietSince: Date?

    init() { schedule(fast: false) }

    /// Shows a mood for a moment (hello, success, a problem), popping up if hidden.
    func flash(_ m: Mood, for seconds: Double) {
        guard enabled else { return }
        flashing = (m, Date().addingTimeInterval(seconds))
        mood = m
        show()
    }

    // Fast while visible, a slow check while hidden.
    private func schedule(fast: Bool) {
        timer?.invalidate()
        let t = Timer(timeInterval: fast ? 1.0 / 60 : 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard enabled else { return }
        let now = Date()
        let s = state()
        if let f = flashing, f.until < now { flashing = nil }
        let m = flashing?.mood ?? s.mood
        if m != mood { mood = m }
        if dismissed, !s.busy { dismissed = false }
        if (s.busy || flashing != nil) && !dismissed {
            quietSince = nil
            if !shown { show() }
        } else if shown {
            if let q = quietSince { if now.timeIntervalSince(q) > 4 { hide() } } else { quietSince = now }
        }
        if style == .notch { spring() }
        pill.update(style == .orb ? status() : "", mood: mood)
        guard shown || (style == .notch && drop > 0.01) else { return }
        follow()
        if style == .orb { let b = bubble(); if b != bubbleText { bubbleText = b } }
        let target: CGFloat = mood == .talking ? CGFloat(min(1, voiceLevel() * 7))
            : mood == .listening ? CGFloat(min(1, micLevel() * 9)) : 0
        let next = mouth + (target - mouth) * 0.45
        if abs(next - mouth) > 0.01 { mouth = next }
    }

    /// The face's opacity: it fades in once the box has landed and out before it tucks away.
    @Published private(set) var face: CGFloat = 0
    /// While the pointer pushes up into the box, how far down the box may reach (0...1).
    var pushLimit: CGFloat? = nil
    private var retractFrom: (drop: CGFloat, at: Date)?

    /// Shown: springs down like the reference animation (overshoots ~14% at 0.24 s, settles by 0.6 s).
    /// Hidden: the face fades in 0.1 s, then the box speeds up into the notch over 0.33 s.
    /// Ducks into the notch while windows or Spaces switch, then pops back out.
    private var tuckedUntil: Date?
    func tuck(for seconds: Double) {
        guard style == .notch, shown else { return }
        tuckedUntil = max(tuckedUntil ?? .distantPast, Date().addingTimeInterval(seconds))
    }

    private func spring() {
        if let t = tuckedUntil, t < Date() { tuckedUntil = nil; dropSpeed = 0 }
        let out = shown && tuckedUntil == nil
        if out {
            retractFrom = nil
            dropSpeed += (1 - drop) * 0.064
            dropSpeed *= 0.78
            var next = drop + dropSpeed
            if let limit = pushLimit, next > limit { next = limit; dropSpeed = 0 }
            if abs(next - drop) > 0.0005 { drop = next }
            let f = drop > 0.9 || face > 0 ? min(1, face + 1.0 / 9) : 0     // 0.15 s fade-in after landing
            if f != face { face = f }
            return
        }
        dropSpeed = 0
        if face > 0 { face = max(0, face - 1.0 / 6); return }               // 0.1 s fade-out first
        if retractFrom == nil { retractFrom = (drop, Date()) }
        let p = min(1, Date().timeIntervalSince(retractFrom!.at) / 0.33)
        let next = retractFrom!.drop * CGFloat(1 - p * p)                     // ease in: slow, then quick
        if next != drop { drop = next }
        if p >= 1, !shown, window?.isVisible == true { pushLimit = nil; window?.orderOut(nil); schedule(fast: false) }
    }

    private func follow() {
        guard let w = window else { return }
        if style == .notch {
            guard let s = Notch.screen else { return }
            let n = Notch.rect(on: s)
            if notch != n.size { notch = n.size }
            if anchor != .top { anchor = .top }
            let sz = size
            w.setFrameOrigin(CGPoint(x: n.midX - sz.width / 2, y: s.frame.maxY - sz.height))
            return
        }
        let m = NSEvent.mouseLocation
        let f = (NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let sz = size
        if style == .orb {   // the drop's tip sits on the pointer's tip and rides with it
            let flip = m.x + sz.width - OrbView.tip.x > f.maxX
            if flip != orbFlip { orbFlip = flip }
            let tipX = flip ? sz.width - OrbView.tip.x : OrbView.tip.x
            let target = CGPoint(x: m.x - tipX, y: m.y - sz.height + OrbView.tip.y)
            if anchor != .topLeading { anchor = .topLeading }
            if pos == .zero || hypot(target.x - pos.x, target.y - pos.y) > 1200 { pos = target }
            pos = target   // exactly on the pointer, no trailing
            if w.frame.origin != pos { w.setFrameOrigin(pos) }
            return
        }
        if style == .cloud {   // centred on the pointer, trailing it a little
            let target = CGPoint(x: m.x - sz.width / 2, y: m.y - sz.height / 2)
            if anchor != .center { anchor = .center }
            if pos == .zero || hypot(target.x - pos.x, target.y - pos.y) > 1200 { pos = target }
            pos.x += (target.x - pos.x) * 0.5
            pos.y += (target.y - pos.y) * 0.5
            if tilt != 0 { tilt = 0 }
            w.setFrameOrigin(pos)
            return
        }
        var right = true, below = true
        var target = CGPoint(x: m.x + 12, y: m.y - sz.height - 6)
        if target.x + sz.width > f.maxX { target.x = m.x - 12 - sz.width; right = false }
        if target.y < f.minY { target.y = m.y + 12; below = false }
        let a: UnitPoint = right ? (below ? .topLeading : .bottomLeading) : (below ? .topTrailing : .bottomTrailing)
        if a != anchor { anchor = a }
        if pos == .zero || hypot(target.x - pos.x, target.y - pos.y) > 1200 { pos = target }   // first frame, or another screen
        let dx = target.x - pos.x
        pos.x += dx * 0.24
        pos.y += (target.y - pos.y) * 0.24
        let lean = max(-16, min(16, Double(dx) * 0.3))   // leans into the movement
        let t = tilt + (lean - tilt) * 0.2
        if abs(t - tilt) > 0.05 { tilt = t }
        w.setFrameOrigin(pos)
    }

    private var moveMonitor: Any?
    /// Moves the orb the instant the pointer moves, not on the next timer tick.
    private func watchPointer(_ on: Bool) {
        if on, moveMonitor == nil, style == .orb {
            moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
                MainActor.assumeIsolated { if self?.style == .orb, self?.shown == true { self?.follow() } }
            }
        } else if !on, let m = moveMonitor { NSEvent.removeMonitor(m); moveMonitor = nil }
    }

    func show() {
        guard enabled, !shown else { return }
        watchPointer(true)
        let w = window ?? makeWindow()
        pos = .zero
        follow()
        w.orderFrontRegardless()
        shown = true
        schedule(fast: true)
    }

    /// Put away by the user: stays tucked until nothing is going on, then behaves as usual.
    private var dismissed = false
    func dismiss() {
        dismissed = true
        flashing = nil
        pushLimit = nil
        hide()
    }

    func hide() {
        guard shown else { return }
        shown = false
        watchPointer(false)
        quietSince = nil
        if style == .notch { return }   // spring() tucks it back in, then orders the window out
        schedule(fast: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, !self.shown else { return }
            self.window?.orderOut(nil)
        }
    }

    private func makeWindow() -> NSWindow {
        let w = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: BuddyView(buddy: self))
        host.sizingOptions = []
        w.contentView = host
        window = w
        return w
    }
}

private struct BuddyView: View {
    @ObservedObject var buddy: Buddy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !buddy.shown)) { ctx in
            let t = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate
            switch buddy.style {
            case .notch: NotchFace(mood: buddy.mood, t: t, level: buddy.mouth, drop: reduceMotion ? (buddy.shown ? 1 : 0) : buddy.drop,
                                   face: reduceMotion ? (buddy.shown ? 1 : 0) : buddy.face, notch: buddy.notch)
            case .cloud: CloudView(mood: buddy.mood, t: t, level: buddy.mouth)
            case .orb: OrbView(mood: buddy.mood, t: t, level: buddy.mouth, text: buddy.bubbleText, flip: buddy.orbFlip)
            case .cartoon: Figure(mood: buddy.mood, t: t, mouth: buddy.mouth, tilt: reduceMotion ? 0 : buddy.tilt)
            }
        }
        .frame(width: buddy.size.width, height: buddy.size.height)
        .scaleEffect(buddy.style == .notch || buddy.shown ? 1 : 0.05, anchor: buddy.style == .orb ? UnitPoint(x: (buddy.orbFlip ? OrbView.width - OrbView.tip.x : OrbView.tip.x) / OrbView.width, y: OrbView.tip.y / OrbView.height) : buddy.anchor)   // pops out of the cursor
        .opacity(buddy.style == .notch || buddy.shown ? 1 : 0)
        .animation(.spring(response: 0.38, dampingFraction: 0.55), value: buddy.shown)
    }
}

/// The drawing: one flat gumdrop with a thick outline, big eyes and a simple mouth. Moods show in
/// the face, one small mark, and squash and stretch. `t` drives motion; 0 holds still (Reduce Motion).
private struct Figure: View {
    let mood: Mood, t: Double, mouth: CGFloat, tilt: Double

    private let ink = Color(red: 0.13, green: 0.11, blue: 0.16)
    private let body_ = Color(red: 1.0, green: 0.8, blue: 0.22)
    private let pink = Color(red: 1, green: 0.45, blue: 0.5)
    private let line: CGFloat = 3.5
    private var moving: Bool { t != 0 }
    private func s(_ speed: Double, _ phase: Double = 0) -> Double { moving ? sin(t * speed + phase) : 0 }

    var body: some View {
        ZStack {
            Ellipse().fill(.black.opacity(0.18))
                .frame(width: 42 * (1 - air * 0.35), height: 7 * (1 - air * 0.35))
                .offset(y: 40)
            ZStack {
                Blob().fill(body_)
                Blob().stroke(ink, lineWidth: line)
                face.offset(y: 2)
            }
            .frame(width: 60, height: 62)
            .scaleEffect(x: squash.width, y: squash.height, anchor: .bottom)
            .offset(y: 5 - air * 11)
            .overlay(mark)
            .rotationEffect(.degrees(tilt + lean), anchor: .bottom)
        }
        .frame(width: Buddy.size.width, height: Buddy.size.height)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: mood)
    }

    // MARK: motion

    private var jumping: Bool { mood == .hello || mood == .happy }
    /// 0 on the ground, 1 at the top of a hop.
    private var air: CGFloat {
        if jumping { return CGFloat(abs(s(mood == .happy ? 7 : 6))) }
        if mood == .talking { return CGFloat(abs(s(9))) * 0.12 }
        return 0
    }
    /// Squashes on landing, stretches in the air and when talking, breathes when calm.
    private var squash: CGSize {
        if jumping {
            let land = max(0, 0.28 - air) / 0.28
            return CGSize(width: 1 + land * 0.16 - air * 0.05, height: 1 - land * 0.14 + air * 0.08)
        }
        switch mood {
        case .talking: return CGSize(width: 1 - mouth * 0.05, height: 1 + mouth * 0.07)
        case .working: return CGSize(width: 1 + s(18) * 0.03, height: 1 - s(18) * 0.03)
        default:       return CGSize(width: 1 - s(2.2) * 0.025, height: 1 + s(2.2) * 0.03)
        }
    }
    private var lean: Double {
        switch mood {
        case .thinking: return 8
        case .asking: return -8
        case .listening: return -6
        case .confused: return s(3) * 7
        default: return 0
        }
    }

    // MARK: face

    private var face: some View {
        ZStack {
            eye(left: true).offset(x: -11, y: -7)
            eye(left: false).offset(x: 11, y: -7)
            if jumping || mood == .talking {
                Ellipse().fill(pink.opacity(0.55)).frame(width: 9, height: 5).offset(x: -19, y: 4)
                Ellipse().fill(pink.opacity(0.55)).frame(width: 9, height: 5).offset(x: 19, y: 4)
            }
            mouthView.offset(y: 9)
        }
    }

    private var blinking: Bool { moving && t.truncatingRemainder(dividingBy: 3.7) < 0.13 }

    @ViewBuilder private func eye(left: Bool) -> some View {
        if jumping {
            HappyEye().stroke(ink, style: StrokeStyle(lineWidth: line, lineCap: .round)).frame(width: 11, height: 6)
        } else {
            let size: CGSize = {
                switch mood {
                case .listening, .asking: return CGSize(width: 10, height: 15)
                case .working: return CGSize(width: 10, height: 7)
                case .confused: return left ? CGSize(width: 10, height: 15) : CGSize(width: 7, height: 8)
                default: return CGSize(width: 9, height: 13)
                }
            }()
            let look: CGSize = {
                switch mood {
                case .thinking: return CGSize(width: 3, height: -3)
                case .asking: return CGSize(width: 0, height: -2)
                case .listening: return CGSize(width: -2, height: 0)
                default: return .zero
                }
            }()
            ZStack {
                Ellipse().fill(ink)
                Circle().fill(.white).frame(width: 3.5, height: 3.5).offset(x: 1.5, y: -size.height / 2 + 4)
            }
            .frame(width: size.width, height: size.height)
            .scaleEffect(x: 1, y: blinking ? 0.12 : 1)
            .offset(look)
        }
    }

    @ViewBuilder private var mouthView: some View {
        switch mood {
        case .happy, .hello:
            ZStack {
                BigSmile().fill(ink)
                Ellipse().fill(pink).frame(width: 10, height: 6).offset(y: 3)
            }
            .clipShape(BigSmile())
            .frame(width: 18, height: 10)
        case .talking:
            Ellipse().fill(ink).frame(width: 9 + mouth * 4, height: 3 + mouth * 10)
        case .listening, .asking:
            Ellipse().fill(ink).frame(width: 5, height: 6)
        case .confused:
            Wavy().stroke(ink, style: StrokeStyle(lineWidth: 3, lineCap: .round)).frame(width: 14, height: 4)
        case .thinking:
            Capsule().fill(ink).frame(width: 7, height: 3).offset(x: 4)
        case .working:   // tongue out, concentrating
            ZStack {
                Circle().fill(pink).frame(width: 6, height: 6).offset(x: 4, y: 3)
                Capsule().fill(ink).frame(width: 10, height: 3)
            }
        case .idle:
            Smile().stroke(ink, style: StrokeStyle(lineWidth: 3, lineCap: .round)).frame(width: 12, height: 5)
        }
    }

    // MARK: the one mark above his head

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 19, weight: .black, design: .rounded)).foregroundStyle(ink)
    }

    @ViewBuilder private var mark: some View {
        switch mood {
        case .thinking:
            label("…").offset(x: 28, y: -38 + CGFloat(s(4)) * 2)
        case .asking:
            label("?").offset(x: 28, y: -36 + CGFloat(s(5)) * 3)
        case .hello:
            label("hi!").offset(x: 30, y: -34).rotationEffect(.degrees(12))
        case .happy:
            Image(systemName: "heart.fill").font(.system(size: 13, weight: .black)).foregroundStyle(pink)
                .scaleEffect(moving ? 0.8 + 0.25 * abs(sin(t * 5)) : 1)
                .offset(x: 28, y: -34)
        case .confused:
            Drop().fill(Color(red: 0.45, green: 0.75, blue: 1)).overlay(Drop().stroke(ink, lineWidth: 1.5))
                .frame(width: 8, height: 12)
                .offset(x: 27, y: -22 + CGFloat(moving ? (t * 8).truncatingRemainder(dividingBy: 10) : 0))
        case .listening:
            ForEach(0..<2, id: \.self) { i in
                SoundArc().stroke(ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .frame(width: 5 + CGFloat(i) * 4, height: 10 + CGFloat(i) * 8)
                    .scaleEffect(x: -1, y: 1)
                    .opacity(moving ? 0.25 + 0.75 * abs(sin(t * 4 - Double(i))) : 1)
                    .offset(x: -38 - CGFloat(i) * 6, y: -4)
            }
        case .working:
            ForEach(0..<2, id: \.self) { i in   // little effort puffs
                Circle().stroke(ink, lineWidth: 2).frame(width: 6 + CGFloat(i) * 3, height: 6 + CGFloat(i) * 3)
                    .offset(x: 30 + CGFloat(i) * 6, y: -28 - CGFloat(i) * 8 - CGFloat(moving ? (t * 6 + Double(i) * 3).truncatingRemainder(dividingBy: 6) : 0))
            }
        default:
            EmptyView()
        }
    }
}

/// A gumdrop: round on top, a little wider and flatter at the bottom.
private struct Blob: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + h * 0.62), control1: CGPoint(x: r.minX + w * 0.78, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + h * 0.3))
        p.addCurve(to: CGPoint(x: r.midX, y: r.maxY), control1: CGPoint(x: r.maxX, y: r.minY + h * 0.9), control2: CGPoint(x: r.minX + w * 0.75, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.minX, y: r.minY + h * 0.62), control1: CGPoint(x: r.minX + w * 0.25, y: r.maxY), control2: CGPoint(x: r.minX, y: r.minY + h * 0.9))
        p.addCurve(to: CGPoint(x: r.midX, y: r.minY), control1: CGPoint(x: r.minX, y: r.minY + h * 0.3), control2: CGPoint(x: r.minX + w * 0.22, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// A soft glowing cloud that wraps the pointer. No face: mood shows in colour and motion.
private struct CloudView: View {
    let mood: Mood, t: Double, level: CGFloat
    private var moving: Bool { t != 0 }

    private struct Look { var core: Color; var spin: Double; var lobeDepth: CGFloat; var swell: CGFloat }
    private var look: Look {
        let blue = Color(red: 0.08, green: 0.3, blue: 0.95)
        switch mood {
        case .idle:      return Look(core: blue, spin: 0.35, lobeDepth: 0.07, swell: 0)
        case .hello:     return Look(core: Color(red: 0.35, green: 0.6, blue: 1), spin: 1.2, lobeDepth: 0.1, swell: 0.12)
        case .listening: return Look(core: Color(red: 0.1, green: 0.75, blue: 1), spin: 0.6, lobeDepth: 0.08, swell: level * 0.35)
        case .thinking:  return Look(core: Color(red: 0.5, green: 0.4, blue: 1), spin: 2.2, lobeDepth: 0.1, swell: 0)
        case .talking:   return Look(core: blue, spin: 0.8, lobeDepth: 0.08, swell: level * 0.3)
        case .working:   return Look(core: Color(red: 0.15, green: 0.4, blue: 0.95), spin: 3.5, lobeDepth: 0.12, swell: 0)
        case .happy:     return Look(core: Color(red: 0.2, green: 0.8, blue: 0.5), spin: 1.5, lobeDepth: 0.09, swell: 0.1)
        case .confused:  return Look(core: Color(red: 1, green: 0.35, blue: 0.3), spin: 0.5, lobeDepth: 0.09, swell: 0)
        case .asking:    return Look(core: Color(red: 1, green: 0.6, blue: 0.15), spin: 0.7, lobeDepth: 0.09, swell: 0)
        }
    }

    var body: some View {
        let l = look
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2 + (mood == .confused && moving ? CGFloat(sin(t * 40)) * 1.5 : 0), y: size.height / 2)
            var r: CGFloat = 25 * (1 + l.swell)
            if moving {
                r *= 1 + CGFloat(sin(t * 2.2)) * 0.03                                   // breathing
                if mood == .happy || mood == .hello { r *= 1 + CGFloat(abs(sin(t * 6))) * 0.08 }
                if mood == .asking { r *= 1 + CGFloat(abs(sin(t * 3.5))) * 0.07 }
            }
            let turn = moving ? t * l.spin : 0
            let shape = Self.cloud(c, r, depth: l.lobeDepth, turn: turn, wobble: moving ? t : 0)

            // ripples while listening or saying hello
            if moving, mood == .listening || mood == .hello {
                for k in 0..<2 {
                    let ph = (t * 0.7 + Double(k) * 0.5).truncatingRemainder(dividingBy: 1)
                    let rr = r * (1.05 + CGFloat(ph) * 0.7)
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)),
                               with: .color(l.core.opacity(0.45 * (1 - ph))), lineWidth: 2)
                }
            }
            // outer glow
            ctx.drawLayer { g in
                g.addFilter(.blur(radius: 9))
                g.fill(Self.cloud(c, r * 1.12, depth: l.lobeDepth, turn: turn, wobble: moving ? t : 0), with: .color(l.core.opacity(0.55)))
            }
            ctx.drawLayer { g in
                g.addFilter(.blur(radius: 3))
                g.fill(shape, with: .color(.white.opacity(0.9)))
            }
            // body: white, with the colour pooled in the middle around the pointer
            ctx.fill(shape, with: .radialGradient(Gradient(stops: [
                .init(color: l.core, location: 0),
                .init(color: l.core.opacity(0.6), location: 0.34),
                .init(color: .white.opacity(0.92), location: 0.62),
                .init(color: Color(red: 0.88, green: 0.94, blue: 1).opacity(0.95), location: 1),
            ]), center: c, startRadius: 0, endRadius: r * 1.1))
            ctx.stroke(shape, with: .color(.white), lineWidth: 1.2)

            // sparks circling while thinking or working
            if moving, mood == .thinking || mood == .working {
                let n = mood == .working ? 3 : 2
                for k in 0..<n {
                    let a = t * (mood == .working ? 4 : 2.5) + Double(k) * 2 * .pi / Double(n)
                    let p = CGPoint(x: c.x + cos(a) * r * 0.72, y: c.y + sin(a) * r * 0.72)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(l.core))
                }
            }
        }
    }

    /// A round cloud with six soft lobes that slowly turn and wobble.
    static func cloud(_ c: CGPoint, _ r: CGFloat, depth: CGFloat, turn: Double, wobble: Double) -> Path {
        var p = Path()
        let steps = 120
        for i in 0...steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            let lobes = sin(6 * a + turn) * Double(depth)
            let drift = sin(3 * a - wobble * 1.3) * 0.025 + sin(2 * a + wobble * 0.9) * 0.02
            let rr = r * CGFloat(1 + lobes + drift)
            let pt = CGPoint(x: c.x + cos(a) * rr, y: c.y + sin(a) * rr)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// The notch grows down into a black box with a little face, as in the reference animation
/// (measured from it: box 0.6x the notch width tall, eyes 13% of the width either side of centre).
struct NotchFace: View {
    let mood: Mood, t: Double, level: CGFloat, drop: CGFloat, face: CGFloat, notch: CGSize
    private var moving: Bool { t != 0 }

    /// The box height when fully out, measured from the top of the screen.
    static func height(_ notch: CGSize) -> CGFloat { max(108 * notch.width / 180, notch.height + 62 * notch.width / 180) }

    var body: some View {
        Canvas { ctx, size in
            let W = notch.width, u = W / 180, nh = notch.height
            let H = Self.height(notch)
            var h = nh + (H - nh) * max(0, drop)
            if moving, mood == .listening { h += level * 5 * u * min(1, drop) }      // breathes with your voice
            let cx = size.width / 2
            let r = min(20 * u, max(0, h) / 2)
            let box = Path(roundedRect: CGRect(x: cx - W / 2, y: -40, width: W, height: h + 40),
                           cornerRadii: RectangleCornerRadii(topLeading: 0, bottomLeading: r, bottomTrailing: r, topTrailing: 0))
            ctx.fill(box, with: .color(.black))
            guard face > 0.01 else { return }

            // Face layout, in the reference's pixels (u), shifted for this Mac's notch and any squish.
            let shift = (nh - 33 * u) + (h - H) * 0.6
            let eyeY = 68.5 * u + shift, mouthY = 82 * u + shift
            let e = expression
            // Blinks every few seconds; glances to the side now and then.
            var blink: CGFloat = 1
            var look: CGFloat = 0
            if moving {
                let b = t.truncatingRemainder(dividingBy: 4.1)
                if b < 0.13 { blink = CGFloat(max(0.12, abs(b - 0.065) / 0.065)) }
                let g = t.truncatingRemainder(dividingBy: 7.3)
                if g > 5.6, g < 6.9 { look = CGFloat(sin((g - 5.6) / 1.3 * .pi)) * (t.truncatingRemainder(dividingBy: 14.6) > 7.3 ? 1 : -1) }
            }
            ctx.opacity = Double(face)
            let white = GraphicsContext.Shading.color(.white)
            for side in [-1.0, 1.0] {
                let far = (look * CGFloat(side)) < 0          // the eye away from the glance looks a bit smaller
                var eh = e.eyeH * blink * (side < 0 ? e.leftScale : 1) * (far ? 0.78 : 1)
                eh = max(2.5, eh) * u
                let ew = 7 * u
                let x = cx + CGFloat(side) * 24 * u + (e.lookX + look * 7) * u
                let y = eyeY + e.eyeDY * u + (far ? 2 * u : 0)
                ctx.fill(Path(roundedRect: CGRect(x: x - ew / 2, y: y - eh / 2, width: ew, height: eh), cornerRadius: ew / 2), with: white)
            }
            let mx = cx + (e.lookX + look * 7) * 0.6 * u
            switch e.mouth {
            case .smile(let w, let depth):
                var p = Path()
                p.move(to: CGPoint(x: mx - w / 2 * u, y: mouthY))
                p.addQuadCurve(to: CGPoint(x: mx + w / 2 * u, y: mouthY), control: CGPoint(x: mx, y: mouthY + depth * u))
                ctx.stroke(p, with: white, style: StrokeStyle(lineWidth: 3.4 * u, lineCap: .round))
            case .flat(let w):
                var p = Path(); p.move(to: CGPoint(x: mx - w / 2 * u, y: mouthY + 2 * u)); p.addLine(to: CGPoint(x: mx + w / 2 * u, y: mouthY + 2 * u))
                ctx.stroke(p, with: white, style: StrokeStyle(lineWidth: 3.2 * u, lineCap: .round))
            case .open:
                let oh = (3.5 + 8 * level) * u, ow = (10 + 3 * level) * u
                ctx.fill(Path(roundedRect: CGRect(x: mx - ow / 2, y: mouthY - 1.5 * u, width: ow, height: oh), cornerRadius: min(ow, oh) / 2), with: white)
            case .o:
                ctx.stroke(Path(ellipseIn: CGRect(x: mx - 3.5 * u, y: mouthY - 2 * u, width: 7 * u, height: 7 * u)), with: white, lineWidth: 2.6 * u)
            case .wavy:
                var p = Path(); p.move(to: CGPoint(x: mx - 9 * u, y: mouthY + 2 * u))
                p.addCurve(to: CGPoint(x: mx + 9 * u, y: mouthY + 2 * u), control1: CGPoint(x: mx - 3 * u, y: mouthY - 3 * u), control2: CGPoint(x: mx + 3 * u, y: mouthY + 7 * u))
                ctx.stroke(p, with: white, style: StrokeStyle(lineWidth: 3 * u, lineCap: .round))
            }
        }
    }

    enum Mouth { case smile(CGFloat, CGFloat), flat(CGFloat), open, o, wavy }
    struct Expression { var eyeH: CGFloat = 20; var eyeDY: CGFloat = 0; var lookX: CGFloat = 0; var leftScale: CGFloat = 1; var mouth = Mouth.smile(17, 5) }

    private var expression: Expression {
        let wobble = moving ? CGFloat(sin(t * 3)) : 0
        switch mood {
        case .idle:      return Expression()
        case .hello:     return Expression(eyeH: 21, mouth: .smile(21, 8))
        case .listening: return Expression(eyeH: 22, eyeDY: -1, mouth: .smile(15, 4))
        case .talking:   return Expression(mouth: .open)
        case .thinking:  return Expression(eyeH: 18, eyeDY: -3, lookX: 5 + wobble, mouth: .flat(10))
        case .working:   return Expression(eyeH: 15, eyeDY: 2, lookX: wobble * 3, mouth: .flat(12))
        case .happy:     return Expression(eyeH: 11, eyeDY: 1, mouth: .smile(22, 9))
        case .confused:  return Expression(eyeH: 20, leftScale: 0.6, mouth: .wavy)
        case .asking:    return Expression(eyeH: 23, eyeDY: -1, mouth: .o)
        }
    }
}

// MARK: shapes

private struct HappyEye: Shape {   // ^
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height))
        return p
    }
}
private struct Smile: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.midX, y: r.maxY + r.height))
        return p
    }
}
private struct BigSmile: Shape {   // D on its side
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY), control: CGPoint(x: r.midX, y: r.maxY + r.height * 0.9))
        p.closeSubpath()
        return p
    }
}
private struct Wavy: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.midY),
                   control1: CGPoint(x: r.minX + r.width / 3, y: r.minY - r.height),
                   control2: CGPoint(x: r.minX + r.width * 2 / 3, y: r.maxY + r.height))
        return p
    }
}
private struct SoundArc: Shape {   // )
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY), control: CGPoint(x: r.maxX + r.width, y: r.midY))
        return p
    }
}
private struct Drop: Shape {   // sweat drop
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.maxY - r.width / 2)
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: c.y), control: CGPoint(x: r.maxX, y: r.minY + r.height * 0.45))
        p.addArc(center: c, radius: r.width / 2, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        p.addQuadCurve(to: CGPoint(x: r.midX, y: r.minY), control: CGPoint(x: r.minX, y: r.minY + r.height * 0.45))
        p.closeSubpath()
        return p
    }
}

#if MIDAIR_TEST
extension Buddy {
    /// Every mood side by side, as a PNG, for checking the drawing.
    static func contactSheet(to path: String, t: Double) {
        let moods: [Mood] = [.hello, .idle, .listening, .thinking, .talking, .working, .happy, .confused, .asking]
        let sheet = HStack(spacing: 6) {
            ForEach(Array(moods.enumerated()), id: \.offset) { _, m in
                VStack(spacing: 2) {
                    Figure(mood: m, t: t, mouth: m == .talking ? 0.8 : 0, tilt: 0)
                    Text("\(m)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                }
            }
        }
        .padding(10)
        .background(Color(white: 0.93))
        let clouds = HStack(spacing: 6) {
            ForEach(Array(moods.enumerated()), id: \.offset) { _, m in
                VStack(spacing: 2) {
                    CloudView(mood: m, t: t, level: m == .talking || m == .listening ? 0.7 : 0).frame(width: 120, height: 120)
                    Text("\(m)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                }
            }
        }
        .padding(10)
        .background(LinearGradient(colors: [Color(red: 0.2, green: 0.55, blue: 0.95), Color(red: 0.35, green: 0.7, blue: 1)], startPoint: .top, endPoint: .bottom))
        let wall = LinearGradient(colors: [Color(red: 0.4, green: 0.45, blue: 0.75), Color(red: 0.85, green: 0.8, blue: 1)], startPoint: .leading, endPoint: .trailing)
        let blobs = HStack(spacing: 0) {
            ForEach(Array(moods.enumerated()), id: \.offset) { _, m in
                VStack(spacing: 2) {
                    NotchFace(mood: m, t: t, level: m == .talking || m == .listening ? 0.6 : 0, drop: 1, face: 1, notch: CGSize(width: 180, height: 33)).frame(width: 250, height: 150)
                    Text("\(m)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                }
            }
        }
        let drops = HStack(spacing: 0) {
            ForEach([0.0, 0.3, 0.7, 1.147, 0.979, 1.0], id: \.self) { d in
                VStack(spacing: 2) {
                    NotchFace(mood: .idle, t: t, level: 0, drop: CGFloat(d), face: d >= 1 ? 1 : 0, notch: CGSize(width: 180, height: 33)).frame(width: 250, height: 150)
                    Text(String(format: "drop %.2f", d)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                }
            }
        }
        let r = ImageRenderer(content: VStack(spacing: 0) { VStack(spacing: 0) { drops; blobs }.background(wall); clouds; sheet })
        r.scale = 2
        guard let cg = r.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif

/// A glowing teardrop whose tip sits on the pointer, with a bubble beside it showing what you
/// say as you say it, then what Midair is doing.
struct OrbView: View {
    let mood: Mood, t: Double, level: CGFloat, text: String, flip: Bool
    static let width: CGFloat = 340, height: CGFloat = 150
    /// Where the pointer's tip goes, from the window's top-left (top-right when flipped).
    static let tip = CGPoint(x: 6, y: 6)
    private static let body = CGPoint(x: 26, y: 26), radius: CGFloat = 14

    private var color: Color { Self.color(mood) }
    static func color(_ mood: Mood) -> Color {
        switch mood {
        case .idle:      return Color(red: 0.3, green: 0.55, blue: 1)
        case .hello:     return Color(red: 0.4, green: 0.65, blue: 1)
        case .listening: return Color(red: 0.15, green: 0.8, blue: 1)
        case .thinking:  return Color(red: 0.6, green: 0.45, blue: 1)
        case .talking:   return Color(red: 0.3, green: 0.6, blue: 1)
        case .working:   return Color(red: 0.2, green: 0.5, blue: 1)
        case .happy:     return Color(red: 0.25, green: 0.85, blue: 0.55)
        case .confused:  return Color(red: 1, green: 0.4, blue: 0.35)
        case .asking:    return Color(red: 1, green: 0.65, blue: 0.2)
        }
    }

    var body: some View {
        let busy = mood == .thinking || mood == .working
        let breathe = 1 + 0.05 * CGFloat(sin(t * (busy ? 7 : 2.4))) + level * 0.25
        let c = Self.body, r = Self.radius * breathe
        ZStack(alignment: .topLeading) {
            ZStack {
                Drop(tip: Self.tip, center: c, radius: r)
                    .fill(color.opacity(0.45)).blur(radius: 9)                       // glow
                Drop(tip: Self.tip, center: c, radius: r)
                    .fill(RadialGradient(colors: [.white, color, color.opacity(0.85)],
                                         center: UnitPoint(x: (c.x - r * 0.35) / Self.width, y: (c.y - r * 0.35) / Self.height),
                                         startRadius: 1, endRadius: r * 1.6))
                Drop(tip: Self.tip, center: c, radius: r).stroke(.white.opacity(0.7), lineWidth: 1)
                if busy {   // a spark circling inside while it works
                    let a = t * 5
                    Circle().fill(.white.opacity(0.9)).frame(width: 4, height: 4)
                        .position(x: c.x + cos(a) * r * 0.55, y: c.y + sin(a) * r * 0.55)
                }
            }
            .frame(width: Self.width, height: Self.height, alignment: .topLeading)
            if !text.isEmpty {
                Text(text)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    .lineLimit(3).truncationMode(.head)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.black.opacity(0.78)))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(color.opacity(0.6), lineWidth: 1))
                    .scaleEffect(x: flip ? -1 : 1)          // undo the flip so text reads normally
                    .frame(width: Self.width - (c.x + Self.radius + 10), alignment: .leading)   // hugs the drop either way
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(x: c.x + Self.radius + 10, y: c.y - 6)
                    .transition(.opacity)
            }
        }
        .frame(width: Self.width, height: Self.height, alignment: .topLeading)
        .scaleEffect(x: flip ? -1 : 1)
        .animation(.easeOut(duration: 0.15), value: text.isEmpty)
    }

    /// A circle drawn out to a point: the drop's tip.
    struct Drop: Shape {
        let tip: CGPoint, center: CGPoint, radius: CGFloat
        func path(in _: CGRect) -> Path {
            let dx = tip.x - center.x, dy = tip.y - center.y, d = max(hypot(dx, dy), radius + 1)
            let toTip = atan2(dy, dx), spread = acos(radius / d)
            var p = Path()
            p.move(to: tip)
            let start = toTip + spread, end = toTip - spread + 2 * .pi
            for i in 0...40 {
                let a = start + (end - start) * Double(i) / 40
                p.addLine(to: CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius))
            }
            p.closeSubpath()
            return p
        }
    }
}

/// A slim black pill right of the notch (or the menu bar's middle) with a pulsing dot and a line of
/// status, so you can see Midair working without anything over your screen.
@MainActor final class NotchPill {
    final class Model: ObservableObject { @Published var text = ""; @Published var mood = Mood.idle }
    private let model = Model()
    private var window: NSPanel?

    func update(_ text: String, mood: Mood) {
        if text.isEmpty { if window?.isVisible == true { window?.orderOut(nil) }; return }
        if model.text != text { model.text = text }
        if model.mood != mood { model.mood = mood }
        guard let s = Notch.screen else { return }
        let n = Notch.rect(on: s), h = n.height
        let w = min(340, max(90, (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width + 40))
        let win = window ?? make()
        let frame = CGRect(x: n.maxX, y: s.frame.maxY - h, width: w, height: h)
        if win.frame != frame { win.setFrame(frame, display: true) }
        if !win.isVisible { win.orderFrontRegardless() }
    }

    private func make() -> NSPanel {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false; w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.contentView = NSHostingView(rootView: PillView(model: model))
        window = w
        return w
    }

    private struct PillView: View {
        @ObservedObject var model: Model
        var body: some View {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                HStack(spacing: 7) {
                    Circle().fill(OrbView.color(model.mood)).frame(width: 8, height: 8)
                        .shadow(color: OrbView.color(model.mood), radius: 4)
                        .scaleEffect(1 + 0.25 * CGFloat(sin(t * 6)))
                    Text(model.text).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                        .lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10).padding(.trailing, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(UnevenRoundedRectangle(bottomTrailingRadius: 12, topTrailingRadius: 0, style: .continuous).fill(.black))
            }
        }
    }
}
