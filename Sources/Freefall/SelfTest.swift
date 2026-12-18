#if FREEFALL_TEST
import AppKit
import AVFoundation
import Foundation
import FreefallCore

/// Only in test builds: speaks a recording into a live session, or runs one typed task, and logs what happens.
@MainActor final class SelfTest: LiveSpeaker {
    private let log: FileHandle
    private var bytes = 0
    private let begin = Date()
    init(path: String) {
        FileManager.default.createFile(atPath: path, contents: nil)
        log = FileHandle(forWritingAtPath: path)!
    }
    func write(_ s: String) { log.write(Data(String(format: "%6.2f  %@\n", Date().timeIntervalSince(begin), s).utf8)) }
    func play(_ pcm: Data, item: String) { if bytes == 0 { write("first reply audio") }; bytes += pcm.count }
    func interrupt() -> (item: String, ms: Int)? { nil }

    func feed(_ wav: String, to live: LiveConversation) async throws {
        let f = try AVAudioFile(forReading: URL(fileURLWithPath: wav), commonFormat: .pcmFormatInt16, interleaved: true)
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: b)
        let all = Data(bytes: b.int16ChannelData![0], count: Int(b.frameLength) * 2)
        for _ in 0..<200 where live.state != .on { try await Task.sleep(for: .milliseconds(50)) }
        write("live state: \(live.state), problem: \(live.problem ?? "none")")
        var i = 0
        while i < all.count { live.hear(all.subdata(in: i..<min(i + 4800, all.count))); i += 4800; try await Task.sleep(for: .milliseconds(100)) }
        write("finished speaking")
        while live.state == .on { live.hear(Data(count: 4800)); try await Task.sleep(for: .milliseconds(100)) }
    }
    /// Drives Calculator directly, with no model involved, and reads its window back.
    func checkMac(_ mac: MacComputer) async throws {
        write(await mac.openApp("Calculator"))
        try await Task.sleep(for: .seconds(1.5))
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").first?.processIdentifier else { return write("no Calculator") }
        let app = AXUIElementCreateApplication(pid)
        func get(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, k as CFString, &v); return v }
        func all(_ e: AXUIElement, _ d: Int = 0) -> [AXUIElement] { d > 14 ? [] : [e] + (get(e, "AXChildren") as? [AXUIElement] ?? []).flatMap { all($0, d + 1) } }
        func shown() -> String { (get(app, "AXWindows") as? [AXUIElement] ?? []).flatMap { all($0) }.filter { get($0, "AXRole") as? String == "AXStaticText" }.compactMap { get($0, "AXValue") as? String }.joined(separator: " | ") }
        let shot = try await mac.screenshot()
        write("screenshot \(shot.width)x\(shot.height), \(shot.data.count / 1024) KB")
        try await mac.perform(["type": "keypress", "keys": ["ESC"]])
        try await mac.perform(["type": "type", "text": "12*34="])
        try await Task.sleep(for: .seconds(0.5))
        write("front app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"), our panel has keyboard: \(mac.panel?.isKeyWindow ?? false)")
        write("typed 12*34=, Calculator shows: \(shown())")
        try await mac.perform(["type": "keypress", "keys": ["ESC"]])
        let buttons = (get(app, "AXWindows") as? [AXUIElement] ?? []).flatMap { all($0) }.filter { get($0, "AXRole") as? String == "AXButton" }
        guard let seven = buttons.first(where: { [get($0, "AXDescription") as? String, get($0, "AXTitle") as? String, get($0, "AXIdentifier") as? String].contains { ["7", "Seven", "seven"].contains($0) } }) else { return write("no 7 button among \(buttons.count)") }
        var p = CGPoint.zero, z = CGSize.zero
        AXValueGetValue(get(seven, "AXPosition") as! AXValue, .cgPoint, &p); AXValueGetValue(get(seven, "AXSize") as! AXValue, .cgSize, &z)
        let d = CGDisplayBounds(CGMainDisplayID()), k = Double(shot.width) / d.width   // screenshot pixels per point
        try await mac.perform(["type": "click", "button": "left", "x": Int((p.x + z.width / 2) * k), "y": Int((p.y + z.height / 2) * k)])
        try await Task.sleep(for: .seconds(0.5))
        write("clicked 7, Calculator shows: \(shown())")
    }
    var replySeconds: Double { Double(bytes) / 48000 }
}
#endif
