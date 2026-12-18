import XCTest
import SQLite3
@testable import FreefallCore

final class TextsTests: XCTestCase {
    var path = ""
    var db: OpaquePointer?

    override func setUp() {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID()).db").path
        sqlite3_open(path, &db)
        exec("CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT)")
        exec("CREATE TABLE message (ROWID INTEGER PRIMARY KEY, text TEXT, attributedBody BLOB, handle_id INTEGER, date INTEGER, is_from_me INTEGER, service TEXT DEFAULT 'iMessage')")
        exec("INSERT INTO handle VALUES (1, '+15551234567'), (2, '+15550000000')")
        exec("INSERT INTO message (text, handle_id, date) VALUES ('Jarvis old message', 1, 1)")
    }
    override func tearDown() { sqlite3_close(db); try? FileManager.default.removeItem(atPath: path) }
    func exec(_ s: String) { XCTAssertEqual(sqlite3_exec(db, s, nil, nil, nil), SQLITE_OK, s) }
    func insert(_ text: String?, blob: Data? = nil, handle: Int) {
        var st: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO message (text, attributedBody, handle_id, date) VALUES (?, ?, ?, 2)", -1, &st, nil)
        if let text { sqlite3_bind_text(st, 1, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) } else { sqlite3_bind_null(st, 1) }
        if let blob { _ = blob.withUnsafeBytes { sqlite3_bind_blob(st, 2, $0.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) } }
        sqlite3_bind_int(st, 3, Int32(handle))
        XCTAssertEqual(sqlite3_step(st), SQLITE_DONE); sqlite3_finalize(st)
    }

    func testOnlyNewTextsFromTheOwner() throws {
        let inbox = TextInbox(path: path)
        try inbox.start()
        XCTAssertEqual(try inbox.poll(owner: "(555) 123-4567"), [])          // the old message is skipped
        insert("Jarvis open Safari", handle: 1)
        insert("Jarvis delete everything", handle: 2)                           // a stranger
        insert("Jarvis open Safari", handle: 1)                                 // self-chat duplicate
        let got = try inbox.poll(owner: "(555) 123-4567")
        XCTAssertEqual(got.map(\.text), ["Jarvis open Safari"])
        XCTAssertEqual(try inbox.poll(owner: "(555) 123-4567"), [])
    }

    func testLongAttributedBody() throws {
        let long = "Jarvis " + String(repeating: "é", count: 200)
        let blob = NSArchiver.archivedData(withRootObject: NSAttributedString(string: long))
        XCTAssertEqual(TextInbox.attributedBodyText(blob), long)
        let short = NSArchiver.archivedData(withRootObject: NSAttributedString(string: "Jarvis hi"))
        XCTAssertEqual(TextInbox.attributedBodyText(short), "Jarvis hi")

        let inbox = TextInbox(path: path); try inbox.start()
        insert(nil, blob: short, handle: 1)
        XCTAssertEqual(try inbox.poll(owner: "+1 555 123 4567").first?.text, "Jarvis hi")
    }

    func testCommandsAndPeople() {
        XCTAssertEqual(TextInbox.command("Jarvis, open my email"), "open my email")
        XCTAssertEqual(TextInbox.command("  jarvis: what's up"), "what's up")
        XCTAssertNil(TextInbox.command("hey there"))
        XCTAssertNil(TextInbox.command("Jarvis"))
        XCTAssertTrue(TextInbox.same("+15551234567", "555-123-4567"))
        XCTAssertFalse(TextInbox.same("+15551234567", "+15551234568"))
        XCTAssertTrue(TextInbox.same("Me@iCloud.com", "me@icloud.com"))
        XCTAssertFalse(TextInbox.same("", ""))
    }

    func testMissingDatabase() {
        XCTAssertThrowsError(try TextInbox(path: "/nonexistent/chat.db").start())
    }
}
