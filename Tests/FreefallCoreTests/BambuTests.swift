import XCTest
@testable import FreefallCore

final class BambuTests: XCTestCase {
    var root: String!
    override func setUp() {
        root = NSTemporaryDirectory() + "bambu-" + UUID().uuidString
        func put(_ kind: String, _ j: JSON) {
            try! FileManager.default.createDirectory(atPath: root + "/" + kind, withIntermediateDirectories: true)
            let d = try! JSONSerialization.data(withJSONObject: j)
            try! d.write(to: URL(fileURLWithPath: root + "/\(kind)/\(j["name"] as! String).json"))
        }
        put("machine", ["name": "fdm_bbl_common", "instantiation": "false", "bed": "x"])
        put("machine", ["name": "Bambu Lab A1 0.4 nozzle", "inherits": "fdm_bbl_common", "printer_model": "Bambu Lab A1", "instantiation": "true"])
        put("machine", ["name": "Bambu Lab A1 mini 0.4 nozzle", "inherits": "fdm_bbl_common", "printer_model": "Bambu Lab A1 mini", "instantiation": "true"])
        let a1 = ["Bambu Lab A1 0.4 nozzle"], mini = ["Bambu Lab A1 mini 0.4 nozzle"]
        put("process", ["name": "0.20mm Standard @BBL A1", "compatible_printers": a1, "instantiation": "true"])
        put("process", ["name": "0.12mm Fine @BBL A1", "compatible_printers": a1, "instantiation": "true"])
        put("process", ["name": "0.20mm Standard @BBL A1M", "compatible_printers": mini, "instantiation": "true"])
        put("filament", ["name": "fdm_filament_pla", "instantiation": "false", "temp": "220"])
        put("filament", ["name": "Bambu PLA Basic @BBL A1", "inherits": "fdm_filament_pla", "compatible_printers": a1, "instantiation": "true"])
        put("filament", ["name": "Bambu PLA Matte @BBL A1", "inherits": "fdm_filament_pla", "compatible_printers": a1, "instantiation": "true"])
        put("filament", ["name": "Generic PETG @BBL A1", "compatible_printers": a1, "instantiation": "true"])
        put("filament", ["name": "Bambu PLA Basic @BBL A1M", "compatible_printers": mini, "instantiation": "true"])
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    func testChoosesTheRightProfiles() throws {
        let s = BambuSlicer(profileRoots: [root])
        let p = try s.choose(printer: "A1", material: "PLA", quality: nil)
        XCTAssertEqual(p.machine, "Bambu Lab A1 0.4 nozzle")            // not the A1 mini
        XCTAssertEqual(p.filament, "Bambu PLA Basic @BBL A1")
        XCTAssertEqual(p.process, "0.20mm Standard @BBL A1")
        XCTAssertEqual(try s.choose(printer: "a1 mini", material: "pla", quality: nil).machine, "Bambu Lab A1 mini 0.4 nozzle")
        XCTAssertEqual(try s.choose(printer: "A1", material: "PLA Matte", quality: "fine").filament, "Bambu PLA Matte @BBL A1")
        XCTAssertEqual(try s.choose(printer: "A1", material: "PLA", quality: "fine").process, "0.12mm Fine @BBL A1")
        XCTAssertEqual(try s.choose(printer: "A1", material: "PETG", quality: nil).filament, "Generic PETG @BBL A1")
        XCTAssertThrowsError(try s.choose(printer: "X1C", material: "PLA", quality: nil))
    }
    func testFlattensInheritance() {
        let s = BambuSlicer(profileRoots: [root])
        let f = BambuSlicer.flatten("Bambu PLA Basic @BBL A1", in: s.index("filament"))!
        XCTAssertEqual(f["temp"] as? String, "220")
        XCTAssertNil(f["inherits"])
    }
    func testEscapesStrayQuotes() {
        XCTAssertEqual(BambuSlicer.escapeQuotes("<metadata key=\"a\" value=\"\"Bambu Lab A1\"\"/>"), "<metadata key=\"a\" value=\"&quot;Bambu Lab A1&quot;\"/>")
        let good = "<config>\n <metadata key=\"a\" value=\"5\"/>\n <metadata key=\"b\" value=\"\"/>\n</config>"
        XCTAssertEqual(BambuSlicer.escapeQuotes(good), good)
    }
    func testAddsUpPlates() {
        let x = #"<metadata key="prediction" value="60"/><metadata key="weight" value="1.5"/><metadata key="prediction" value="120"/>"#
        XCTAssertEqual(BambuSlicer.total("prediction", in: x), 180)
        XCTAssertEqual(BambuSlicer.total("weight", in: x), 1.5)
        XCTAssertNil(BambuSlicer.total("nope", in: x))
    }
    func testColours() {
        XCTAssertEqual(BambuSlicer.hex("white"), "#FFFFFF")
        XCTAssertEqual(BambuSlicer.hex("Light Blue"), "#0086D6")
        XCTAssertEqual(BambuSlicer.hex("#ff0000"), "#FF0000")
        XCTAssertNil(BambuSlicer.hex(nil))
    }
    /// Slices a real cube when Bambu Studio is installed.
    func testSlicesACubeForReal() async throws {
        let s = BambuSlicer(outDir: NSTemporaryDirectory() + "ffprints")
        try XCTSkipUnless(s.installed && ProcessInfo.processInfo.environment["BAMBU_REAL"] != nil, "set BAMBU_REAL=1")
        let stl = NSTemporaryDirectory() + "ffcube.stl"
        var t = "solid c\n"
        let v = [(0,0,0),(20,0,0),(20,20,0),(0,20,0),(0,0,20),(20,0,20),(20,20,20),(0,20,20)]
        for f in [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],[1,2,6],[1,6,5],[2,3,7],[2,7,6],[3,0,4],[3,4,7]] {
            t += "facet normal 0 0 0\nouter loop\n" + f.map { "vertex \(v[$0].0) \(v[$0].1) \(v[$0].2)\n" }.joined() + "endloop\nendfacet\n"
        }
        try (t + "endsolid c\n").write(toFile: stl, atomically: true, encoding: .utf8)
        let r = try await s.slice(model: stl, printer: "A1", material: "PLA", colour: "white", quality: nil)
        print("REAL SLICE:", r.summary)
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.file))
        XCTAssertEqual(r.plate, "Textured PEI Plate")
        let gcode = ShellSync.run(["/usr/bin/unzip", "-p", r.file, "Metadata/plate_1.gcode"])
        XCTAssertTrue(gcode.contains("; curr_bed_type = Textured PEI Plate"))
        print("BED:", gcode.split(separator: "\n").filter { $0.hasPrefix("M140") || $0.hasPrefix("M190") }.prefix(3))
        XCTAssertGreaterThan(r.grams ?? 0, 1)
        XCTAssertGreaterThan(r.minutes ?? 0, 5)
    }
}
