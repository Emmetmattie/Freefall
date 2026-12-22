import Foundation

public enum WakePhrase {
    /// What follows the first "Jarvis" in a transcript, or nil if it was not said.
    public static func match(_ transcript: String) -> String? {
        guard let r = transcript.range(of: #"\b(jarvis|jervis)\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return transcript[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
    /// If what was said ends with "stop" (or "stop recording"/"stop listening"), what came before it.
    public static func beforeStop(_ text: String) -> String? {
        guard let r = text.range(of: #"\bstop( recording| listening)?[\s\p{P}]*$"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return text[..<r.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
    // Allow a longer breath after the name or an unfinished phrase.
    /// How long a silence ends what's being said. With a voice chat to follow (`full` false) the
    /// name is enough and the chat hears the rest; otherwise the whole request has to be heard here:
    /// up to 4 s for it to start, 1.5 s of quiet to end it, longer if it stops on "and", "to"…
    public static func pauseMS(_ text: String, requestMode: Bool, full: Bool = false) -> Int {
        guard requestMode || full else { return 800 }
        let words = (requestMode ? text : (match(text) ?? "")).lowercased().split { !$0.isLetter && !$0.isNumber }
        guard let last = words.last else { return 4000 }
        if ["and", "or", "to", "the", "a", "an", "with", "for", "in", "on", "then", "open", "please", "my", "of"].contains(String(last)) { return 2500 }
        return 1500
    }
}
