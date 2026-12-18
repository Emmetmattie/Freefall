import XCTest
@testable import FreefallCore

final class FileToolsTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }
    func p(_ n: String) -> String { dir.appendingPathComponent(n).path }

    func testWriteReadAppendListMove() {
        XCTAssertTrue(FileTools.run("write_file", ["path": p("a/note.txt"), "content": "hello"]).hasPrefix("Wrote 5 bytes"))
        _ = FileTools.run("write_file", ["path": p("a/note.txt"), "content": " world", "append": true])
        XCTAssertEqual(FileTools.run("read_file", ["path": p("a/note.txt")]), "hello world")
        let list = FileTools.run("list_files", ["path": p("a")])
        XCTAssertTrue(list.contains("note.txt  ("), list)
        XCTAssertTrue(FileTools.run("list_files", ["path": dir.path]).contains("a/"))
        _ = FileTools.run("make_folder", ["path": p("b")])
        XCTAssertTrue(FileTools.run("move_file", ["from": p("a/note.txt"), "to": p("b")]).contains("/b/note.txt"))
        XCTAssertEqual(FileTools.run("read_file", ["path": p("b/note.txt")]), "hello world")
    }
    func testMoveNeverOverwrites() {
        _ = FileTools.run("write_file", ["path": p("x.txt"), "content": "1"])
        _ = FileTools.run("write_file", ["path": p("y.txt"), "content": "2"])
        XCTAssertTrue(FileTools.run("move_file", ["from": p("x.txt"), "to": p("y.txt")]).hasPrefix("Failed"))
        XCTAssertEqual(FileTools.run("read_file", ["path": p("y.txt")]), "2")
    }
    func testBinaryAndMissingFiles() throws {
        try Data([0xff, 0xfe, 0x00, 0x81]).write(to: URL(fileURLWithPath: p("bin")))
        XCTAssertTrue(FileTools.run("read_file", ["path": p("bin")]).contains("not a text file"))
        XCTAssertTrue(FileTools.run("read_file", ["path": p("nope")]).hasPrefix("Failed"))
        XCTAssertTrue(FileTools.run("trash_file", ["path": p("nope")]).hasPrefix("Failed"))
    }
    func testPaths() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(FileTools.url("~/Desktop").path, home + "/Desktop")
        XCTAssertEqual(FileTools.url("Documents/x").path, home + "/Documents/x")
        XCTAssertEqual(FileTools.url("/tmp/../etc").path, "/etc")
    }
}
