import AVFoundation
import MidairCore

/// One microphone and speaker session that stays up for the whole conversation.
/// Uses macOS echo cancellation, so the user can talk over the reply.
final class LiveAudio: LiveSpeaker {
    static let rate = 24000.0
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(standardFormatWithSampleRate: LiveAudio.rate, channels: 1)!
    private var echoCancelled = true
    /// With headphones on there's no echo to cancel, so the chat listens on the same mic that hears
    /// "Jarvis". AirPods' own mic often heard nothing, and using it drops their sound to call quality.
    private var ownMic: ChatMic?
    var micKind: String { ownMic == nil ? "default mic" : "the Jarvis mic" }
    private var observer: NSObjectProtocol?
    private var running = false
    private var onMic: (@Sendable (Data) -> Void)?
    private var restart: DispatchWorkItem?

    #if MIDAIR_TEST
    var echoError = "none"
    var stats: [(UInt64, Int64, Int, Double, Int)] = []
    var summary: String {
        guard let a = stats.first, let b = stats.last, stats.count > 1 else { return "no buffers" }
        let wall = AVAudioTime.seconds(forHostTime: b.0 - a.0)
        return "echo cancel \(echoCancelled) (error: \(echoError)), \(stats.count) buffers of \(a.2) frames, \(a.3) Hz x\(a.4) ch, \(String(format: "%.2f", wall)) s wall, \(stats.dropLast().reduce(0) { $0 + $1.2 }) frames delivered, sample clock moved \(b.1 - a.1)"
    }
    #endif

    private let lock = NSLock()
    private var item = ""
    private var playedSamples = 0
    private var queued = 0
    private var generation = 0
    private var level: Float = 0

    /// How loud the reply playing right now is (RMS), for the buddy's mouth.
    var outputLevel: Float { lock.withLock { queued > 0 ? level : 0 } }
    var isSpeaking: Bool { isPlaying }
    private var micRMS: Float = 0
    /// How loud the user is right now (RMS).
    var inputLevel: Float { ownMic?.level ?? lock.withLock { micRMS } }

    func start(_ onMic: @escaping @Sendable (Data) -> Void) throws {
        self.onMic = onMic
        running = true
        do { try open(echo: true) }
        catch {
            #if MIDAIR_TEST
            echoError = "\(error) | in \(engine.inputNode.outputFormat(forBus: 0)) | out \(engine.outputNode.inputFormat(forBus: 0)) hw \(engine.outputNode.outputFormat(forBus: 0))"
            #endif
            close()
            do { try open(echo: false) } catch { stop(); throw error }
        }
    }

    func stop() {
        running = false
        restart?.cancel()
        close()
        onMic = nil
    }

    private func open(echo: Bool) throws {
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        echoCancelled = echo
        if ChatMic.headphones() {
            let mic = ChatMic(onMic ?? { _ in })
            if mic.start() {
                ownMic = mic; echoCancelled = true
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: playFormat)
                meterOutput()
                try run()
                return
            }
        }
        let input = engine.inputNode
        if echo {
            try input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        engine.attach(player)
        if echo {
            // Voice processing needs the speaker side at the microphone's rate; the default is 44.1 kHz.
            let rate = input.outputFormat(forBus: 0).sampleRate
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: AVAudioFormat(standardFormatWithSampleRate: rate > 0 ? rate : 48000, channels: 2))
        }
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
        meterOutput()

        let f = input.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: f.sampleRate, channels: 1),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.rate, channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: mono, to: pcm) else {
            throw APIError(status: 0, message: "No usable microphone was found.")
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: f) { [weak self] buf, when in
            guard let self, let onMic = self.onMic else { return }
            if let d = buf.floatChannelData, buf.frameLength > 0 {
                let n = Int(buf.frameLength), st = buf.stride
                var sum: Float = 0
                for i in 0..<n { let v = d[0][i * st]; sum += v * v }
                let rms = (sum / Float(n)).squareRoot()
                self.lock.withLock { self.micRMS = rms }
            }
            // Without echo cancellation, stay deaf while speaking.
            if !self.echoCancelled, self.isPlaying { return }
            #if MIDAIR_TEST
            self.stats.append((when.hostTime, when.sampleTime, Int(buf.frameLength), buf.format.sampleRate, Int(buf.format.channelCount)))
            #endif
            if let d = Self.convert(buf, mono, pcm, conv) { onMic(d) }
        }
        try run()
    }

    private func meterOutput() {
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in
            guard let self, let d = buf.floatChannelData, buf.frameLength > 0 else { return }
            let n = Int(buf.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += d[0][i] * d[0][i] }
            let rms = (sum / Float(n)).squareRoot()
            self.lock.withLock { self.level = rms }
        }
    }

    private func run() throws {
        engine.prepare()
        try engine.start()
        player.play()

        // Headphones plugged in, default device changed, and so on.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.scheduleRestart()
        }
    }

    private func scheduleRestart() {
        restart?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.running, !self.engine.isRunning else { return }
            let echo = self.echoCancelled
            self.close()
            do { try self.open(echo: echo) } catch { self.close(); try? self.open(echo: false) }
        }
        restart = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    private func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        _ = interrupt()
        engine.stop()
        if let m = ownMic { m.stop(); ownMic = nil } else { engine.inputNode.removeTap(onBus: 0) }
        engine.mainMixerNode.removeTap(onBus: 0)
    }

    private static func convert(_ buf: AVAudioPCMBuffer, _ mono: AVAudioFormat, _ pcm: AVAudioFormat, _ conv: AVAudioConverter) -> Data? {
        // Voice processing can report several channels; the first is the cleaned-up voice.
        guard let src = buf.floatChannelData, buf.frameLength > 0,
              let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buf.frameLength) else { return nil }
        one.frameLength = buf.frameLength
        let stride = buf.stride
        for i in 0..<Int(buf.frameLength) { one.floatChannelData![0][i] = src[0][i * stride] }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * pcm.sampleRate / mono.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: cap) else { return nil }
        var given = false
        conv.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData
            return one
        }
        guard out.frameLength > 0 else { return nil }
        return Data(bytes: out.int16ChannelData![0], count: Int(out.frameLength) * 2)
    }

    private var isPlaying: Bool { lock.withLock { queued > 0 } }

    func play(_ pcm: Data, item: String) {
        let n = pcm.count / 2
        guard engine.isRunning, n > 0, let b = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(n)) else { return }
        b.frameLength = AVAudioFrameCount(n)
        pcm.withUnsafeBytes { raw in
            for i in 0..<n { b.floatChannelData![0][i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768 }
        }
        let g = lock.withLock { () -> Int in
            if self.item != item { self.item = item; playedSamples = 0 }
            queued += 1
            return generation
        }
        player.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock {
                guard g == self.generation else { return }
                self.queued -= 1
                if self.item == item { self.playedSamples += n }
            }
        }
    }

    func interrupt() -> (item: String, ms: Int)? {
        let cut = lock.withLock { () -> (String, Int)? in
            let r = queued > 0 ? (item, Int(Double(playedSamples) / Self.rate * 1000)) : nil
            generation += 1; queued = 0; playedSamples = 0; item = ""
            return r
        }
        if cut != nil, engine.isRunning { player.stop(); player.play() }
        return cut.map { (item: $0.0, ms: $0.1) }
    }
}

/// The microphone that hears "Jarvis" (the Mac's own, when it has one), as 24 kHz audio for the voice chat.
final class ChatMic: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession(), queue = DispatchQueue(label: "midair.chatmic")
    private let heard: @Sendable (Data) -> Void
    private let lock = NSLock()
    private var rms: Float = 0
    var level: Float { lock.withLock { rms } }
    private static let rate = 24000.0
    init(_ heard: @escaping @Sendable (Data) -> Void) { self.heard = heard }

    func start() -> Bool {
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        for dev in WakeMic.ranked(all, defaultUID: WakeMic.defaultInputUID(), bad: []) {
            let out = AVCaptureAudioDataOutput()
            guard let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input), session.canAddOutput(out) else { continue }
            session.addInput(input); session.addOutput(out)
            out.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1,
                                 AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
            out.setSampleBufferDelegate(self, queue: queue)
            session.startRunning()
            if session.isRunning { return true }
            session.removeInput(input); session.removeOutput(out)
        }
        return false
    }
    func stop() { queue.async { [session] in session.stopRunning() } }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(b), let f = CMSampleBufferGetFormatDescription(b),
              let d = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee,
              d.mBitsPerChannel == 16, d.mChannelsPerFrame == 1, d.mSampleRate == Self.rate else { return }
        let n = CMBlockBufferGetDataLength(block)
        guard n > 1 else { return }
        var data = Data(count: n)
        guard data.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }) == noErr else { return }
        let sum = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).reduce(Float(0)) { $0 + pow(Float($1) / 32768, 2) } }
        lock.withLock { rms = (sum / Float(n / 2)).squareRoot() }
        heard(data)
    }

    /// Sound is going to headphones: Bluetooth, or the Mac's own headphone jack.
    static func headphones() -> Bool {
        func get(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32? {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var v = UInt32(0), size = UInt32(4)
            return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
        }
        guard let out = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal) else { return false }
        let how = get(out, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
        if how == kAudioDeviceTransportTypeBluetooth || how == kAudioDeviceTransportTypeBluetoothLE { return true }
        return get(out, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput) == 0x6864_706E   // 'hdpn'
    }
}
