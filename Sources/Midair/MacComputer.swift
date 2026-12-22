import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import IOKit.pwr_mgt
import MidairCore

/// Captures the screen and posts real mouse and keyboard events.
@MainActor final class MacComputer: Computer {
    static let maxWidth = 1440
    private static let marker: Int64 = 0x46524545   // tags our own events so they are not mistaken for the user's

    var userTookOver = false
    var speed: () -> ActionSpeed = { .balanced }
    weak var panel: Panel?
    var userIsTyping: () -> Bool = { false }
    var onEscape: () -> Void = {}

    let overlay = Overlay()
    private let source = CGEventSource(stateID: .hidSystemState)
    private var bounds = CGDisplayBounds(CGMainDisplayID())
    private var lastActed = Date.distantPast
    private var scale = 1.0          // screen points per screenshot pixel
    private var lastUserInput = Date.distantPast
    private var travelled = 0.0
    private var monitors: [Any] = []

    init() { source?.userData = Self.marker }

    /// Global monitors for keys only deliver once Accessibility is granted, so call again after that.
    func watchUser() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.saw(e) }
        }) { monitors.append(m) }
    }

    private func saw(_ e: NSEvent) {
        if e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.marker { return }
        if e.type == .keyDown, e.keyCode == UInt16(kVK_Escape) { onEscape(); return }
        if e.type == .mouseMoved {   // ignore a nudged desk
            if Date().timeIntervalSince(lastUserInput) > 1, travelled < 12 { travelled += abs(e.deltaX) + abs(e.deltaY); return }
        }
        travelled = 0
        lastUserInput = Date()
        userTookOver = true
    }

    func waitForUserIdle() async throws {
        while Date().timeIntervalSince(lastUserInput) < 1 || userIsTyping() {
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: screen

    /// Work on whichever display the pointer is on when a task starts.
    func chooseDisplay() {
        var id = CGMainDisplayID(), n: UInt32 = 0
        if let p = CGEvent(source: nil)?.location { CGGetDisplaysWithPoint(p, 1, &id, &n) }
        display = n > 0 ? id : CGMainDisplayID()
    }
    private var display = CGMainDisplayID()

    func screenshot() async throws -> Screenshot {
        guard CGPreflightScreenCaptureAccess() else { throw APIError(status: 0, message: "Midair needs Screen Recording permission. Open Settings to grant it.") }
        guard AXIsProcessTrusted() else { throw APIError(status: 0, message: "Midair needs Accessibility permission. Open Settings to grant it.") }
        // Give the screen time to react to the last action; nothing to wait for if there wasn't one.
        let left = speed().settle - Date().timeIntervalSince(lastActed)
        if left > 0 { try await Task.sleep(for: .seconds(left)) }
        userTookOver = false
        return try await capture(width: Self.maxWidth, keepGeometry: true)
    }

    /// A quick look at the screen for the voice conversation: smaller, and it leaves the
    /// agent's click geometry alone.
    func glance() async -> String? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        return try? await capture(width: 1024, keepGeometry: false).url
    }

    private func capture(width maxW: Int, keepGeometry: Bool) async throws -> Screenshot {
        // Just after sleep there is no display for a moment: wake the screen and wait for it.
        var found: SCShareableContent?
        for i in 0..<(keepGeometry ? 16 : 1) {
            if let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), !c.displays.isEmpty { found = c; break }
            if i == 0, keepGeometry { wakeScreen() }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard let content = found, let d = content.displays.first(where: { $0.displayID == display }) ?? content.displays.first else {
            throw APIError(status: 0, message: "I can't see the screen: it's asleep or the lid is closed. Open it and ask again.")
        }
        // Our own panel and drawings stay out of the model's view.
        let me = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: d, excludingApplications: me, exceptingWindows: [])
        let b = CGDisplayBounds(d.displayID)
        let w = min(maxW, Int(b.width))
        let sc = b.width / Double(w)
        if keepGeometry { bounds = b; scale = sc }
        let cfg = SCStreamConfiguration()
        cfg.width = w
        cfg.height = Int((b.height / sc).rounded())
        cfg.showsCursor = true
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        guard let jpg = NSBitmapImageRep(cgImage: img).representation(using: .jpeg, properties: [.compressionFactor: speed() == .fast ? 0.72 : 0.8]) else {
            throw APIError(status: 0, message: "Could not encode the screen.")
        }
        return Screenshot(data: jpg, mime: "image/jpeg", width: img.width, height: img.height)
    }

    private func wakeScreen() {
        var id = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("Midair is working" as CFString, kIOPMUserActiveLocal, &id)
    }

    private func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
    private func point(_ a: JSON) -> CGPoint {
        let x = bounds.minX + num(a["x"]) * scale, y = bounds.minY + num(a["y"]) * scale
        return CGPoint(x: min(max(x, bounds.minX), bounds.maxX - 1), y: min(max(y, bounds.minY), bounds.maxY - 1))
    }

    // MARK: actions

    func perform(_ a: JSON) async throws {

        let flags = flags(a["keys"])
        switch a["type"] as? String {
        case "click":
            let p = point(a)
            try await move(to: p, flags)
            switch a["button"] as? String {
            case "right": try await click(p, .right, .rightMouseDown, .rightMouseUp, flags)
            case "wheel": try await click(p, .center, .otherMouseDown, .otherMouseUp, flags)
            case "back": try await press(["CMD", "["])
            case "forward": try await press(["CMD", "]"])
            default: try await click(p, .left, .leftMouseDown, .leftMouseUp, flags)
            }
        case "double_click":
            let p = point(a)
            try await move(to: p, flags)
            try await click(p, .left, .leftMouseDown, .leftMouseUp, flags, times: 2)
        case "move":
            try await move(to: point(a), flags)
        case "drag":
            let path = (a["path"] as? [JSON] ?? []).map(point)
            guard let first = path.first, let last = path.last else { return }
            try await move(to: first, flags)
            try await passThroughPanel(path) {
                self.mouse(.leftMouseDown, first, .left, flags)
                // Always release the button, even if stopped mid-drag.
                defer { self.mouse(.leftMouseUp, last, .left, flags) }
                var from = first
                for p in path.dropFirst() {
                    for i in 1...12 {
                        let t = Double(i) / 12
                        self.mouse(.leftMouseDragged, CGPoint(x: from.x + (p.x - from.x) * t, y: from.y + (p.y - from.y) * t), .left, flags)
                        try await Task.sleep(for: .milliseconds(8))
                    }
                    from = p
                }
            }
        case "scroll":
            let p = point(a)
            try await move(to: p, flags)
            try await passThroughPanel([p]) {
                let e = CGEvent(scrollWheelEvent2Source: self.source, units: .pixel, wheelCount: 2,
                                wheel1: Int32(clamping: Int(-self.num(a["scroll_y"]) * self.scale)),
                                wheel2: Int32(clamping: Int(-self.num(a["scroll_x"]) * self.scale)), wheel3: 0)
                e?.flags = flags
                e?.post(tap: .cghidEventTap)
            }
        case "keypress":
            try await press(a["keys"] as? [String] ?? [])
        case "type":
            try await type(a["text"] as? String ?? "")
        case "wait":
            try await Task.sleep(for: .seconds(1))
        default: break
        }
        lastActed = Date()
        try await Task.sleep(for: .seconds(speed().gap))
    }

    private func mouse(_ t: CGEventType, _ p: CGPoint, _ b: CGMouseButton, _ f: CGEventFlags, clicks: Int64 = 1) {
        let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: b)
        e?.flags = f
        if t != .mouseMoved { e?.setIntegerValueField(.mouseEventClickState, value: clicks) }
        e?.post(tap: .cghidEventTap)
    }

    private func move(to p: CGPoint, _ f: CGEventFlags) async throws {
        let from = CGEvent(source: nil)?.location ?? p
        let steps = Int(speed().glide / 0.01)
        for i in 0..<steps {
            let t = Double(i) / Double(steps), e = t * t * (3 - 2 * t)
            mouse(.mouseMoved, CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e), .left, f)
            try await Task.sleep(for: .milliseconds(10))
        }
        mouse(.mouseMoved, p, .left, f)
        try await Task.sleep(for: .milliseconds(15))
    }

    private func click(_ p: CGPoint, _ b: CGMouseButton, _ down: CGEventType, _ up: CGEventType, _ f: CGEventFlags, times: Int = 1) async throws {
        try await passThroughPanel([p]) {
            for i in 1...times {
                self.mouse(down, p, b, f, clicks: Int64(i))
                self.mouse(up, p, b, f, clicks: Int64(i))
            }
        }
    }

    /// The model cannot see our panel, so a click aimed beneath it has to go through it.
    private func passThroughPanel(_ points: [CGPoint], _ body: () async throws -> Void) async throws {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        guard let panel, points.contains(where: { panel.frame.contains(CGPoint(x: $0.x, y: top - $0.y)) }) else { return try await body() }
        panel.ignoresMouseEvents = true
        defer { panel.ignoresMouseEvents = false }
        try await Task.sleep(for: .milliseconds(60))
        try await body()
        try await Task.sleep(for: .milliseconds(60))
    }

    // MARK: keyboard

    private func flags(_ keys: Any?) -> CGEventFlags {
        var f: CGEventFlags = []
        for k in keys as? [String] ?? [] {
            switch Keys.modifier(k) {
            case .command: f.insert(.maskCommand)
            case .control: f.insert(.maskControl)
            case .option: f.insert(.maskAlternate)
            case .shift: f.insert(.maskShift)
            case nil: break
            }
        }
        return f
    }

    private func key(_ code: CGKeyCode, _ f: CGEventFlags, text: String? = nil) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = f
            if let text { let u = Array(text.utf16); e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            e?.post(tap: .cghidEventTap)
        }
    }

    private func press(_ keys: [String]) async throws {
        panel?.giveBackKeyboard()
        let f = flags(keys)
        for k in keys where Keys.modifier(k) == nil {
            if let c = Keys.code(k) { key(c, f) }
            else if let c = layoutCode(k.lowercased()) { key(c, f) }
            else { key(0, f, text: k) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func type(_ text: String) async throws {
        panel?.giveBackKeyboard()
        let gap = speed() == .fast ? 3 : 8
        for ch in text {
            if userTookOver { return }
            // Real key codes where the layout has them: some apps ignore text attached to a dummy key.
            if ch == "\n" || ch == "\r\n" { key(CGKeyCode(kVK_Return), []) }
            else if ch == "\t" { key(CGKeyCode(kVK_Tab), []) }
            else if let c = layoutCode(String(ch)) { key(c, [], text: String(ch)) }
            else if let c = layoutCode(String(ch), shift: true) { key(c, .maskShift, text: String(ch)) }
            else { key(0, [], text: String(ch)) }
            try await Task.sleep(for: .milliseconds(gap))
        }
    }

    /// Shortcuts need a real key code, which depends on the keyboard layout (AZERTY, Dvorak...).
    private func layoutCode(_ ch: String, shift: Bool = false) -> CGKeyCode? {
        guard let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buf -> CGKeyCode? in
            let layout = buf.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            for code in 0..<UInt16(64) {
                var dead: UInt32 = 0, n = 0, out = [UniChar](repeating: 0, count: 4)
                UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), shift ? UInt32(shiftKey >> 8) : 0, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &n, &out)
                if n > 0, String(utf16CodeUnits: out, count: n) == ch { return code }
            }
            return nil
        }
    }

    // MARK: shortcuts

    func openApp(_ name: String) async -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", name]
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "Could not open \(name)." }
        while p.isRunning { try? await Task.sleep(for: .milliseconds(30)) }
        return p.terminationStatus == 0 ? "Opened \(name). Take a screenshot to see it." : "No app called \(name) was found."
    }

    func openURL(_ url: String) async -> String {
        guard let u = URL(string: url), ["http", "https"].contains(u.scheme?.lowercased()) else { return "Only http and https addresses can be opened." }
        return NSWorkspace.shared.open(u) ? "Opened. Take a screenshot to see it." : "Could not open it."
    }

    func draw(_ shapes: [JSON]) { overlay.add(shapes, scale: scale, on: bounds) }
    func clearDrawings() { overlay.clear() }
    func showText(_ text: String, color: String?, background: String?) { overlay.show(text, color: color, background: background, on: CGDisplayBounds(display)) }
}
