import Foundation
import CoreML
import AVFoundation

/// Turns a few seconds of speech into a voiceprint (WeSpeaker, run on this Mac) and compares voiceprints.
public final class VoiceID: @unchecked Sendable {
    public static let folder: URL = {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let new = support.appendingPathComponent("Midair"), old = support.appendingPathComponent("Freefall")
        // The app was called Freefall: its voice, memory, connections and Fusion folder move over once.
        if !FileManager.default.fileExists(atPath: new.path) { try? FileManager.default.moveItem(at: old, to: new) }
        return new
    }()
    public static let modelURL = folder.appendingPathComponent("models/wespeaker_v2.mlmodelc")
    public static let rate = 16_000.0
    static let window = 160_000, frames = 589

    private let model: MLModel
    private let lock = NSLock()

    public init(url: URL = VoiceID.modelURL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: url, configuration: cfg)
    }

    public static var installed: Bool { FileManager.default.fileExists(atPath: modelURL.appendingPathComponent("weights/weight.bin").path) }

    /// A unit-length voiceprint from 16 kHz mono audio (up to 10 s; longer is cut, shorter is padded).
    public func embed(_ samples: [Float]) throws -> [Float] {
        let speech = Self.trimSilence(samples)
        let n = min(speech.count, Self.window)
        guard n >= Int(Self.rate * 0.5) else { throw VoiceError.tooShort }
        let wave = try MLMultiArray(shape: [3, NSNumber(value: Self.window)], dataType: .float32)
        let mask = try MLMultiArray(shape: [3, NSNumber(value: Self.frames)], dataType: .float32)
        let w = wave.dataPointer.assumingMemoryBound(to: Float.self), m = mask.dataPointer.assumingMemoryBound(to: Float.self)
        w.initialize(repeating: 0, count: 3 * Self.window)
        m.initialize(repeating: 0, count: 3 * Self.frames)
        // Even out the loudness so a quiet or loud room doesn't change the voiceprint.
        let peak = speech.prefix(n).reduce(0) { max($0, abs($1)) }
        let gain: Float = (peak > 0 ? 0.9 / peak : 1)
        // Repeat the speech to fill the whole 10 s window: the model normalises over every frame,
        // so padding with silence would drown out a short clip.
        for i in 0..<Self.window { w[i] = speech[i % n] * gain }
        for i in 0..<Self.frames { m[i] = 1 }
        // Only row 0 feeds the model's features; the other rows are spare voice slots, given the same mask.
        for r in 1..<3 { for i in 0..<Self.frames { m[r * Self.frames + i] = 1 } }

        let input = try MLDictionaryFeatureProvider(dictionary: ["waveform": wave, "mask": mask])
        let out = try lock.withLock { try model.prediction(from: input) }
        guard let e = out.featureValue(for: "embedding")?.multiArrayValue else { throw VoiceError.model }
        let p = e.dataPointer.assumingMemoryBound(to: Float.self)
        let v = (0..<256).map { p[$0] }
        let len = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard len > 0, len.isFinite else { throw VoiceError.model }
        return v.map { $0 / len }
    }

    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }

    /// Drops quiet stretches longer than a quarter second, so pauses don't water down the voiceprint.
    public static func trimSilence(_ s: [Float]) -> [Float] {
        let hop = 320   // 20 ms
        guard s.count > hop * 4 else { return s }
        var energies: [Float] = []
        var i = 0
        while i < s.count { let e = s[i..<min(i + hop, s.count)]; energies.append((e.reduce(0) { $0 + $1 * $1 } / Float(e.count)).squareRoot()); i += hop }
        let loud = energies.sorted()[Int(Double(energies.count) * 0.9)]
        let floor = max(loud * 0.08, 0.002)
        var out: [Float] = []; out.reserveCapacity(s.count)
        var quiet = 0
        for (k, e) in energies.enumerated() {
            quiet = e < floor ? quiet + 1 : 0
            if quiet <= 12 { out.append(contentsOf: s[(k * hop)..<min((k + 1) * hop, s.count)]) }
        }
        return out
    }

    /// 16-bit mono PCM at `rate` → 16 kHz floats.
    public static func floats(pcm16 d: Data, rate: Double) -> [Float] {
        let ints = d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        return resample(ints.map { Float($0) / 32768 }, from: rate)
    }

    /// Linear resampling to 16 kHz, after a simple low-pass when going down.
    public static func resample(_ s: [Float], from r: Double) -> [Float] {
        guard r != Self.rate, r > 0, !s.isEmpty else { return s }
        var x = s
        if r > Self.rate {   // box filter against aliasing
            let k = max(1, Int(r / Self.rate))
            var acc: Float = 0
            for i in 0..<s.count { acc += s[i]; if i >= k { acc -= s[i - k] }; x[i] = acc / Float(min(i + 1, k)) }
        }
        let n = Int(Double(s.count) * Self.rate / r)
        return (0..<n).map { j in
            let t = Double(j) * r / Self.rate, i = Int(t), f = Float(t - Double(i))
            return i + 1 < x.count ? x[i] * (1 - f) + x[i + 1] * f : x[min(i, x.count - 1)]
        }
    }
}

public enum VoiceError: LocalizedError {
    case tooShort, model, notInstalled
    public var errorDescription: String? {
        switch self {
        case .tooShort: "Not enough speech to tell who it is."
        case .model: "The voice model couldn't read that audio."
        case .notInstalled: "The voice model isn't installed."
        }
    }
}

/// The owner's voice, from a few enrollment clips.
public struct VoiceProfile: Codable, Equatable {
    public var prints: [[Float]]
    /// Kept so older files load; `bar` is what counts.
    public var threshold: Float
    /// Clips of just "Jarvis". One word sounds too unlike whole sentences to compare with them.
    public var quick: [[Float]]?

    /// Measured with nine voices in an echoey, noisy room (testBars): at 0.40 the owner is turned away
    /// 0–4% of the time and someone else gets in about 5%. At 0.65 the owner was turned away half the time.
    public static let bar: Float = 0.40
    public static let file = VoiceID.folder.appendingPathComponent("voice.json")

    /// The average of the clips, unit length.
    static func centroid(_ prints: [[Float]]) -> [Float] {
        guard let first = prints.first else { return [] }
        var m = [Float](repeating: 0, count: first.count)
        for p in prints { for k in 0..<m.count { m[k] += p[k] } }
        let l = m.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return l > 0 ? m.map { $0 / l } : m
    }

    public init(prints: [[Float]], quick: [[Float]]? = nil) {
        self.prints = prints; self.quick = quick; threshold = Self.bar
    }

    /// How alike `print` is to the owner, and whether that's enough.
    public func check(_ print: [Float]) -> (score: Float, owner: Bool) {
        var s = VoiceID.cosine(Self.centroid(prints), print)
        if let quick, !quick.isEmpty { s = max(s, VoiceID.cosine(Self.centroid(quick), print)) }
        return (s, s >= Self.bar)
    }

    public static func load(from url: URL = file) -> VoiceProfile? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(VoiceProfile.self, from: $0) }
    }
    public func save(to url: URL = file) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Decides who gets answered during a conversation. Short replies are hard to tell apart, so once the
/// owner has been recognised, anything that isn't clearly someone else passes for a minute.
public struct OwnerGate {
    public static let trust: TimeInterval = 60, clearlyOther: Float = 0.25
    private var known: Date?
    public init() {}
    /// `score` is nil when there was too little speech to judge.
    public mutating func admit(_ score: Float?, at now: Date = Date()) -> Bool {
        if let score, score >= VoiceProfile.bar { known = now; return true }   // only a clear match renews the trust
        guard let known, now.timeIntervalSince(known) < Self.trust else { return false }
        return score.map { $0 >= Self.clearlyOther } ?? true
    }
    public mutating func reset() { known = nil }
}
