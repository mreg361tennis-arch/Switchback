import XCTest
@testable import SwitchbackCore

/// 0.7.5: "If it identifies as a loop, then the start should be same place as end."
final class LoopRuleTests: XCTestCase {
    func page(_ type: String?, miles: Double = 2.0) -> AllTrailsPage {
        AllTrailsPage(name: "Test Loop", miles: miles, gainFeet: nil, routeType: type, near: nil, region: nil, url: "x")
    }
    let open: [LonLat] = (0...40).map { LonLat(-111.95 + Double($0) * 0.0005, 33.88) }   // about 1.85 km, ends apart
    var ring: [LonLat] {
        let c = LonLat(-111.95, 33.88)
        return (0...60).map { i in let a = Double(i) / 60 * 2 * .pi; return LonLat(c.lon + 0.004 * cos(a), c.lat + 0.004 * sin(a)) }
    }

    func testLoopPageNeverGetsADoubledLine() {
        XCTAssertNil(ProbableRoute.walk(open, open.map { _ in 500.0 }, page: page("Loop"), id: "t"))
    }

    func testLoopPageKeepsAClosedLine() {
        let t = ProbableRoute.walk(ring, ring.map { _ in 500.0 }, page: page("Loop"), id: "t")
        XCTAssertNotNil(t)
        XCTAssertFalse(ProbableRoute.loopBroken(page("Loop"), t!))
        XCTAssertNotEqual(t?.matchNote, ProbableRoute.turnedNote)
    }

    func testOutAndBackTurnedAroundSaysDistanceIsByDesign() {
        let t = ProbableRoute.walk(open, open.map { _ in 500.0 }, page: page("Out & back", miles: 1.0), id: "t")
        XCTAssertEqual(t?.matchNote, ProbableRoute.turnedNote)
        XCTAssertTrue(ProbableRoute.closes(t!.coords))
    }

    func testPointToPointIsNotDoubled() {
        let t = ProbableRoute.walk(open, open.map { _ in 500.0 }, page: page("Point to point", miles: 0.5), id: "t")
        XCTAssertNotNil(t)
        XCTAssertFalse(ProbableRoute.closes(t!.coords))
        XCTAssertEqual(t!.lengthM, 0.5 * 1609.344, accuracy: 40)
    }

    func testLoopBrokenOnlyForLoopPages() {
        let t = ProbableRoute.walk(open, open.map { _ in 500.0 }, page: page(nil), id: "t")!
        XCTAssertFalse(ProbableRoute.loopBroken(page("Out & back"), t))
    }
}
