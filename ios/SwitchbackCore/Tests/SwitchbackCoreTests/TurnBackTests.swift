import XCTest
@testable import SwitchbackCore

/// Navigation with fixes as a phone gives them: a few metres apart, with a few metres of noise.
final class TurnBackTests: XCTestCase {
    let a = LonLat(-111.76, 34.87)
    var seed: UInt64 = 42
    func noise() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 33) / Double(1 << 31) * 2 - 1
    }

    func outAndBack(_ m: Double = 2000) -> Trail {
        let pts = stride(from: 0.0, through: m, by: 50).map { Geo.offset(a, east: $0, north: 0) }
        return Trail(id: "t", name: "Test", subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                     start: a, routeKind: "osm", lengthM: 2 * m, oneWayM: m, gainM: 0, lossM: 0, difficulty: .easy, minutes: 60,
                     routeType: .outAndBack, maxEleM: 0, minEleM: 0, startEleM: 0, coords: pts, display: [pts], profile: [],
                     bbox: [0, 0, 0, 0], downloadBytes: nil)
    }

    /// Walks east along the line at `step` m per fix, from `from` to `to`, with up to 4 m of noise.
    func walk(_ nav: inout NavigationEngine, from: Double, to: Double, step: Double, t: inout Date) {
        let dir = to >= from ? 1.0 : -1.0
        var x = from
        while dir > 0 ? x <= to : x >= to {
            let p = Geo.offset(a, east: x + 4 * noise(), north: 4 * noise())
            nav.update(Fix(coord: p, horizontalAccuracy: 6, timestamp: t))
            t = t.addingTimeInterval(1)
            x += dir * step
        }
    }

    func testTurningBackEarlyRegistersAtRealFixSpacing() {
        for step in [1.3, 5, 15] {
            var nav = NavigationEngine(trail: outAndBack())
            var t = Date()
            walk(&nav, from: 0, to: 1000, step: step, t: &t)
            XCTAssertFalse(nav.goingBack, "step \(step): turned too soon")
            walk(&nav, from: 1000, to: 800, step: step, t: &t)
            XCTAssertTrue(nav.goingBack, "step \(step): turning back at 1,000 m of 2,000 not noticed")
            XCTAssertTrue(nav.turnedBackEarly)
            // remaining is the way back to the start, about 800 m, not 3,200
            XCTAssertEqual(nav.distanceLeft, 800, accuracy: 40, "step \(step)")
        }
    }

    func testWanderingAtAViewpointIsNotATurn() {
        var nav = NavigationEngine(trail: outAndBack())
        var t = Date()
        walk(&nav, from: 0, to: 1000, step: 2, t: &t)
        for _ in 0..<4 {   // 40 m back and forth, twice
            walk(&nav, from: 1000, to: 960, step: 2, t: &t)
            walk(&nav, from: 960, to: 1000, step: 2, t: &t)
        }
        XCTAssertFalse(nav.goingBack)
        walk(&nav, from: 1000, to: 1300, step: 2, t: &t)
        XCTAssertEqual(nav.along, 1300, accuracy: 20)
    }

    func testStartingMidwayWhileHeadingBack() {
        var nav = NavigationEngine(trail: outAndBack())
        var t = Date()
        walk(&nav, from: 1200, to: 1000, step: 3, t: &t)
        XCTAssertTrue(nav.goingBack)
        XCTAssertEqual(nav.distanceLeft, 1000, accuracy: 40)
    }

    func testFarEndTurnaroundAndHeadingOutAgain() {
        var nav = NavigationEngine(trail: outAndBack())
        var t = Date()
        walk(&nav, from: 0, to: 2000, step: 5, t: &t)
        walk(&nav, from: 2000, to: 1900, step: 5, t: &t)
        XCTAssertTrue(nav.goingBack)
        XCTAssertFalse(nav.turnedBackEarly)
        XCTAssertEqual(nav.distanceLeft, 1900, accuracy: 40)
        // a missed junction: out again for 150 m
        walk(&nav, from: 1900, to: 1600, step: 5, t: &t)
        walk(&nav, from: 1600, to: 1750, step: 5, t: &t)
        XCTAssertFalse(nav.goingBack)
    }

    func testLoopWalkedTheOtherWayIsNoticed() {
        // a square loop of 4 x 500 m, walked against its direction from the start
        let b = Geo.offset(a, east: 500, north: 0), c = Geo.offset(a, east: 500, north: 500), d = Geo.offset(a, east: 0, north: 500)
        var pts: [LonLat] = []
        for (p, q) in [(a, b), (b, c), (c, d), (d, a)] {
            for i in 0..<25 { let f = Double(i) / 25; pts.append(LonLat(p.lon + (q.lon - p.lon) * f, p.lat + (q.lat - p.lat) * f)) }
        }
        pts.append(a)
        let loop = Trail(id: "l", name: "Loop", subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                         start: a, routeKind: "osm", lengthM: 2000, oneWayM: 2000, gainM: 0, lossM: 0, difficulty: .easy, minutes: 60,
                         routeType: .loop, maxEleM: 0, minEleM: 0, startEleM: 0, coords: pts, display: [pts], profile: [],
                         bbox: [0, 0, 0, 0], downloadBytes: nil)
        var nav = NavigationEngine(trail: loop)
        var t = Date()
        // north from the start: that's the last side of the loop, walked backwards
        var y = 0.0
        while y <= 300 {
            nav.update(Fix(coord: Geo.offset(a, east: 3 * noise(), north: y), horizontalAccuracy: 6, timestamp: t))
            t = t.addingTimeInterval(1); y += 3
        }
        XCTAssertTrue(nav.walkingAgainst)
        XCTAssertLessThan(nav.along, 400, "Remaining must not jump to almost done")
        // walked the right way, nothing is said
        var nav2 = NavigationEngine(trail: loop)
        var x = 0.0
        while x <= 400 {
            nav2.update(Fix(coord: Geo.offset(a, east: x, north: 3 * noise()), horizontalAccuracy: 6, timestamp: t))
            t = t.addingTimeInterval(1); x += 3
        }
        XCTAssertFalse(nav2.walkingAgainst)
        XCTAssertEqual(nav2.along, 400, accuracy: 20)
    }

    func testSteepnessColorsUpAndDown() {
        // 0-400 m flat, 400-600 m up 20%, 600-800 m up 30%, then down 30% to 1,000 m
        let p = [ProfilePoint(distance: 0, elevation: 1000), ProfilePoint(distance: 400, elevation: 1000),
                 ProfilePoint(distance: 600, elevation: 1040), ProfilePoint(distance: 800, elevation: 1100),
                 ProfilePoint(distance: 1000, elevation: 1040)]
        let s = ProfileMath.climbStretches(p)
        XCTAssertTrue(s.contains { !$0.big && $0.range.contains(500) }, "\(s)")
        XCTAssertTrue(s.contains { $0.big && $0.range.contains(700) }, "\(s)")
        XCTAssertTrue(s.contains { $0.big && $0.range.contains(920) }, "a steep way down is colored too: \(s)")
        XCTAssertFalse(s.contains { $0.range.contains(200) })
    }
}
