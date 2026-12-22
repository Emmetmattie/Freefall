import AVFoundation
import CoreAudio
import Speech
import MidairCore

/// A small local log of what the wake-word listener does: ~/Library/Logs/Midair/wake.log.
/// Only states, never what was said; nothing is sent anywhere.
enum WakeLog {
    private static let queue = DispatchQueue(label: "midair.wakelog")
    static let dir: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Midair")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    static let url = dir.appendingPathComponent("wake.log")
    static func write(_ s: String, file: String = "wake.log") {
        let url = dir.appendingPathComponent(file)
        let line = "\(Date().formatted(.iso8601.time(includingFractionalSeconds: true)))  \(s)\n"
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? Data(line.utf8).write(to: url) }
        }
    }
}

/// Listens for "Jarvis" with Apple's on-device recognition only. Audio never leaves the Mac.
@MainActor final class WakeWord: NSObject, ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var problem: String?
    /// What you're saying right now, once you've said the name (or pressed the mic). Shown in the
    /// orb's bubble; never logged or sent anywhere by the listener.
    @Published private(set) var heardLive = ""
    /// The mic button or wiggle was used and it's waiting for you to speak.
    @Published private(set) var awaitingRequest = false
    private var clearHeard: Task<Void, Never>?
    /// Called once the user pauses, with anything they said after the name.
    var onWake: (String) -> Void = { _ in }
    var onHeardName: () -> Void = {}
    /// When set, only a voice this accepts can wake Midair. Gets the last few seconds at 16 kHz.
    var voiceCheck: (([Float]) -> (owner: Bool, score: Float?))?
    /// Someone else said the name.
    var onStranger: () -> Void = {}
    #if MIDAIR_TEST
    /// Every transcript the recognizer emits, for diagnostics.
    var onTranscript: (String) -> Void = { _ in }
    #endif

    private let recognizer = SFSpeechRecognizer()
    private let mic = WakeMic()
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var refresh: Task<Void, Never>?
    private var pause: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var transcript = ""
    private var named = false
    private var namedAt = Date()
    private var wanted = false
    /// Set by listenForRequest: everything said is the request, no name needed.
    private var requestMode = false
    /// No voice chat follows the name (no OpenAI key), so the request has to be heard in full here:
    /// wait for it to start, and for a real pause before sending.
    var expectsRequest = false
    /// In that case the request is recorded until you say "stop": this holds what was said before
    /// the recognizer restarted, so a long request carries across restarts.
    private var carried = ""
    private var stopMode: Bool { expectsRequest || requestMode }
    private var requestCap: Task<Void, Never>?
    /// Everything said for the request so far.
    private var currentRequest: String {
        let seg = requestMode ? transcript : (WakePhrase.match(transcript) ?? "")
        return [carried, seg].filter { !$0.isEmpty }.joined(separator: " ")
    }
    private var requestTimeout: Task<Void, Never>?

    func start(useMic: Bool = true, keepProblem: Bool = false) async {
        guard !wanted else { return }
        wanted = true
        if !requestMode { carried = ""; awaitingRequest = false }
        if !keepProblem { problem = nil }
        let speech = await Self.askSpeech()
        let micOK = await AVCaptureDevice.requestAccess(for: .audio)
        if !keepProblem { WakeLog.write("start: speech=\(speech.rawValue) (3=authorized) mic=\(micOK) onDevice=\(recognizer?.supportsOnDeviceRecognition ?? false) locale=\(recognizer?.locale.identifier ?? "none")") }
        guard wanted, !listening else { return }
        guard speech == .authorized, micOK else { return fail("“Jarvis” needs Microphone and Speech Recognition turned on for Midair in System Settings > Privacy & Security.") }
        guard let recognizer, recognizer.supportsOnDeviceRecognition else { return fail("“Jarvis” needs on-device dictation, which this Mac doesn't have for your language.") }
        if useMic {
            guard await mic.start() else { return fail("Could not start the microphone for “Jarvis”.") }
            guard wanted else { mic.stop(); return }
        }
        listening = true
        listen()
    }

    /// Listens for one request without the name (the mic button, the wiggle), then goes back to
    /// listening for the name. Gives up after 8 seconds of nothing.
    func listenForRequest() async {
        stop(); try? await Task.sleep(for: .milliseconds(300))
        requestMode = true; awaitingRequest = true; heardLive = ""; carried = ""
        requestTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.requestMode, !self.named else { return }
            self.requestMode = false; self.awaitingRequest = false; WakeLog.write("no request heard"); self.stop(); await self.start()
        }
        WakeLog.write("listening for a request")
        await start()
    }

    func stop() {
        retry?.cancel(); retry = nil
        wanted = false
        listening = false
        generation += 1
        refresh?.cancel(); pause?.cancel()
        mic.stop()
        mic.target(nil)
        task?.cancel(); task = nil
    }

    private func fail(_ s: String) { problem = s; wanted = false; WakeLog.write("problem: \(s)") }

    private func listen() {
        guard listening, let recognizer else { return }
        generation += 1
        let g = generation
        if stopMode, named { carried = currentRequest; requestMode = true }   // keep recording across a restart
        transcript = ""; named = false
        task?.cancel()
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.requiresOnDeviceRecognition = true
        r.shouldReportPartialResults = true
        r.contextualStrings = ["Jarvis", "Hey Jarvis"]
        // Only the recognition request is swapped; the microphone keeps running.
        mic.target(r)
        task = Self.recognise(recognizer, r) { [weak self] text, ended, err in
            Task { @MainActor in
                if let err {
                    if err.hasSuffix("[kLSRErrorDomain 201]") { self?.dictationOff(g); return }
                    // 1110 "no speech" and 301 "canceled" are routine between phrases.
                    if !err.hasSuffix("1110]"), !err.hasSuffix("301]") { WakeLog.write("recognizer ended with error: \(err)") }
                }
                self?.heard(text, ended, g)
            }
        }
        refresh?.cancel()
        refresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(50))   // keep transcripts short
            while let self, !Task.isCancelled, self.named { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled, self?.generation == g { self?.listen() }
        }
    }

    /// The last few seconds the mic heard, at 16 kHz (empty when not listening).
    func recentAudio(seconds: Double) -> [Float] { listening ? mic.recent(seconds: seconds) : [] }
    /// While true the mic keeps running but the name is ignored (used while learning the user's voice).
    var muted = false

    private func heard(_ text: String?, _ ended: Bool, _ g: Int) {
        guard g == generation, listening else { return }
        if muted { transcript = text ?? ""; if ended { generation += 1; let next = generation; Task { [weak self] in await self?.restartAfterMute(next) } }; return }
        if let text, text != transcript {
            transcript = text
            problem = nil
            #if MIDAIR_TEST
            onTranscript(text)
            #endif
            if requestMode || WakePhrase.match(text) != nil {
                let firstWords = !named && carried.isEmpty
                if !named { named = true; if firstWords { namedAt = Date(); WakeLog.write("heard the name"); onHeardName() } }
                if stopMode {
                    // Records until you say "stop", however long you pause.
                    requestTimeout?.cancel()
                    let req = currentRequest
                    clearHeard?.cancel()
                    if let done = WakePhrase.beforeStop(req) { finish(done, g); return }
                    heardLive = req.isEmpty ? "Listening… say “stop” to send" : req
                    if requestCap == nil {
                        requestCap = Task { [weak self] in   // a safety limit: sends after 2 minutes
                            try? await Task.sleep(for: .seconds(120))
                            guard !Task.isCancelled, let self else { return }
                            WakeLog.write("request recording hit 2 minutes"); self.finish(self.currentRequest, self.generation)
                        }
                    }
                    return
                }
                let rest = requestMode ? text : (WakePhrase.match(text) ?? "")
                clearHeard?.cancel(); heardLive = rest.isEmpty ? "Jarvis…" : rest
                pause?.cancel()
                pause = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(WakePhrase.pauseMS(text, requestMode: self?.requestMode == true, full: self?.expectsRequest == true)))
                    if !Task.isCancelled { self?.wake(g) }
                }
            }
        }
        guard ended else { return }
        if named, stopMode {   // the recognizer stopped on a pause: keep recording until "stop"
            if !awaitingRequest { awaitingRequest = true }
            listen(); return
        }
        if named { wake(g); return }
        generation += 1
        let next = generation
        Task { [weak self] in   // silence ends a request; the gap stops a failing one from spinning
            try? await Task.sleep(for: .milliseconds(400))
            if self?.generation == next { self?.listen() }
        }
    }

    /// macOS only runs speech recognition while Dictation is on. Say so, then
    /// check again every few seconds so it starts as soon as it is turned on.
    private func dictationOff(_ g: Int) {
        guard g == generation, listening else { return }
        stop()
        problem = "“Jarvis” needs Dictation: turn it on in System Settings › Keyboard › Dictation."
        WakeLog.write("Dictation is off in System Settings; checking again in 5 s")
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            await self.start(keepProblem: true)
        }
    }

    private func restartAfterMute(_ g: Int) async {
        guard g == generation else { return }
        stop(); await start()
    }

    /// "Stop" was said: send what came before it, or, if nothing did, drop it and listen for the name again.
    private func finish(_ text: String, _ g: Int) {
        guard g == generation, listening else { return }
        requestCap?.cancel(); requestCap = nil
        if text.isEmpty {
            WakeLog.write("request cancelled")
            carried = ""; requestMode = false; awaitingRequest = false; heardLive = ""; pause?.cancel()
            named = false; listen(); return
        }
        wake(g, text: text)
    }

    private func wake(_ g: Int, text: String? = nil) {
        guard g == generation, listening else { return }
        let rest = text ?? (requestMode ? transcript : (WakePhrase.match(transcript) ?? ""))
        heardLive = rest
        carried = ""; requestCap?.cancel(); requestCap = nil
        requestMode = false; requestTimeout?.cancel(); awaitingRequest = false
        clearHeard = Task { [weak self] in try? await Task.sleep(for: .seconds(2.5)); if !Task.isCancelled { self?.heardLive = "" } }
        // From just before the name: earlier room noise would blur the voiceprint.
        let audio = mic.recent(seconds: min(8, Date().timeIntervalSince(namedAt) + 2))
        stop()
        if let check = voiceCheck {
            let r = check(audio)
            WakeLog.write("voice check: \(r.owner ? "it's you" : "not you") (score \(r.score.map { String(format: "%.2f", $0) } ?? "none"))")
            guard r.owner else {
                onStranger()
                Task { [weak self] in try? await Task.sleep(for: .milliseconds(600)); await self?.start() }
                return
            }
        }
        onWake(rest)
    }

    // Callbacks arrive on background threads, so they are made outside the main actor.
    private nonisolated static func askSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
    }
    private nonisolated static func recognise(_ rec: SFSpeechRecognizer, _ r: SFSpeechAudioBufferRecognitionRequest,
                                              _ done: @escaping @Sendable (String?, Bool, String?) -> Void) -> SFSpeechRecognitionTask {
        rec.recognitionTask(with: r) { res, err in
            done(res?.bestTranscription.formattedString, err != nil || res?.isFinal == true, err.map { "\($0.localizedDescription) [\(($0 as NSError).domain) \(($0 as NSError).code)]" })
        }
    }

    #if MIDAIR_TEST
    func feed(_ b: AVAudioPCMBuffer) { mic.append(b) }
    var micBuffers: Int { mic.count }
    var micName: String { mic.name }
    #endif
}

/// Prefers the built-in microphone: holding a Bluetooth headset's mic open would drop music to call quality.
private final class WakeMic: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "midair.wake")
    private var session: AVCaptureSession?
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private(set) var count = 0
    private var skipped = 0
    private var good = 0
    private(set) var name = ""
    /// Devices that only gave unusable audio, skipped from now on.
    private var bad: Set<String> = []

    func target(_ r: SFSpeechAudioBufferRecognitionRequest?) {
        let old = lock.withLock { () -> SFSpeechAudioBufferRecognitionRequest? in defer { request = r }; return request }
        old?.endAudio()
    }
    func append(_ b: AVAudioPCMBuffer) { lock.withLock { request }?.append(b) }

    /// The last few seconds of mic audio at 16 kHz, for telling who spoke.
    private var ring: [Float] = []
    private let ringMax = 8 * 16_000
    func recent(seconds: Double) -> [Float] {
        lock.withLock { Array(ring.suffix(Int(seconds * 16_000))) }
    }
    private func keep(_ b: CMSampleBuffer, _ d: AudioStreamBasicDescription) {
        guard let r = MicSamples.mono16k(b) else { return }
        lock.withLock {
            ring.append(contentsOf: r)
            if ring.count > ringMax + 16_000 { ring.removeFirst(ring.count - ringMax) }
        }
    }

    func start() async -> Bool {
        await withCheckedContinuation { c in queue.async { c.resume(returning: self.open()) } }
    }

    /// The Mac's default microphone's id, from Core Audio.
    static func defaultInputUID() -> String? {
        var dev = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return nil }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        addr.mSelector = kAudioDevicePropertyDeviceUID
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    /// Best first: the built-in mic, then the default mic. Never speakers (they can show up as an
    /// input while echo cancelling is on) and never a device that already failed.
    static func ranked(_ all: [AVCaptureDevice], defaultUID: String?, bad: Set<String>) -> [AVCaptureDevice] {
        let usable = all.filter { !bad.contains($0.uniqueID) && !$0.localizedName.localizedCaseInsensitiveContains("speaker") }
        func score(_ d: AVCaptureDevice) -> Int {
            let builtIn = d.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn)
            let isDefault = d.uniqueID == defaultUID
            let micName = d.localizedName.localizedCaseInsensitiveContains("microphone")
            return (builtIn && micName ? 4 : 0) + (builtIn ? 2 : 0) + (isDefault ? 1 : 0)
        }
        return usable.sorted { score($0) > score($1) }
    }

    /// Runs on `queue`.
    private func open() -> Bool {
        session?.stopRunning(); session = nil
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        for dev in Self.ranked(all, defaultUID: Self.defaultInputUID(), bad: bad) {
            let s = AVCaptureSession(), out = AVCaptureAudioDataOutput()
            guard let input = try? AVCaptureDeviceInput(device: dev), s.canAddInput(input), s.canAddOutput(out) else { continue }
            s.addInput(input); s.addOutput(out)
            // Ask for plain 16 kHz 16-bit mono: what speech recognition expects, whatever the mic's own layout.
            out.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                                 AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
                                 AVLinearPCMIsBigEndianKey: false]
            out.setSampleBufferDelegate(self, queue: queue)
            s.startRunning()
            guard s.isRunning else { continue }
            session = s; name = dev.localizedName; good = 0; skipped = 0
            WakeLog.write("listening on \(dev.localizedName)")
            return true
        }
        return false
    }
    func stop() { queue.async { self.session?.stopRunning(); self.session = nil } }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        count += 1
        if count == 1, let f = CMSampleBufferGetFormatDescription(b), let d = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
            WakeLog.write("mic audio: \(d.mSampleRate) Hz, \(d.mChannelsPerFrame) ch, \(d.mBitsPerChannel) bit, flags \(d.mFormatFlags), \(CMSampleBufferGetNumSamples(b)) frames over \(CMSampleBufferGetDuration(b).seconds) s, \(d.mBytesPerFrame) bytes/frame")
        }
        if count % 50_000 == 0 { WakeLog.write("mic still flowing (\(count) buffers)") }
        // Speech crashes on a buffer it cannot make a format for (seen when the mic changes), so check first.
        guard CMSampleBufferIsValid(b), CMSampleBufferDataIsReady(b), CMSampleBufferGetNumSamples(b) > 0,
              let f = CMSampleBufferGetFormatDescription(b),
              var d = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee,
              d.mSampleRate > 0, d.mChannelsPerFrame > 0, d.mBitsPerChannel > 0,
              AVAudioFormat(streamDescription: &d) != nil else {
            skipped += 1
            if skipped == 1 || skipped % 100 == 0 { WakeLog.write("skipped \(skipped) unusable mic buffer(s)") }
            // A few seconds of nothing usable: this isn't a real mic. Try the next one.
            if good == 0, skipped >= 200, let dev = (session?.inputs.first as? AVCaptureDeviceInput)?.device {
                bad.insert(dev.uniqueID)
                WakeLog.write("\(dev.localizedName) gives no usable audio; switching")
                _ = open()
            }
            return
        }
        good += 1
        keep(b, d)
        lock.withLock { request }?.appendAudioSampleBuffer(b)
    }
}
