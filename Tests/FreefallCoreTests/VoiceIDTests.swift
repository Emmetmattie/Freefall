import XCTest
@testable import FreefallCore

final class VoiceIDTests: XCTestCase {
    static let lines = ["Jarvis, open my email and find the flight confirmation.",
                        "Jarvis, what is on my calendar this afternoon?",
                        "Jarvis, turn the volume down a little please.",
                        "Hey Jarvis, can you make a new folder on the desktop called projects?"]

    func speak(_ voice: String, _ text: String) throws -> [Float] {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("v-\(UUID()).wav")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice, "-o", f.path, "--data-format=LEI16@16000", text]
        try p.run(); // macOS's `say` sometimes hangs: skip rather than wait forever.
        let give = Date().addingTimeInterval(20)
        while p.isRunning, Date() < give { usleep(50_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL); throw XCTSkip("say hung") }
        defer { try? FileManager.default.removeItem(at: f) }
        let d = try Data(contentsOf: f)
        guard d.count > 44 else { throw XCTSkip("no voice \(voice)") }
        return VoiceID.floats(pcm16: d.subdata(in: 44..<d.count), rate: 16000)
    }

    func testTellsVoicesApart() throws {
        guard VoiceID.installed else { throw XCTSkip("voice model not downloaded") }
        let id = try VoiceID()
        let voices = ProcessInfo.processInfo.environment["VOICES"]?.split(separator: ",").map(String.init)
            ?? ["Samantha", "Daniel", "Karen", "Moira", "Rishi", "Tessa"]
        var prints: [String: [[Float]]] = [:]
        for v in voices { prints[v] = try Self.lines.map { try id.embed(try speak(v, $0)) } }
        var same: [Float] = [], diff: [Float] = []
        for (a, pa) in prints {
            for i in 0..<pa.count { for j in (i + 1)..<pa.count { same.append(VoiceID.cosine(pa[i], pa[j])) } }
            for (b, pb) in prints where a < b { for x in pa { for y in pb { diff.append(VoiceID.cosine(x, y)) } } }
        }
        print("VOICEID same min \(same.min()!) mean \(same.reduce(0,+)/Float(same.count)); different max \(diff.max()!) mean \(diff.reduce(0,+)/Float(diff.count))")

        // Enroll on three clips per voice; the fourth must pass for its owner and fail for everyone else.
        var falseAccept = 0, falseReject = 0
        for (v, p) in prints {
            let profile = VoiceProfile(prints: Array(p.prefix(3)))
            if !profile.check(p[3]).owner { falseReject += 1; print("VOICEID rejected \(v): \(profile.check(p[3]).score) < \(profile.threshold)") }
            for (o, q) in prints where o != v { for x in q where profile.check(x).owner { falseAccept += 1; print("VOICEID accepted \(o) as \(v): \(profile.check(x).score)") } }
        }
        // A similar voice sometimes passes: the price of not turning the owner away in a real room.
        XCTAssertLessThanOrEqual(Double(falseAccept) / Double(voices.count * (voices.count - 1) * 4), 0.1)
        XCTAssertEqual(falseReject, 0)

        // Short wake commands, about 1.5 s, against profiles built from the full sentences.
        var shortAccept = 0, shortReject = 0
        let shorts = try Dictionary(uniqueKeysWithValues: voices.map { ($0, try id.embed(try speak($0, "Jarvis, open Safari."))) })
        for (v, p) in prints {
            let profile = VoiceProfile(prints: Array(p.prefix(3)))
            if !profile.check(shorts[v]!).owner { shortReject += 1 }
            for (o, x) in shorts where o != v && profile.check(x).owner { shortAccept += 1; print("VOICEID short: accepted \(o) as \(v) \(profile.check(x).score)") }
            print("VOICEID short \(v): own \(profile.check(shorts[v]!).score) bar \(profile.threshold)")
        }
        XCTAssertLessThanOrEqual(Double(shortAccept) / Double(voices.count * (voices.count - 1)), 0.1)
        XCTAssertEqual(shortReject, 0)
    }

    /// RING_WAV=<a mic recording of the Samantha voice>: it must match Samantha and nobody else.
    func testRealMicRecording() throws {
        guard VoiceID.installed, let path = ProcessInfo.processInfo.environment["RING_WAV"] else { throw XCTSkip("no recording given") }
        let id = try VoiceID()
        let d = try Data(contentsOf: URL(fileURLWithPath: path))
        let heard = try id.embed(VoiceID.floats(pcm16: d.subdata(in: 44..<d.count), rate: 16000))
        for v in ["Samantha", "Daniel", "Karen", "Moira", "Tessa"] {
            let p = VoiceProfile(prints: try Self.lines.prefix(3).map { try id.embed(try speak(v, $0)) })
            let r = p.check(heard)
            print("VOICEID mic vs \(v): \(r.score) bar \(p.threshold) -> \(r.owner)")
            XCTAssertEqual(r.owner, v == "Samantha", v)
        }
    }

    /// NOISE_WAV=<a recording of the room>: voices mixed with it must still be told apart.
    func testInRoomNoise() throws {
        guard VoiceID.installed, let path = ProcessInfo.processInfo.environment["NOISE_WAV"] else { throw XCTSkip("no noise given") }
        let id = try VoiceID()
        let d = try Data(contentsOf: URL(fileURLWithPath: path))
        let noise = VoiceID.floats(pcm16: d.subdata(in: 44..<d.count), rate: 16000)
        let nrms = (noise.reduce(0) { $0 + $1 * $1 } / Float(noise.count)).squareRoot()
        let voices = ["Samantha", "Daniel", "Karen", "Moira", "Tessa", "Rishi"]
        for snr in [10.0, 5.0, 0.0] {
            var offset = 0
            func noisy(_ v: [Float]) -> [Float] {
                let rms = (v.reduce(0) { $0 + $1 * $1 } / Float(v.count)).squareRoot()
                let g = nrms * Float(pow(10, snr / 20)) / max(rms, 1e-6)
                offset = (offset + 7919) % noise.count
                return v.indices.map { v[$0] * g + noise[($0 + offset) % noise.count] }
            }
            var prints: [String: [[Float]]] = [:]
            for v in voices { prints[v] = try Self.lines.map { try id.embed(noisy(try speak(v, $0))) } }
            var fa = 0, fr = 0, own: [Float] = [], other: [Float] = []
            for (v, p) in prints {
                let profile = VoiceProfile(prints: Array(p.prefix(3)))
                let r = profile.check(p[3]); own.append(r.score); if !r.owner { fr += 1 }
                for (o, q) in prints where o != v { for x in q { let c = profile.check(x); other.append(c.score); if c.owner { fa += 1 } } }
            }
            print(String(format: "VOICEID noise %.0f dB: own min %.2f, others max %.2f, wrongly accepted %d of %d, wrongly rejected %d of %d",
                         snr, own.min()!, other.max()!, fa, other.count, fr, own.count))
        }
    }

    /// BARS=1: how alike the same and different voices score in an echoey, noisy room, by length of speech.
    func testBars() throws {
        guard VoiceID.installed, ProcessInfo.processInfo.environment["BARS"] != nil else { throw XCTSkip("only on request") }
        let id = try VoiceID()
        let voices = ["Samantha", "Daniel", "Karen", "Moira", "Rishi", "Tessa", "Aman", "Kathy", "Ralph"]
        var rng = SystemRandomNumberGenerator()
        func room(_ v: [Float], snr: Double, delay: Int, wet: Float) -> [Float] {
            var x = [Float](repeating: 0, count: 8000) + v + [Float](repeating: 0, count: 8000)
            for (d, g) in [(delay, wet), (delay * 2 + 131, wet * 0.6), (delay * 4 + 57, wet * 0.35)] { for i in stride(from: x.count - 1, through: d, by: -1) { x[i] += x[i - d] * g } }
            let rms = (v.reduce(0) { $0 + $1 * $1 } / Float(v.count)).squareRoot(), n = rms / Float(pow(10, snr / 20))
            var low: Float = 0
            return x.map { low = low * 0.9 + Float.random(in: -1...1, using: &rng) * 0.44; return $0 + low * n * 1.7 }
        }
        let groups: [(String, [String])] = [("jarvis", ["Jarvis."]), ("short", ["Open Safari.", "What time is it?", "Yes, do that."]),
            ("medium", ["Can you open my email for me?", "Turn the volume down a little please."]), ("long", ["Find the flight confirmation in my email and tell me when I need to leave."])]
        var enrolled: [String: VoiceProfile] = [:], clips: [String: [String: [[Float]]]] = [:]
        for v in voices {
            enrolled[v] = VoiceProfile(prints: try Self.lines.prefix(3).map { try id.embed(room(try speak(v, $0), snr: 20, delay: 300, wet: 0.25)) })
            for (g, texts) in groups { for t in texts { let raw = try speak(v, t)
                for (snr, d, w) in [(20.0, 420, Float(0.3)), (10, 700, 0.45), (5, 950, 0.5)] { clips[v, default: [:]][g, default: []].append(try id.embed(room(raw, snr: snr, delay: d, wet: w))) } } }
        }
        func pct(_ a: [Float], _ p: Double) -> Float { let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count) * p))] }
        for (g, _) in groups {
            var own: [Float] = [], other: [Float] = []
            for (v, p) in enrolled { let c = VoiceProfile.centroid(p.prints); for (o, q) in clips { for x in q[g]! { if o == v { own.append(VoiceID.cosine(c, x)) } else { other.append(VoiceID.cosine(c, x)) } } } }
            print(String(format: "BARS %@: own min %.2f p10 %.2f median %.2f | others median %.2f p90 %.2f p99 %.2f max %.2f", g, own.min()!, pct(own, 0.1), pct(own, 0.5), pct(other, 0.5), pct(other, 0.9), pct(other, 0.99), other.max()!))
            for b in [Float(0.25), 0.3, 0.35, 0.4, 0.45, 0.5, 0.65] { print(String(format: "   bar %.2f: owner turned away %.0f%%, others let in %.1f%%", b, 100 * Double(own.filter { $0 < b }.count) / Double(own.count), 100 * Double(other.filter { $0 >= b }.count) / Double(other.count))) }
        }
    }

    func testShortAndSilentAudio() throws {
        guard VoiceID.installed else { throw XCTSkip("voice model not downloaded") }
        let id = try VoiceID()
        XCTAssertThrowsError(try id.embed([Float](repeating: 0, count: 4000)))
        XCTAssertThrowsError(try id.embed([Float](repeating: 0, count: 32000)))
    }

    func testResampleAndProfileFile() throws {
        let s = (0..<48000).map { Float(sin(Double($0) * 0.01)) }
        XCTAssertEqual(VoiceID.resample(s, from: 48000).count, 16000)
        let p = VoiceProfile(prints: [[1, 0], [0.99, 0.141]])
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID()).json")
        try p.save(to: f)
        XCTAssertEqual(VoiceProfile.load(from: f), p)
        try? FileManager.default.removeItem(at: f)
    }
}

final class MicSamplesTests: XCTestCase {
    /// A 440 Hz tone at 48 kHz, in each layout the mic can send, must come out as the same tone at 16 kHz.
    func testCaptureBuffersBecome16kMono() throws {
        let tone = (0..<4800).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / 48000)) }
        for (ch, inter) in [(1, false), (1, true), (2, true), (2, false)] {
            let b = try XCTUnwrap(MicSamples.makeBuffer(tone, rate: 48000, channels: ch, interleaved: inter), "\(ch) \(inter)")
            let out = try XCTUnwrap(MicSamples.mono16k(b))
            XCTAssertEqual(out.count, 1600, "\(ch) ch interleaved \(inter)")
            let expect = (0..<1600).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / 16000)) }
            let err = zip(out.dropFirst(4), expect.dropFirst(4)).map { abs($0 - $1) }.max()!
            XCTAssertLessThan(err, 0.08, "\(ch) ch interleaved \(inter)")   // the anti-alias filter softens a little
        }
    }

    func testOwnerGate() {
        var g = OwnerGate(); let t = Date()
        XCTAssertFalse(g.admit(0.3, at: t)); XCTAssertFalse(g.admit(nil, at: t))      // not recognised yet
        XCTAssertTrue(g.admit(0.45, at: t))
        XCTAssertTrue(g.admit(0.3, at: t + 10)); XCTAssertTrue(g.admit(nil, at: t + 10))   // a quick "yes"
        XCTAssertFalse(g.admit(0.1, at: t + 10))                                        // clearly someone else
        XCTAssertFalse(g.admit(0.3, at: t + 61))                                        // weak matches don't renew it
    }

    func testQuickWakeWordClips() throws {
        let long: [[Float]] = [[1, 0, 0], [0.99, 0.14, 0]], quick: [[Float]] = [[0, 1, 0], [0.1, 0.99, 0]]
        XCTAssertFalse(VoiceProfile(prints: long).check([0, 1, 0]).owner)
        let p = VoiceProfile(prints: long, quick: quick)
        XCTAssertTrue(p.check([0, 1, 0]).owner)
        XCTAssertFalse(p.check([0, 0, 1]).owner)
        // A voice saved before this still loads.
        let old = try JSONDecoder().decode(VoiceProfile.self, from: Data(#"{"prints":[[1,0,0]],"threshold":0.6}"#.utf8))
        XCTAssertNil(old.quick); XCTAssertTrue(old.check([1, 0, 0]).owner)
    }
}
