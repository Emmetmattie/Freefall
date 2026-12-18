import Foundation
import SQLite3

/// A text that arrived in Messages.
public struct IncomingText: Equatable {
    public let rowID: Int64
    public let sender: String
    public let text: String
    public let date: Int64
}

/// Reads new texts from the Messages database (needs Full Disk Access) and keeps only the ones
/// from the user's own number or Apple ID.
public final class TextInbox {
    public static let defaultDB = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db").path
    private let path: String
    public private(set) var watermark: Int64 = -1
    private var recent: [String: Date] = [:]

    public init(path: String = TextInbox.defaultDB) { self.path = path }

    public enum Failure: Error, Equatable { case noAccess, missing }

    /// Opens read-only and runs `body`. Fails with .noAccess when Full Disk Access is missing.
    private func withDB<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        guard FileManager.default.fileExists(atPath: path) else { throw Failure.missing }
        var db: OpaquePointer?
        let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else {
            sqlite3_close(db); throw Failure.noAccess
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        return try body(db)
    }

    /// Starts from the newest message, so old texts are never acted on.
    public func start() throws {
        watermark = try withDB { db in
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(ROWID),0) FROM message", -1, &st, nil) == SQLITE_OK else { throw Failure.noAccess }
            defer { sqlite3_finalize(st) }
            return sqlite3_step(st) == SQLITE_ROW ? sqlite3_column_int64(st, 0) : 0
        }
    }

    /// New iMessages in conversations with `owner` since the last poll. Plain SMS is ignored: its
    /// sender number can be faked.
    public func poll(owner: String) throws -> [IncomingText] {
        if watermark < 0 { try start(); return [] }
        let sql = """
            SELECT m.ROWID, m.text, m.attributedBody, IFNULL(h.id, ''), m.date
            FROM message m LEFT JOIN handle h ON m.handle_id = h.ROWID
            WHERE m.ROWID > ? AND m.service = 'iMessage' ORDER BY m.ROWID LIMIT 200
            """
        let rows: [IncomingText] = try withDB { db in
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw Failure.noAccess }
            defer { sqlite3_finalize(st) }
            sqlite3_bind_int64(st, 1, watermark)
            var out: [IncomingText] = []
            while sqlite3_step(st) == SQLITE_ROW {
                let id = sqlite3_column_int64(st, 0)
                var text = sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
                if text.isEmpty, let blob = sqlite3_column_blob(st, 2) {
                    text = Self.attributedBodyText(Data(bytes: blob, count: Int(sqlite3_column_bytes(st, 2)))) ?? ""
                }
                let sender = sqlite3_column_text(st, 3).map { String(cString: $0) } ?? ""
                out.append(IncomingText(rowID: id, sender: sender, text: text, date: sqlite3_column_int64(st, 4)))
            }
            return out
        }
        if let last = rows.last { watermark = last.rowID }
        // Texting yourself stores each message twice (sent and received); act on it once.
        let now = Date()
        recent = recent.filter { now.timeIntervalSince($0.value) < 30 }
        return rows.filter { r in
            guard Self.same(r.sender, owner), !r.text.isEmpty else { return false }
            let key = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if recent[key] != nil { return false }
            recent[key] = now
            return true
        }
    }

    /// Whether two phone numbers or emails are the same person.
    public static func same(_ a: String, _ b: String) -> Bool {
        let a = a.trimmingCharacters(in: .whitespaces).lowercased(), b = b.trimmingCharacters(in: .whitespaces).lowercased()
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.contains("@") || b.contains("@") { return a == b }
        let da = a.filter(\.isNumber), db = b.filter(\.isNumber)
        guard da.count >= 7, db.count >= 7 else { return false }
        return da.suffix(10) == db.suffix(10)
    }

    /// The text of a command: what follows "Jarvis" at the start, or nil if it isn't addressed to Jarvis.
    public static func command(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.lowercased().hasPrefix("jarvis") else { return nil }
        let rest = t.dropFirst(6).drop { " ,:;.!-—".contains($0) }
        return rest.isEmpty ? nil : String(rest)
    }

    /// Newer Messages keeps the text only inside a serialized NSAttributedString ("typedstream").
    public static func attributedBodyText(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard let r = d.range(of: Data("NSString".utf8)) else { return nil }
        var i = r.upperBound + 5   // class info bytes, then '+' and the length
        guard i < b.count else { return nil }
        var len = Int(b[i]); i += 1
        if len == 0x81 { guard i + 1 < b.count else { return nil }; len = Int(b[i]) | Int(b[i + 1]) << 8; i += 2 }
        else if len == 0x82 { guard i + 3 < b.count else { return nil }; len = Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24; i += 4 }
        guard len > 0, i + len <= b.count else { return nil }
        return String(bytes: b[i..<i + len], encoding: .utf8)
    }
}

/// Sends a text through the Messages app.
public enum TextSender {
    static let script = """
        on run argv
            tell application "Messages"
                set svc to 1st account whose service type = iMessage
                send (item 1 of argv) to participant (item 2 of argv) of svc
            end tell
        end run
        """

    /// Returns nil when sent, or why it failed.
    public static func send(_ text: String, to who: String) async -> String? {
        let out = await withCheckedContinuation { (c: CheckedContinuation<(Int32, String), Never>) in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", script, String(text.prefix(4000)), who]   // passed as data, never as script
                let pipe = Pipe(); p.standardError = pipe; p.standardOutput = FileHandle.nullDevice
                do { try p.run() } catch { c.resume(returning: (1, error.localizedDescription)); return }
                p.waitUntilExit()
                c.resume(returning: (p.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)))
            }
        }
        return out.0 == 0 ? nil : out.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
