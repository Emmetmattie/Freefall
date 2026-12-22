import Foundation

public enum WakePhrase {
    /// What follows the first "Jarvis" in a transcript, or nil if it was not said.
    public static func match(_ transcript: String) -> String? {
        guard let r = transcript.range(of: #"\b(jarvis|jervis)\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return transcript[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
    // Allow a longer breath after the name or an unfinished phrase.
    public static func pauseMS(_ text: String, requestMode: Bool) -> Int {
        let words = (match(text) ?? text).lowercased().split { !$0.isLetter && !$0.isNumber }
        guard let last = words.last, !["and", "or", "to", "the", "a", "with", "for", "in", "then", "open", "please"].contains(String(last)) else { return 1200 }
        return requestMode ? 750 : 550
    }
}
