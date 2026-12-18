import Foundation
import CryptoKit

/// Fetches the voice-recognition model (7.9 MB) when the user asks for it. The version is pinned and
/// every file must match its checksum, so a changed or tampered download is refused.
public struct VoiceModelInstaller {
    public static let source = "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/f63da86d605ea621f324c0df390b5ca7da2e3cf1/wespeaker_v2.mlmodelc/"
    public static let files: [(path: String, sha256: String)] = [
        ("metadata.json", "ddc4858b4051254098015cd0b97080149839d697faf7b036f933190e70b26758"),
        ("model.mil", "2850f775d6ba659f01f616fed77ce6a45a25de3eb7e4bf3a4b07b658be4e13dd"),
        ("coremldata.bin", "6feb2472a71fa9d8a84020c85206138a4f6261c565c9884bf518d59dd5838da7"),
        ("weights/weight.bin", "34004f6798d35cad7071e2fdc67e63faaa782f53697e1cb49bcb452cf81ae151"),
        ("analytics/coremldata.bin", "d2b1fcde6121aea3ff0e14c1dc50d09dacb0314a2e89156353c31804230a422f"),
    ]
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    public func install(to target: URL = VoiceID.modelURL) async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("freefall-voice-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        for f in Self.files {
            let (d, resp) = try await session.data(from: URL(string: Self.source + f.path)!)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw SliceError("Couldn't download the voice model. Check your internet and try again.") }
            guard Self.hash(d) == f.sha256 else { throw SliceError("The voice model didn't match its checksum, so it was thrown away.") }
            let u = temp.appendingPathComponent(f.path)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try d.write(to: u)
        }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: temp, to: target)
    }
}
