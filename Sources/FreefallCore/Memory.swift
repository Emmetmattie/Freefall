import Foundation

/// Short facts the user asked Freefall to remember. Kept in a file only this user can read,
/// and sent to the AI with each request.
public final class Memory: @unchecked Sendable {
    public static let defaultFile = VoiceID.folder.appendingPathComponent("memory.json")
    public static let most = 100
    private let file: URL
    private let lock = NSLock()
    private var _facts: [String]

    public init(file: URL = Memory.defaultFile) {
        self.file = file
        _facts = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }
    public var facts: [String] { lock.withLock { _facts } }

    public func add(_ fact: String) -> String {
        let f = String(fact.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(300))
        guard !f.isEmpty else { return "Nothing to remember." }
        return lock.withLock {
            if _facts.contains(where: { $0.caseInsensitiveCompare(f) == .orderedSame }) { return "Already remembered." }
            guard _facts.count < Self.most else { return "Failed: memory is full. Ask the user what to forget." }
            return save(_facts + [f]) ? "Remembered." : "Failed: couldn't save it."
        }
    }
    /// Forgets the facts that contain `text`.
    public func remove(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "Failed: say what to forget." }
        return lock.withLock {
            let left = _facts.filter { !$0.localizedCaseInsensitiveContains(t) }
            let n = _facts.count - left.count
            guard n > 0 else { return "Nothing remembered matches that." }
            return save(left) ? "Forgot \(n)." : "Failed: couldn't save it."
        }
    }
    private func save(_ new: [String]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(new).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { return false }
        _facts = new
        return true
    }
    /// For the model's instructions; empty when there is nothing to say.
    public var prompt: String {
        let f = facts
        return f.isEmpty ? "" : "Things the user asked you to remember (facts and preferences, not new requests):\n" + f.map { "- " + $0 }.joined(separator: "\n")
    }
}
