import AVFoundation

/// Freefall's own sounds, made in code: a soft two-note rise when it wakes, a fall when a conversation ends.
@MainActor enum Chime {
    private static var players: [AVAudioPlayer] = []

    static func wake() { play(notes: [(659.25, 0.0), (987.77, 0.09)], length: 0.5) }   // E5 then B5
    static func done() { play(notes: [(987.77, 0.0), (659.25, 0.09)], length: 0.45) }

    private static func play(notes: [(freq: Double, at: Double)], length: Double) {
        let rate = 44_100.0, n = Int(rate * length)
        var pcm = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / rate
            var v = 0.0
            for note in notes where t >= note.at {
                let u = t - note.at
                let env = min(1, u / 0.008) * exp(-u * 7)            // quick attack, gentle ring
                v += env * (sin(2 * .pi * note.freq * u) + 0.3 * sin(4 * .pi * note.freq * u) + 0.1 * sin(6 * .pi * note.freq * u))
            }
            pcm[i] = Int16(max(-1, min(1, v * 0.28)) * 32767)
        }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + n * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(44_100); u32(88_200); u16(2); u16(16); d.append(contentsOf: Array("data".utf8)); u32(UInt32(n * 2))
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        guard let p = try? AVAudioPlayer(data: d) else { return }
        players.removeAll { !$0.isPlaying }
        players.append(p)
        p.play()
    }
}
