import Foundation

public enum WakePhrase {
    /// What follows the first "Jarvis" in a transcript, or nil if it was not said.
    public static func match(_ transcript: String) -> String? {
        guard let r = transcript.range(of: #"\b(jarvis|jervis)\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return transcript[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
}
