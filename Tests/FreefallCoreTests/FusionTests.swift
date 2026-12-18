import XCTest
@testable import FreefallCore

final class FusionTests: XCTestCase {
    var dir: String!
    var b: FusionBridge!
    override func setUp() { dir = NSTemporaryDirectory() + "fusion-" + UUID().uuidString; b = FusionBridge(jobs: dir + "/jobs", addIns: dir + "/addins") }
    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    func testInstallsOnceAndIsValidPython() throws {
        XCTAssertTrue(try b.install())
        XCTAssertFalse(try b.install())
        let py = dir + "/addins/FreefallBridge/FreefallBridge.py"
        let r = ShellSync.run(["/usr/bin/python3", "-I", "-c", "import ast,sys;ast.parse(open(sys.argv[1]).read());print('ok')", py])
        XCTAssertEqual(r, "ok\n")
        XCTAssertNotNil(jsonObject(try String(contentsOfFile: dir + "/addins/FreefallBridge/FreefallBridge.manifest", encoding: .utf8)))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: b.jobs)[.posixPermissions] as? Int, 0o700)
    }
    func testRunsAJobAndReturnsTheAnswer() async throws {
        try b.install()
        let jobs = b.jobs
        FileManager.default.createFile(atPath: jobs + "/alive", contents: Data())
        let fake = Task {
            while !Task.isCancelled {
                for f in try FileManager.default.contentsOfDirectory(atPath: jobs) where f.hasSuffix(".py") {
                    let code = try String(contentsOfFile: jobs + "/" + f, encoding: .utf8)
                    try FileManager.default.removeItem(atPath: jobs + "/" + f)
                    try ("Done. " + code).write(toFile: jobs + "/" + f.dropLast(3) + ".txt", atomically: true, encoding: .utf8)
                }
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        let r = await b.run("print(1)", timeout: 5)
        fake.cancel()
        XCTAssertEqual(r, "Done. print(1)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: jobs), ["alive"])
    }
    func testRiskyScriptsAsk() {
        XCTAssertNil(FusionBridge.risk("import math\nroot = new_design()\nexport_stl('box')"))
        XCTAssertNotNil(FusionBridge.risk("import os"))
        XCTAssertNotNil(FusionBridge.risk("import math, os"))
        XCTAssertNotNil(FusionBridge.risk("from subprocess import run"))
        XCTAssertNotNil(FusionBridge.risk("open('/etc/passwd')"))
        XCTAssertNotNil(FusionBridge.risk("body.deleteMe()"))
        XCTAssertNotNil(FusionBridge.risk("().__class__"))
    }
}
