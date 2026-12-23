import AppKit
import SwiftUI
import ScreenCaptureKit
import Carbon.HIToolbox
import Combine
import AVFoundation
import ServiceManagement
import MidairCore

enum Hotkey {
    static let choices: [(name: String, mods: Int)] = [
        ("⌃⌥Space", controlKey | optionKey), ("⌘⇧Space", cmdKey | shiftKey), ("⌥⇧Space", optionKey | shiftKey),
    ]
    static var action: () -> Void = {}
    private static var ref: EventHotKeyRef?
    private static var installed = false

    static func register(_ i: Int) {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { Hotkey.action() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(choices[i].mods), EventHotKeyID(signature: 0x46524545, id: 1),
                            GetApplicationEventTarget(), 0, &ref)
    }
}

@MainActor final class AppModel: NSObject, ObservableObject, NSApplicationDelegate, NSMenuDelegate {
    let store = Store()
    let computer = MacComputer()
    let live = LiveConversation()
    let wake = WakeWord()
    let glow = WakeGlow()
    let buddy = Buddy()
    let connections = Connections()
    private let audio = LiveAudio()
    private var mic: Task<Void, Never>?
    private var watch: [AnyCancellable] = []
    let responsesClient = OpenAIClient()
    let chatClient = ChatClient()
    lazy var agent = Agent(responses: responsesClient, chat: chatClient, computer: computer)
    @Published var draft = ""
    @Published var focusRequest = 0

    private var panel: Panel!
    private var settings: NSWindow?
    private var status: NSStatusItem!
    private var lastEscape = Date.distantPast
    private var awake: NSObjectProtocol?

    func applicationWillTerminate(_: Notification) { connections.closeAll() }

    // MARK: wiggle at the notch

    private var wiggle = WiggleDetector()
    private var mouseMonitors: [Any] = []

    /// Wiggling the pointer at the notch starts a conversation.
    private func watchNotchWiggle() {
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: moved) { mouseMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { moved($0); return $0 }) { mouseMonitors.append(l) }
    }

    /// Pushing straight up into the face shoves it back into the notch and ends the conversation.
    private var pushing = false
    private var lastPointer = CGPoint.zero

    private func pointerMoved() {
        let m = NSEvent.mouseLocation
        guard let s = Notch.screen else { return }
        let n = Notch.rect(on: s)
        defer { lastPointer = m }
        if store.buddyStyle == "notch", buddy.shown, buddy.drop > 0.5 || pushing {
            let H = NotchFace.height(n.size)
            let bottom = s.frame.maxY - H                       // the box's lower edge, when fully out
            let inColumn = m.x > n.minX - 6 && m.x < n.maxX + 6
            let goingUp = m.y > lastPointer.y && abs(m.x - lastPointer.x) < (m.y - lastPointer.y) * 1.2
            if !pushing, inColumn, goingUp, lastPointer.y < bottom + 6, m.y >= bottom - 2 { pushing = true }
            if pushing {
                if !inColumn || m.y < lastPointer.y - 4 {
                    pushing = false; buddy.pushLimit = nil       // let go: it springs back down
                } else {
                    // the box's bottom follows the pointer up
                    let depth = (s.frame.maxY - m.y - n.height) / max(1, H - n.height)
                    buddy.pushLimit = max(0, min(1, depth))
                    if m.y >= s.frame.maxY - 3 {                 // pushed all the way into the notch
                        pushing = false
                        WakeLog.write("pushed into the notch")
                        if live.state != .off { live.end() }
                        buddy.dismiss()
                    }
                }
            }
        } else if pushing { pushing = false; buddy.pushLimit = nil }
        // The notch, a little wider, from its bottom edge up to the top of the screen.
        let zone = CGRect(x: n.minX - 50, y: n.minY - 10, width: n.width + 100, height: s.frame.maxY - n.minY + 11)
        guard wiggle.feed(x: m.x, time: ProcessInfo.processInfo.systemUptime, inZone: zone.contains(m)) else { return }
        WakeLog.write("wiggle at the notch")
        if live.state == .off { Task { await startLive() } } else { buddy.flash(.hello, for: 1.2) }
    }

    func applicationDidFinishLaunching(_: Notification) {
        buildMenu()
        agent.settings = { [store] in store.agentSettings }
        agent.connections = connections
        watchNotchWiggle()
        // Duck into the notch while switching apps or Spaces, then pop back out.
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let space = note.name == NSWorkspace.activeSpaceDidChangeNotification
                MainActor.assumeIsolated { self?.buddy.tuck(for: space ? 0.7 : 0.45) }
            }
        }
        connections.loadTokens = { id in
            Keychain.load("mcp-" + id).flatMap { try? JSONDecoder().decode(OAuthTokens.self, from: Data($0.utf8)) }
        }
        connections.saveTokens = { id, t in
            Keychain.save("mcp-" + id, t.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
        Task.detached { [connections] in await connections.connectAll() }
        agent.onFinished = { [weak self] text in
            self?.buddy.flash(.happy, for: 2.5); self?.finishedAt = Date()
            self?.live.tell("The Mac agent finished and reports: \(text)")
            self?.textBack(text.isEmpty ? "Done." : text)
        }
        buddy.state = { [weak self] in self?.buddyState() ?? (.idle, false) }
        buddy.bubble = { [weak self] in self?.bubbleText() ?? "" }
        buddy.status = { [weak self] in self?.statusText() ?? "" }
        agent.timing = { WakeLog.write($0, file: "agent.log") }
        agent.rebuildSelf = { [weak self] in await self?.rebuildMyself() ?? "Failed: Midair is shutting down." }
        buddy.voiceLevel = { [weak self] in self?.audio.outputLevel ?? 0 }
        buddy.micLevel = { [weak self] in self?.live.state == .on ? self?.audio.inputLevel ?? 0 : 0 }
        store.$buddyStyle.sink { [weak self] s in self?.buddy.style = BuddyStyle(rawValue: s) ?? .notch }.store(in: &watch)
        store.$buddy.sink { [weak self] on in self?.buddy.enabled = on }.store(in: &watch)
        // What the voice chat is doing, never what is said.
        live.$state.removeDuplicates().dropFirst().sink { WakeLog.write("voice chat: \($0)") }.store(in: &watch)
        live.$problem.compactMap { $0 }.sink { WakeLog.write("voice chat problem: \($0.prefix(160))") }.store(in: &watch)
        live.$userSpeaking.removeDuplicates().dropFirst().sink { WakeLog.write($0 ? "you started talking" : "you stopped talking") }.store(in: &watch)
        live.$saying.map { !$0.isEmpty }.removeDuplicates().dropFirst().sink { if $0 { WakeLog.write("it is answering") } }.store(in: &watch)
        live.$problem.compactMap { $0 }.sink { [weak self] _ in self?.buddy.flash(.confused, for: 3) }.store(in: &watch)
        computer.speed = { [store] in store.speed }
        computer.userIsTyping = { [weak self] in self.map { $0.panel.isKeyWindow && !$0.draft.isEmpty } ?? false }
        computer.onEscape = { [weak self] in self?.escape() }
        computer.watchUser()
        agent.$approval.compactMap { $0 }.sink { [weak self] q in
            self?.live.tell("The Mac agent is waiting for the user to click Allow or Don't allow for: \(q)")
            self?.textBack("Need your OK:\n\(q)\n\nReply yes or no.", keepWaiting: true)
        }.store(in: &watch)
        store.$texting.combineLatest(store.$textOwner, store.$security).sink { [weak self] on, owner, level in
            self?.watchTexts(on && !owner.isEmpty && level != .locked)
        }.store(in: &watch)
        agent.$error.compactMap { $0 }.sink { [weak self] e in
            self?.buddy.flash(.confused, for: 3)
            self?.live.tell("The Mac agent hit a problem and stopped: \(e)")
            self?.textBack("Hit a problem: \(e)")
        }.store(in: &watch)
        store.$voiceLock.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.applyVoiceLock() } }.store(in: &watch)
        applyVoiceLock()
        wake.onStranger = { [weak self] in
            guard let self else { return }
            buddy.flash(.confused, for: 1.5)
            doubted()
        }
        live.onStranger = { [weak self] in self?.buddy.flash(.confused, for: 1.2); self?.doubted() }
        wake.onHeardName = { [weak self] in Chime.wake(); self?.glow.play(); self?.buddy.flash(.hello, for: 1.6) }
        wake.onWake = { [weak self] rest in
            guard let self else { return }
            reveal()
            Task { await self.startLive(firstWords: rest) }
        }
        // Listen for the name whenever no conversation is on. The delay lets one mic session close before the next opens.
        Publishers.CombineLatest3(store.$wakeWord, store.$hasOpenAIKey, live.$state.map { $0 == .off }.removeDuplicates())
            .debounce(for: .seconds(0.7), scheduler: DispatchQueue.main)
            .sink { [weak self] on, key, idle in
                guard let self else { return }
                if on, key, idle { Task { await self.wake.start() } } else { self.wake.stop() }
            }.store(in: &watch)
        live.onTask = { [weak self] in WakeLog.write("it was given a task"); self?.send($0) }
        live.onShowText = { [weak self] in self?.computer.showText($0, color: $1, background: $2) }
        // The screen stays on while it works; it can't see a sleeping one.
        agent.$phase.map { $0 != .idle }.removeDuplicates().sink { [weak self] busy in
            guard let self else { return }
            if busy, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Midair is working") }
            else if !busy, let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        }.store(in: &watch)
        live.onStop = { [weak self] in self?.agent.stop() }
        live.onCost = { [weak self] in self?.agent.addCost($0) }
        live.onEnded = { [weak self] in self?.mic?.cancel(); self?.mic = nil; self?.audio.stop() }
        Timer.publish(every: 15, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self else { return }
            live.hangUpIfIdle(after: 300, busy: agent.isRunning)
            keepListening()
        }.store(in: &watch)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {   // the mic session does not survive sleep
                guard let self else { return }
                self.wake.stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.keepListening() }
            }
        }

        panel = Panel(contentRect: CGRect(x: 0, y: 0, width: 400, height: 110),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: PanelView(app: self, agent: agent, live: live, overlay: computer.overlay, wake: wake, store: store))
        host.sizingOptions = []
        panel.contentView = host
        computer.panel = panel

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "d", panel.isKeyWindow { toggleVoice(); return nil }
            if e.keyCode == UInt16(kVK_Escape) { escape() }
            return e
        }
        Hotkey.action = { [weak self] in self?.toggle() }
        registerHotkey()

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let m = NSMenu()
        m.delegate = self   // rebuilt each time it opens, so it always shows the current settings
        status.menu = m
        Publishers.CombineLatest4(wake.$listening, live.$state, store.$wakeWord, wake.$problem)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _, _ in self?.updateStatusIcon() }
            .store(in: &watch)
        // Without the typing bar, it still comes up when Midair needs a click or has something to report.
        agent.$approval.compactMap { $0 }.sink { [weak self] _ in self?.show() }.store(in: &watch)
        agent.$error.compactMap { $0 }.sink { [weak self] _ in self?.show() }.store(in: &watch)
        live.$problem.compactMap { $0 }.sink { [weak self] _ in self?.show() }.store(in: &watch)

        reveal()
        #if MIDAIR_TEST
        runSelfTest()
        #else
        if store.oldFullAccess { store.oldFullAccess = false; offerFullAccess() }   // it does more now: ask once
        if !store.onboarded { showWelcome() }
        else if !store.hasKey || !CGPreflightScreenCaptureAccess() || !AXIsProcessTrusted() { showSettings() }
        #endif
    }

    #if MIDAIR_TEST
    private func runSelfTest() {
        let a = CommandLine.arguments
        func arg(_ n: String) -> String? { a.firstIndex(of: n).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        guard let path = arg("--log") else { return }
        let t = SelfTest(path: path)
        t.write("key saved: \(store.hasKey), screen: \(CGPreflightScreenCaptureAccess()), accessibility: \(AXIsProcessTrusted()), mic: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue), security: \(store.security.rawValue)")
        agent.$phase.removeDuplicates().sink { t.write("agent: \($0)") }.store(in: &watch)
        agent.$error.compactMap { $0 }.sink { t.write("agent error: \($0)") }.store(in: &watch)
        agent.$approval.compactMap { $0 }.sink { t.write("needs approval: \($0)") }.store(in: &watch)
        let told = agent.onFinished
        agent.onFinished = { t.write("agent finished: \($0)"); told($0) }
        Task {
            // --connect "name|command": a throwaway connection, kept out of the user's own list.
            if let spec = arg("--connect"), let bar = spec.firstIndex(of: "|"),
               let server = MCPServer.parse(name: String(spec[..<bar]), String(spec[spec.index(after: bar)...])) {
                let temp = Connections(file: FileManager.default.temporaryDirectory.appendingPathComponent("midair-test-mcp.json"))
                await temp.add(server)
                t.write("connection \(server.id): \(temp.status(server.id))")
                agent.connections = temp
            }
            // --card file: draw whatever is on the overlay to a picture, every second.
            if let f = arg("--card") {
                Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.computer.overlay.card != nil else { return }
                        let r = ImageRenderer(content: OverlayView(model: self.computer.overlay).frame(width: 1100, height: 600).background(.gray))
                        if let t = r.nsImage?.tiffRepresentation { try? NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: f)) }
                    }
                }
            }
            // --welcome dir: draw every page of the welcome window to pictures.
            // --panel dir: true pictures of Midair's own windows (panel, cloud, notch pill), nothing else on screen.
            if let dir = arg("--panel") {
                show(); buddy.style = .cloud; buddy.bubble = { "open safari and find the weather" }; buddy.status = { "Opening Safari" }
                buddy.flash(.listening, for: 4); try? await Task.sleep(for: .seconds(1.5))
                let mine = NSApp.windows.filter(\.isVisible).compactMap { CGWindowID(exactly: $0.windowNumber) }
                do { let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    t.write("my windows \(mine.count), of \(all.windows.count)")
                    for w in all.windows where mine.contains(w.windowID) {
                        let c = SCStreamConfiguration(); c.width = Int(w.frame.width * 2); c.height = Int(w.frame.height * 2); c.showsCursor = false
                        let img = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c)
                            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/win\(Int(w.frame.width))x\(Int(w.frame.height)).png"))
                    }
                } catch { t.write("pictures failed: \(error.localizedDescription)") }
            }
            if let dir = arg("--welcome") {
                for p in 0..<WelcomeView.pages {
                    showWelcome(page: p)
                    try? await Task.sleep(for: .seconds(1))
                    if let v = welcome?.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: r)
                        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/w\(p).png"))
                    }
                }
                t.write("welcome pages drawn")
                welcome?.close()
            }
            // --sh "cmd": run a shell command from inside the app (sees the app's own permissions).
            if let cmd = arg("--sh") { t.write("sh: " + (await Shell.run(cmd, timeout: 120))) }
            if let task = arg("--task") { t.write("task: \(task)"); send(task) }
            if let task2 = arg("--task2") {
                while !agent.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
                while agent.isRunning { try? await Task.sleep(for: .milliseconds(200)) }
                t.write("task2: \(task2)"); send(task2)
            }
            if let wav = arg("--wav"), let key = store.openAIKey {
                let run = live.onTask
                live.onTask = { t.write("voice -> use_mac: \($0)"); run($0) }
                live.onEvent = { e in
                    let k = e["type"] as? String ?? ""
                    if k == "error" { t.write("error: \(e["error"] ?? "")") }
                    if k == "response.output_audio_transcript.done" { t.write("voice says: \(e["transcript"] ?? "")") }
                    if k.hasSuffix("transcription.completed") { t.write("voice heard: \(e["transcript"] ?? "")") }
                    if k == "response.done" { t.write("response done: \((e["response"] as? JSON)?["status"] ?? "")") }
                }
                live.look = store.watchScreen && store.security != .locked ? { [weak self] in await self?.computer.glance() } : nil
                live.start(socket: OpenAISocket(key: key, model: store.voiceModel), speaker: t, model: store.voiceModel, voice: store.voice, custom: store.liveInstructions)
                Task { try? await t.feed(wav, to: live) }
            }
            if let wav = arg("--wake") {
                wake.onHeardName = { t.write("name heard") }
                wake.onWake = { t.write("WOKE, rest: \"\($0)\"") }
                wake.onTranscript = { t.write("transcript: \"\($0)\"") }
                store.wakeWord ? () : t.write("wake word is off in settings")
                for _ in 0..<60 where !wake.listening { try? await Task.sleep(for: .seconds(0.5)) }
                t.write("listening: \(wake.listening), problem: \(wake.problem ?? "none"), mic: \(wake.micName)")
                let before = wake.micBuffers
                try? await Task.sleep(for: .seconds(2))
                t.write("live mic buffers in 2 s: \(wake.micBuffers - before)")
                wake.stop(); try? await Task.sleep(for: .seconds(0.5))
                for f in wav.split(separator: ",") {
                    await wake.start(useMic: false)
                    t.write("playing \(f.split(separator: "/").last ?? "")")
                    if let a = try? AVAudioFile(forReading: URL(fileURLWithPath: String(f))) {
                        while a.framePosition < a.length, wake.listening, let b = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: 2400) {
                            guard (try? a.read(into: b)) != nil else { break }
                            wake.feed(b); try? await Task.sleep(for: .milliseconds(100))
                        }
                    }
                    try? await Task.sleep(for: .seconds(2))
                    wake.stop(); try? await Task.sleep(for: .seconds(0.3))
                }
            }
            if let png = arg("--buddy") {
                Buddy.contactSheet(to: png, t: 1.0)
                Buddy.contactSheet(to: png.replacingOccurrences(of: ".png", with: "-b.png"), t: 2.3)
                t.write("buddy sheet written")
            }
            // --ring out.wav: what the wake mic heard over the last 6 s, saved as 16 kHz WAV.
            // --hear: log what the live wake recognizer hears (diagnostics only).
            if arg("--hear") != nil {
                wake.onTranscript = { t.write("heard: \"\($0)\"") }
                wake.onHeardName = { t.write("name heard") }
            }
            // --wiggle: shake the pointer at the notch like a person would, then put it back.
            if arg("--wiggle") != nil, let sc = Notch.screen {
                try? await Task.sleep(for: .seconds(2))
                let n = Notch.rect(on: sc), back = CGEvent(source: nil)?.location ?? .zero
                let topY = NSScreen.screens[0].frame.maxY - sc.frame.maxY + 6   // CG coordinates are flipped
                live.$state.removeDuplicates().sink { t.write("live: \($0)") }.store(in: &watch)
                for i in 0..<40 {
                    let x = n.midX + (i / 5 % 2 == 0 ? 1 : -1) * CGFloat(i % 5) * 9
                    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: topY), mouseButton: .left)?.post(tap: .cghidEventTap)
                    try? await Task.sleep(for: .milliseconds(12))
                }
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: back, mouseButton: .left)?.post(tap: .cghidEventTap)
                t.write("wiggled; buddy shown: \(buddy.shown)")
                try? await Task.sleep(for: .seconds(6))
                t.write("after 6 s: shown \(buddy.shown), drop \(String(format: "%.2f", buddy.drop)), face \(String(format: "%.2f", buddy.face)), mood \(buddy.mood), live \(live.state)")
                // switch apps: it should duck in, then come back
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
                for ms in [150, 350, 600, 900, 1400] {
                    try? await Task.sleep(for: .milliseconds(ms == 150 ? 150 : 250))
                    t.write("switching +\(ms) ms: drop \(String(format: "%.2f", buddy.drop)) face \(String(format: "%.2f", buddy.face))")
                }
                try? await Task.sleep(for: .seconds(1.5))
                // push straight up through the box into the notch
                let bottomCG = NSScreen.screens[0].frame.maxY - sc.frame.maxY + NotchFace.height(n.size)
                var y = bottomCG + 40
                while y > topY - 6 {
                    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: n.midX, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
                    try? await Task.sleep(for: .milliseconds(14))
                    if Int(y) % 24 == 0 { t.write("pushing: pointer \(Int(y - topY + 6)) pt from top, limit \(buddy.pushLimit.map { String(format: "%.2f", $0) } ?? "none"), drop \(String(format: "%.2f", buddy.drop))") }
                    y -= 6
                }
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: n.midX, y: 0), mouseButton: .left)?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(80))
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: back, mouseButton: .left)?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .seconds(1))
                t.write("after push: shown \(buddy.shown), drop \(String(format: "%.2f", buddy.drop)), live \(live.state)")
                live.end()
            }
            if let out = arg("--ring") {
                try? await Task.sleep(for: .seconds(9))
                let a = wake.recentAudio(seconds: 6)
                let rms = a.isEmpty ? 0 : (a.reduce(0) { $0 + $1 * $1 } / Float(a.count)).squareRoot()
                t.write("ring: \(a.count) samples, rms \(rms)")
                var d = Data()
                func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
                func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
                d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + a.count * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
                u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16); d.append(contentsOf: Array("data".utf8)); u32(UInt32(a.count * 2))
                for x in a { u16(UInt16(bitPattern: Int16(max(-1, min(1, x)) * 32767))) }
                try? d.write(to: URL(fileURLWithPath: out))
            }
            if arg("--mac") != nil { do { try await t.checkMac(computer) } catch { t.write("mac check failed: \(error.localizedDescription)") } }
            if arg("--mic") != nil {
                var n = 0, loud = 0.0
                do { try audio.start { d in
                    let v = d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
                    let rms = (v.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) } / Double(max(1, v.count))).squareRoot()
                    DispatchQueue.main.async { if n == 0 { t.write("first mic audio") }; n += d.count; loud = max(loud, rms) } }; t.write("audio started") } catch { t.write("audio failed: \(error)") }
                for i in 0..<6 {
                    audio.play(Data(count: 24000), item: "x\(i)")
                    try? await Task.sleep(for: .seconds(1))
                }
                t.write("mic seconds captured in 6 s: \(Double(n) / 48000)")
                t.write("loudest: \(loud)")
                t.write("using \(audio.micKind)"); t.write(audio.summary)
                audio.stop(); try? audio.start { _ in }; try? await Task.sleep(for: .seconds(1)); audio.stop()
                t.write("audio restart ok")
            }
            try? await Task.sleep(for: .seconds(Double(arg("--seconds") ?? "30")!))
            t.write(String(format: "end. state: %@, problem: %@, reply audio: %.1f s, cost: $%.4f", "\(live.state)", live.problem ?? "none", t.replySeconds, agent.cost))
            NSApp.terminate(nil)
        }
    }
    #endif

    /// Without an Edit menu, ⌘V does nothing in the key field.
    private func buildMenu() {
        let main = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
        let appMenu = NSMenu(), edit = NSMenu(title: "Edit")
        appMenu.addItem(withTitle: "Quit Midair", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        appItem.submenu = appMenu; editItem.submenu = edit
        main.addItem(appItem); main.addItem(editItem)
        NSApp.mainMenu = main
    }

    // MARK: menu bar

    private var listeningSummary: String {
        if live.state != .off { return "In a conversation" }
        if !store.hasOpenAIKey { return "Not listening: add an OpenAI key" }
        if !store.wakeWord { return "Not listening for “Jarvis”" }
        if wake.listening { return "Listening for “Jarvis”" }
        if let p = wake.problem { return "Not listening: " + p }
        return "Starting to listen…"
    }

    private func updateStatusIcon() {
        let name = live.state != .off ? "waveform.circle.fill" : wake.listening ? "waveform" : "mic.slash"
        status.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: listeningSummary)
        status.button?.toolTip = "Midair — " + listeningSummary
    }

    /// Tests and builds the source this app came from, then restarts into it. The running version is kept
    /// as Midair-previous.app and comes back by itself if the new one does not stay up.
    private func rebuildMyself() async -> String {
        guard let src = Bundle.main.object(forInfoDictionaryKey: "MidairSource") as? String,
              FileManager.default.fileExists(atPath: src + "/build.sh") else { return "Failed: my source folder is missing." }
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let app = Bundle.main.bundlePath
        #if MIDAIR_TEST
        let flavor = " test", built = src + "/build/test/Midair.app"
        #else
        let flavor = "", built = src + "/build/Midair.app"
        #endif
        let backup = (app as NSString).deletingLastPathComponent + "/Midair-previous.app"

        let test = await Shell.run("setopt pipefail; cd \(q(src)) && swift test 2>&1 | tail -30", timeout: 600)
        guard test.hasSuffix("exit code 0)") else { return "The tests failed, so I kept the current version. Output:\n" + test }
        let saved = await Shell.run("rm -rf \(q(backup)) && cp -R \(q(app)) \(q(backup))", timeout: 120)
        guard saved.hasSuffix("exit code 0)") else { return "Could not back up the current version, so I stopped:\n" + saved }
        let build = await Shell.run("setopt pipefail; cd \(q(src)) && ./build.sh\(flavor) 2>&1 | tail -30", timeout: 600)
        guard build.hasSuffix("exit code 0)") else {
            _ = await Shell.run("[ -d \(q(app)) ] || cp -R \(q(backup)) \(q(app))", timeout: 120)
            return "The build failed, so I kept the current version. Output:\n" + build
        }
        if built != app { _ = await Shell.run("rm -rf \(q(app)) && cp -R \(q(built)) \(q(app))", timeout: 120) }

        // Restart once this process has quit; put the old version back if the new one does not stay up.
        let restart = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        open \(q(app)); sleep 8
        if ! pgrep -f 'Midair.app/Contents/MacOS/Midair' >/dev/null; then
          rm -rf \(q(app)); cp -R \(q(backup)) \(q(app)); open \(q(app))
        fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", restart]
        do { try p.run() } catch { return "Built, but could not restart: \(error.localizedDescription). Quit and reopen Midair." }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
        return "Tests passed and the new version is built. Midair restarts in 2 seconds."
    }

    // MARK: voice ID

    @Published var voiceProfile = VoiceProfile.load()
    private var voiceModel: VoiceID?
    private func voiceID() -> VoiceID? {
        if voiceModel == nil, VoiceID.installed { voiceModel = try? VoiceID() }
        return voiceModel
    }

    /// Who said it: the owner or not, with the score (nil when there wasn't enough speech).
    nonisolated static func judge(_ id: VoiceID, _ profile: VoiceProfile, _ audio: [Float]) -> (owner: Bool, score: Float?) {
        guard let e = try? id.embed(audio) else { return (false, nil) }
        let r = profile.check(e)
        return (r.owner, r.score)
    }

    private var ownerGate = OwnerGate()
    private var doubts: [Date] = []
    /// Being ignored without a word is baffling, so say why the second time.
    private func doubted() {
        doubts = doubts.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
        guard doubts.count >= 2 else { return }
        doubts = []
        computer.chooseDisplay()
        computer.showText("I heard you, but wasn't sure it was you. If it was, try a longer sentence, or turn off “Only answer my voice” in Settings › Your Voice.", color: nil, background: nil)
    }

    func applyVoiceLock() {
        guard store.voiceLock else { wake.voiceCheck = nil; live.speakerCheck = nil; return }
        guard let profile = voiceProfile, let id = voiceID() else {
            // The lock is on but can't check anyone, so nobody gets in by voice.
            wake.voiceCheck = { _ in (false, nil) }; live.speakerCheck = { _ in false }
            WakeLog.write("voice lock is on but the voiceprint or model is missing: refusing everyone")
            return
        }
        wake.voiceCheck = { [weak self] audio in
            let r = Self.judge(id, profile, audio)
            self?.ownerGate.reset()
            if r.owner { _ = self?.ownerGate.admit(r.score); self?.doubts = [] }
            return r
        }
        live.speakerCheck = { [weak self] pcm in
            let score = await Task.detached { Self.judge(id, profile, VoiceID.floats(pcm16: pcm, rate: 24_000)).score }.value
            guard let self else { return false }
            let ok = ownerGate.admit(score)
            WakeLog.write("said in conversation: \(ok ? "answered" : "ignored, not you") (score \(score.map { String(format: "%.2f", $0) } ?? "none"))")
            if ok { doubts = [] }
            return ok
        }
    }

    enum VoiceStep { case idle, recording(Int, String), working, done(String), failed(String) }
    @Published var voiceStep = VoiceStep.idle
    static let enrollLines = [
        "The quick brown fox jumps over the lazy dog, then naps in the sun.",
        "Please open my calendar and tell me what I have going on this week.",
        "I'd like a large coffee with oat milk and a blueberry muffin, thanks.",
    ]

    /// Records the user reading each line and saves their voiceprint.
    func learnVoice() {
        guard let id = voiceID() else { voiceStep = .failed("The voice model isn't installed."); return }
        guard wake.listening else { voiceStep = .failed("Turn on Listen for “Jarvis” first, and end any conversation. It uses the same mic."); return }
        Task {
            wake.muted = true
            defer { wake.muted = false }
            var prints: [[Float]] = []
            var attempts = 0
            while prints.count < Self.enrollLines.count, attempts < 6 {
                attempts += 1
                voiceStep = .recording(prints.count + 1, Self.enrollLines[prints.count])
                try? await Task.sleep(for: .seconds(6))
                let audio = wake.recentAudio(seconds: 6)
                voiceStep = .working
                if let e = await Task.detached(operation: { try? id.embed(audio) }).value { prints.append(e) }
            }
            guard prints.count == Self.enrollLines.count else {
                voiceStep = .failed("Couldn't hear enough. Check the mic and try again somewhere quieter."); return
            }
            // Then the wake word by itself, which is what it usually has to go on.
            var quick: [[Float]] = []
            attempts = 0
            while quick.count < 4, attempts < 8 {
                attempts += 1
                voiceStep = .recording(Self.enrollLines.count + quick.count + 1, "Jarvis")
                try? await Task.sleep(for: .seconds(2.5))
                let audio = wake.recentAudio(seconds: 2.5)
                if let e = await Task.detached(operation: { try? id.embed(audio) }).value { quick.append(e) }
            }
            guard quick.count == 4 else {
                voiceStep = .failed("Couldn't hear “Jarvis” clearly. Try again, a bit louder."); return
            }
            let p = VoiceProfile(prints: prints, quick: quick)
            do { try p.save() } catch { voiceStep = .failed("Couldn't save: \(error.localizedDescription)"); return }
            voiceProfile = p
            store.voiceLock = true
            applyVoiceLock()
            voiceStep = .done("Got it. Now it only answers your voice.")
        }
    }

    /// Listens for 4 seconds and says whether that was the owner.
    func testVoice() {
        guard let id = voiceID(), let profile = voiceProfile else { return }
        guard wake.listening else { voiceStep = .failed("Turn on Listen for “Jarvis” first."); return }
        Task {
            wake.muted = true
            defer { wake.muted = false }
            voiceStep = .recording(0, "Say anything for a few seconds…")
            try? await Task.sleep(for: .seconds(4))
            let audio = wake.recentAudio(seconds: 4)
            voiceStep = .working
            let r = await Task.detached { Self.judge(id, profile, audio) }.value
            let score = r.score.map { String(format: "%.2f, needs %.2f", $0, VoiceProfile.bar) } ?? "not enough speech"
            voiceStep = r.score == nil ? .failed("Didn't hear enough speech.") : .done(r.owner ? "That's you (\(score))." : "That's not you (\(score)).")
        }
    }

    @Published var installingVoice = false
    @Published var installProblem: String?
    func installVoiceModel() {
        guard !installingVoice else { return }
        installingVoice = true; installProblem = nil
        Task {
            do { try await VoiceModelInstaller().install(); applyVoiceLock() } catch { installProblem = error.localizedDescription }
            installingVoice = false
        }
    }

    func forgetVoice() {
        try? FileManager.default.removeItem(at: VoiceProfile.file)
        voiceProfile = nil; store.voiceLock = false; applyVoiceLock(); voiceStep = .idle
    }

    // MARK: texting

    @Published var textProblem: String?
    private var textLoop: Task<Void, Never>?
    /// Who to text the result to, while a task that came in by text is running.
    private var textReplyTo: String?

    private func watchTexts(_ on: Bool) {
        textLoop?.cancel(); textLoop = nil; textProblem = nil
        guard on else { return }
        let inbox = TextInbox()
        textLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let owner = self?.store.textOwner else { return }
                let result = await Task.detached { () -> Result<[IncomingText], Error> in
                    Result { try inbox.poll(owner: owner) }
                }.value
                switch result {
                case .success(let texts):
                    self?.textProblem = nil
                    for t in texts { self?.received(t.text, from: owner) }
                case .failure(let e):
                    self?.textProblem = (e as? TextInbox.Failure) == .missing
                        ? "Messages isn't set up on this Mac."
                        : "Midair needs Full Disk Access to read your texts: System Settings › Privacy & Security › Full Disk Access."
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func received(_ text: String, from owner: String) {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: .punctuationCharacters)
        if agent.approval != nil, textReplyTo != nil, ["yes", "y", "ok", "allow", "no", "n", "stop", "don't"].contains(plain) {
            agent.answerApproval(["yes", "y", "ok", "allow"].contains(plain))
            return
        }
        guard let command = TextInbox.command(text) else { return }
        if agent.isRunning {
            if command.lowercased().hasPrefix("stop") { textReplyTo = nil; agent.stop(); send(text: "Stopped.", to: owner) }
            else { send(text: "Still busy with the last thing. Text “Jarvis stop” to cancel it.", to: owner) }
            return
        }
        textReplyTo = owner
        buddy.flash(.hello, for: 1.6)
        agent.send(command)
    }

    private func textBack(_ text: String, keepWaiting: Bool = false) {
        guard let who = textReplyTo else { return }
        if !keepWaiting { textReplyTo = nil }
        send(text: text, to: who)
    }

    private func send(text: String, to who: String) {
        // The parachute marks Midair's own texts, which never start with "Jarvis", so they can't re-trigger it.
        Task { if let e = await TextSender.send("🪂 " + text, to: who) { self.textProblem = "Couldn't send a text: \(e)" } }
    }

    /// What the buddy should look like, and whether there is anything going on.
    private var finishedAt = Date.distantPast
    /// The bubble at the pointer: the conversation only, never over your work while it clicks.
    private func bubbleText() -> String {
        switch live.state {
        case .off: return ""
        case .connecting: return "Connecting…"
        case .on: break
        }
        if audio.isSpeaking, !live.saying.isEmpty { return live.saying }
        if live.userSpeaking { return live.heard.isEmpty ? "Listening…" : live.heard }
        if agent.phase != .idle { return "" }
        return live.heard.isEmpty ? "Listening…" : live.heard
    }
    /// The pill beside the notch: what it's doing.
    private func statusText() -> String {
        if agent.approval != nil { return "Needs your OK" }
        let said = agent.said.trimmingCharacters(in: .whitespacesAndNewlines)
        switch agent.phase {
        case .thinking: return said.isEmpty ? "Thinking…" : said
        case .acting: return said.isEmpty ? "Working…" : said
        case .idle: return Date().timeIntervalSince(finishedAt) < 4 ? said : ""
        }
    }

    private func buddyState() -> (mood: Mood, busy: Bool) {
        if agent.approval != nil { return (.asking, true) }
        if live.state == .connecting { return (.thinking, true) }
        if live.state == .on {
            if live.userSpeaking { return (.listening, true) }
            if audio.isSpeaking { return (.talking, true) }
        }
        switch agent.phase {
        case .acting: return (.working, true)
        case .thinking: return (.thinking, true)
        case .idle: break
        }
        if live.state == .on { return (.listening, true) }   // waiting for you
        return (.idle, false)
    }

    /// Restarts the wake word if it should be on but is not (after sleep or a lost mic).
    private func keepListening() {
        guard store.wakeWord, store.hasOpenAIKey, live.state == .off, !wake.listening, wake.problem == nil else { return }
        Task { await wake.start() }
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func item(_ title: String, _ action: Selector?, on: Bool? = nil, key: String = "", tag: Int = 0, enabled: Bool = true) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.target = self; i.tag = tag
            if let on { i.state = on ? .on : .off }
            if !enabled { i.action = nil }
            return i
        }
        let summary = NSMenuItem(title: listeningSummary, action: nil, keyEquivalent: "")
        summary.isEnabled = false
        m.addItem(summary)
        m.addItem(.separator())
        m.addItem(item("Listen for “Jarvis”", #selector(menuToggleWake), on: store.wakeWord))
        m.addItem(item(live.state == .off ? "Start Conversation" : "End Conversation", #selector(menuToggleVoice)))
        m.addItem(.separator())
        let levels = NSMenu()
        for (i, l) in SecurityLevel.allCases.enumerated() { levels.addItem(item(l.name, #selector(menuPickSecurity), on: store.security == l, tag: i)) }
        let levelItem = NSMenuItem(title: "Security: \(store.security.name)", action: nil, keyEquivalent: ""); levelItem.submenu = levels
        m.addItem(levelItem)
        m.addItem(item("Show Typing Bar", #selector(menuToggleTypingBar), on: store.typingBar))
        m.addItem(item("Show Buddy at Cursor", #selector(menuToggleBuddy), on: store.buddy))
        let styles = NSMenu()
        styles.addItem(item("Notch Blob", #selector(menuPickBuddyStyle), on: store.buddyStyle == "notch", tag: 2))
        styles.addItem(item("Orange Cloud", #selector(menuPickBuddyStyle), on: store.buddyStyle == "cloud", tag: 0))
        styles.addItem(item("Cartoon Guy", #selector(menuPickBuddyStyle), on: store.buddyStyle == "cartoon", tag: 1))
        let styleItem = NSMenuItem(title: "Buddy Style", action: nil, keyEquivalent: ""); styleItem.submenu = styles
        m.addItem(styleItem)
        let voices = NSMenu()
        for (i, v) in Store.voices.enumerated() { voices.addItem(item(v.capitalized, #selector(menuPickVoice), on: store.voice == v, tag: i)) }
        let voiceItem = NSMenuItem(title: "Voice", action: nil, keyEquivalent: ""); voiceItem.submenu = voices
        m.addItem(voiceItem)
        let models = NSMenu()
        for (i, v) in VoiceModel.all.enumerated() { models.addItem(item(v.name, #selector(menuPickVoiceModel), on: store.voiceModel == v.id, tag: i)) }
        let modelItem = NSMenuItem(title: "Voice Model", action: nil, keyEquivalent: ""); modelItem.submenu = models
        m.addItem(modelItem)
        m.addItem(item("Open at Login", #selector(menuToggleLogin), on: SMAppService.mainApp.status == .enabled))
        m.addItem(.separator())
        m.addItem(item(panel.isVisible ? "Hide Typing Bar Now" : "Type a Request…", #selector(toggle)))
        m.addItem(item("Settings…", #selector(showSettings), key: ","))
        m.addItem(item("Welcome & Setup…", #selector(showWelcomeFromMenu)))
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit Midair", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
    }

    @objc private func menuToggleWake() { store.wakeWord.toggle() }
    @objc private func menuToggleVoice() { reveal(); toggleVoice() }
    @objc private func menuToggleTypingBar() {
        store.typingBar.toggle()
        if store.typingBar { show() } else { panel.orderOut(nil) }   // hiding it this way keeps a conversation going
    }
    @objc private func menuPickSecurity(_ i: NSMenuItem) {
        let l = SecurityLevel.allCases[i.tag]
        if l == .full { if store.security != .full { offerFullAccess() } } else { store.security = l }
    }
    /// Full Access always takes a yes to what it gives up. Cancel leaves the level as it was.
    private func offerFullAccess() {
            let a = NSAlert()
            a.messageText = "Turn on Full Access?"
            a.informativeText = fullAccessWarning
            a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Turn On")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertSecondButtonReturn { store.security = .full }
    }
    @objc private func menuToggleBuddy() { store.buddy.toggle() }
    @objc private func menuPickBuddyStyle(_ i: NSMenuItem) { store.buddyStyle = ["cloud", "cartoon", "notch"][i.tag] }
    @objc private func menuPickVoice(_ i: NSMenuItem) { store.voice = Store.voices[i.tag] }
    @objc private func menuPickVoiceModel(_ i: NSMenuItem) { store.voiceModel = VoiceModel.all[i.tag].id }
    @objc private func menuToggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            live.problem = "Could not change Open at Login: \(error.localizedDescription)"
            show()
        }
    }

    func registerHotkey() { Hotkey.register(min(max(store.hotkey, 0), Hotkey.choices.count - 1)) }

    /// The shortcut starts it, and stops it when it's doing something.
    @objc func toggle() {
        if !panel.isVisible, agent.isRunning || live.state != .off { stop(); live.end(); computer.overlay.clear(); return }
        panel.isVisible ? hide() : show()
    }
    /// Shows the typing bar if the user wants it around.
    func reveal() { if store.typingBar { show() } }
    func show() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let f = screen?.visibleFrame, !(panel.isVisible) {
            panel.setFrameTopLeftPoint(CGPoint(x: f.midX - panel.frame.width / 2, y: f.maxY - 10))
        }
        panel.makeKeyAndOrderFront(nil)
        focusRequest += 1
    }
    /// Hiding also ends the task and the mic, so nothing runs unseen.
    func hide() { stop(); live.end(); computer.overlay.clear(); panel.orderOut(nil) }

    func resize(_ height: CGFloat) {
        var f = panel.frame
        guard abs(f.height - height) > 0.5 else { return }
        f.origin.y += f.height - height
        f.size.height = height
        panel.setFrame(f, display: true)
    }

    func submit() { let t = draft; draft = ""; send(t) }
    private func send(_ t: String) {
        if !agent.isRunning { computer.chooseDisplay() }
        agent.send(t)
    }
    func stop() { agent.stop(); live.hush() }
    func newSession() { live.end(); agent.newSession() }
    func toggleVoice() {
        if live.state != .off { live.end(); focusRequest += 1 } else { Task { await startLive() } }
    }
    private func startLive(firstWords: String? = nil) async {
        wake.stop()
        if firstWords == nil { Chime.wake() }   // woken by name already chimed
        glow.play()
        buddy.flash(.hello, for: 1.6)
        guard let key = store.openAIKey, !key.isEmpty else {
            live.problem = "Live voice needs an OpenAI key. Add the OpenAI provider in Settings (voice is OpenAI-only)."
            show(); showSettings(); return
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            live.problem = "Live conversation needs the microphone. Turn Midair on in System Settings > Privacy & Security > Microphone."
            return
        }
        guard live.state == .off else { return }
        live.look = store.watchScreen && store.security != .locked ? { [weak self] in await self?.computer.glance() } : nil
        live.start(socket: OpenAISocket(key: key, model: store.voiceModel), speaker: audio,
                   model: store.voiceModel, voice: store.voice,
                   custom: [store.liveInstructions, agent.memory.prompt].filter { !$0.isEmpty }.joined(separator: "\n\n"), firstWords: firstWords)
        // One stream keeps microphone chunks in order.
        let (chunks, feed) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(50))
        do { try audio.start { feed.yield($0) } } catch {
            live.end()
            live.problem = "Could not start the microphone: \(error.localizedDescription)"
            return
        }
        WakeLog.write("voice chat listens on \(audio.micKind)")
        mic = Task { [live] in for await c in chunks { live.hear(c) } }
    }
    private func escape() {
        if Date().timeIntervalSince(lastEscape) < 1 { stop(); lastEscape = .distantPast } else { lastEscape = Date() }
    }

    private var welcome: NSWindow?
    @objc private func showWelcomeFromMenu() { showWelcome() }
    func showWelcome(page: Int = 0) {
        let w = welcome ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Welcome to Midair"
        w.contentViewController = NSHostingController(rootView: WelcomeView(store: store, app: self, page: page))
        w.isReleasedWhenClosed = false
        if welcome == nil { w.center() }
        welcome = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
    func finishWelcome() { store.onboarded = true; welcome?.close() }

    @objc func showSettings() {
        if settings == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Midair Settings"
            w.contentViewController = NSHostingController(rootView: SettingsView(store: store, app: self))
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }
}

_ = VoiceID.folder   // moves data saved under the old name before anything reads it
let app = NSApplication.shared
let model = MainActor.assumeIsolated { AppModel() }
app.delegate = model
app.setActivationPolicy(.accessory)
app.run()
