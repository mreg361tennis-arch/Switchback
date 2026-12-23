import XCTest
@testable import SwitchbackCore

final class DirectionsTests: XCTestCase {
    func testSwapPutsMyLocationAtTheOtherEnd() {
        let here = LonLat(-111.78, 34.88)
        let cave = Place(name: "Soldier Pass Cave", kind: "cave", coord: LonLat(-111.79, 34.89))
        let th = Place(name: "Sugarloaf Trailhead", kind: "trailhead", coord: LonLat(-111.79, 34.87))
        // My location -> cave becomes cave -> My location
        let a = Place.swapped(from: nil, to: cave, here: here)
        XCTAssertEqual(a.from, cave)
        XCTAssertEqual(a.to?.kind, "me")
        XCTAssertEqual(a.to?.coord, here)
        // and back again: My location is From once more
        let b = Place.swapped(from: a.from, to: a.to, here: here)
        XCTAssertNil(b.from)
        XCTAssertEqual(b.to, cave)
        // two places just trade places
        let c = Place.swapped(from: th, to: cave, here: here)
        XCTAssertEqual(c.from, cave); XCTAssertEqual(c.to, th)
    }

    func testAnAlternativeThatIsNearlyTheSameWalkIsDropped() {
        let direct = [RoutePiece(line: "a", from: 0, to: 1000, edge: 1), RoutePiece(line: "b", from: 0, to: 4000, edge: 2)]
        // the same trails, starting a few metres further along the first stretch
        let easier = [RoutePiece(line: "a", from: 30, to: 1000, edge: 1), RoutePiece(line: "b", from: 0, to: 4000, edge: 2)]
        XCTAssertTrue(DirectionOption.nearlySame(direct, easier))
        let other = [RoutePiece(line: "a", from: 0, to: 1000, edge: 1), RoutePiece(line: "c", from: 0, to: 4200, edge: 3)]
        XCTAssertFalse(DirectionOption.nearlySame(direct, other))
    }

    func testATrailheadWithNoRoadOrParkingIsNotDrivable() throws {
        let data = #"[["Soldier Pass Trailhead (Northernmost)","trailhead",-111.79339,34.90975,"Sedona",[]],["Soldier Pass Trailhead (Southernmost)","trailhead",-111.78,34.88,"Sedona",[-111.7801,34.8801]],["Old Trailhead","trailhead",-111.7,34.8,"Sedona"]]"#
        let ps = try JSONDecoder().decode([Place].self, from: Data(data.utf8))
        XCTAssertEqual(ps[0].drivable, false)
        XCTAssertNil(ps[0].driveTo)
        XCTAssertEqual(ps[1].drivable, true)
        XCTAssertEqual(ps[1].driveTo, LonLat(-111.7801, 34.8801))
        XCTAssertNil(ps[2].drivable)    // older data: not known, still offered
        // and it survives saving
        let again = try JSONDecoder().decode([Place].self, from: JSONEncoder().encode(ps))
        XCTAssertEqual(again.map(\.drivable), ps.map(\.drivable))
        XCTAssertEqual(again[1].driveTo, ps[1].driveTo)
    }

    func testALoopMayShareItsStemAndSpurButNotTheMiddle() {
        func pc(_ e: Int, _ m: Double) -> RoutePiece { RoutePiece(line: "l\(e)", from: 0, to: m, edge: e) }
        // out: Tea Cup stem (1), Soldier Pass (2), cave spur (3); back: spur, Brins Mesa (4), Cibola (5), stem
        let out = [pc(1, 1600), pc(2, 2800), pc(3, 300)]
        let back = [pc(3, 300), pc(4, 3200), pc(5, 1500), pc(1, 1600)]
        let l = DirectionOption.loopCheck(out: out, back: back)
        XCTAssertNotNil(l)
        XCTAssertEqual(l?.shared ?? 0, 1900, accuracy: 0.1)
        XCTAssertEqual(l?.total ?? 0, 11300, accuracy: 0.1)
        // straight back the same way is no loop
        XCTAssertNil(DirectionOption.loopCheck(out: out, back: [pc(3, 300), pc(2, 2800), pc(1, 1600)]))
    }
}
