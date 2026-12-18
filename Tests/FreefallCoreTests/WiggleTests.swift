import XCTest
@testable import FreefallCore

final class WiggleTests: XCTestCase {
    /// Moves the pointer from a to b in small steps, as the system reports it.
    func move(_ w: inout WiggleDetector, _ a: Double, _ b: Double, _ t: inout Double, inZone: Bool = true, step: Double = 4, dt: Double = 0.008) -> Bool {
        var fired = false
        var x = a
        while (b > a && x < b) || (b < a && x > b) {
            x += b > a ? step : -step; t += dt
            if w.feed(x: x, time: t, inZone: inZone) { fired = true }
        }
        return fired
    }

    func testAQuickWiggleFiresOnce() {
        var w = WiggleDetector(), t = 0.0, fired = 0
        for _ in 0..<4 {
            if move(&w, 500, 540, &t) { fired += 1 }
            if move(&w, 540, 500, &t) { fired += 1 }
        }
        XCTAssertEqual(fired, 1)
    }

    func testPassingByDoesNot() {
        var w = WiggleDetector(), t = 0.0
        XCTAssertFalse(move(&w, 300, 900, &t))            // straight across the menu bar
        XCTAssertFalse(move(&w, 900, 880, &t))            // a small correction
        XCTAssertFalse(move(&w, 880, 600, &t))
    }

    func testTinyJitterDoesNot() {
        var w = WiggleDetector(), t = 0.0
        for _ in 0..<10 { XCTAssertFalse(move(&w, 500, 506, &t, step: 2) || move(&w, 506, 500, &t, step: 2)) }
    }

    func testSlowSwaysDoNot() {
        var w = WiggleDetector(), t = 0.0
        for _ in 0..<4 { XCTAssertFalse(move(&w, 500, 540, &t, dt: 0.05) || move(&w, 540, 500, &t, dt: 0.05)) }
    }

    func testOutsideTheNotchDoesNot() {
        var w = WiggleDetector(), t = 0.0
        for _ in 0..<5 { XCTAssertFalse(move(&w, 500, 540, &t, inZone: false) || move(&w, 540, 500, &t, inZone: false)) }
    }
}
