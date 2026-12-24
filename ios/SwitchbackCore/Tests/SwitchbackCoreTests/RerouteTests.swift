import XCTest
@testable import SwitchbackCore

/// Getting back after a wrong turn, checked with simulated walks: fixes about a second apart with GPS noise,
/// some of it drifting the same way for a while as it does under cliffs.
///
///   Ridge Trail  (0,0) east to (1000,0), north to (1000,1000), climbing 1000 -> 1200 m
///   Canyon Trail (1000,1000) west to (0,1000), south to (0,0)
///   Middle Trail (500,0) north to (500,1000), flat at 1050 m
///   Fork Trail   leaves Ridge at (300,0), 20 degrees left of it, to (1300,364)
/// The planned hike is the loop: Ridge then Canyon, 4,000 m.
final class RerouteTests: XCTestCase {
    let lat0 = 34.9
    func P(_ x: Double, _ y: Double) -> LonLat { Geo.offset(LonLat(-111.76, lat0), east: x, north: y) }
    var seed: UInt64 = 7
    func rnd() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 33) / Double(1 << 31) * 2 - 1
    }

    func trail(_ id: String, _ name: String, _ pts: [LonLat], type: RouteType = .outAndBack, ele: (Double) -> Double) -> Trail {
        let len = Geo.length(pts)
        let prof = stride(from: 0.0, through: len, by: 10).map { ProfilePoint(distance: $0, elevation: ele($0)) }
        return Trail(id: id, name: name, subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                     start: pts[0], routeKind: "osm", lengthM: type == .outAndBack ? 2 * len : len, oneWayM: len, gainM: 0, lossM: 0,
                     difficulty: .easy, minutes: 10, routeType: type, maxEleM: 0, minEleM: 0, startEleM: 0, coords: pts, display: [pts],
                     profile: prof, bbox: [0, 0, 0, 0], downloadBytes: nil)
    }
    lazy var ridge = trail("ridge", "Ridge Trail", [P(0, 0), P(1000, 0), P(1000, 1000)]) { 1000 + $0 * 0.1 }
    lazy var canyon = trail("canyon", "Canyon Trail", [P(1000, 1000), P(0, 1000), P(0, 0)]) { 1200 - $0 * 0.1 }
    lazy var middle = trail("middle", "Middle Trail", [P(500, 0), P(500, 1000)]) { _ in 1050 }
    lazy var fork = trail("fork", "Fork Trail", [P(300, 0), P(1300, 364)]) { _ in 1030 }
    lazy var loop = trail("loop", "Ridge and Canyon Loop", [P(0, 0), P(1000, 0), P(1000, 1000), P(0, 1000), P(0, 0)], type: .loop) {
        $0 <= 2000 ? 1000 + $0 * 0.1 : 1200 - ($0 - 2000) * 0.1
    }
    lazy var builder: RouteBuilder = {
        let fl = Geo.length(fork.coords)
        let net = TrailNetwork(nodes: [P(0, 0), P(500, 0), P(1000, 1000), P(500, 1000), P(300, 0), P(1300, 364)], connectors: [], edges: [
            NetEdge(line: "ridge", a0: 0, a1: 300, n0: 0, n1: 4, length: 300),
            NetEdge(line: "ridge", a0: 300, a1: 500, n0: 4, n1: 1, length: 200),
            NetEdge(line: "ridge", a0: 500, a1: 2000, n0: 1, n1: 2, length: 1500),
            NetEdge(line: "canyon", a0: 0, a1: 500, n0: 2, n1: 3, length: 500),
            NetEdge(line: "canyon", a0: 500, a1: 2000, n0: 3, n1: 0, length: 1500),
            NetEdge(line: "middle", a0: 0, a1: 1000, n0: 1, n1: 3, length: 1000),
            NetEdge(line: "fork", a0: 0, a1: fl, n0: 4, n1: 5, length: fl),
        ])
        return RouteBuilder(network: net, trails: [ridge, canyon, middle, fork])
    }()
    func engine(_ t: Trail) -> NavigationEngine {
        var e = NavigationEngine(trail: t)
        let b = builder
        e.nearbyTrail = { p in b.nearestTrail(p) }
        return e
    }

    /// Walks a line at `step` m per fix with white noise of `noise` m and a drift that wanders up to `drift` m.
    @discardableResult
    func walk(_ e: inout NavigationEngine, _ pts: [LonLat], step: Double = 2, noise: Double = 4, drift: Double = 0,
              until stop: ((NavigationEngine, Double) -> Bool)? = nil) -> (wentOff: Bool, at: Double) {
        let line = Polyline(pts)
        var s = 0.0, t = Date(), bx = 0.0, by = 0.0
        while s <= line.length {
            bx = 0.97 * bx + 0.03 * drift * rnd() * 8; by = 0.97 * by + 0.03 * drift * rnd() * 8
            bx = max(-drift, min(drift, bx)); by = max(-drift, min(drift, by))
            let p = Geo.offset(line.point(at: s), east: noise * rnd() + bx, north: noise * rnd() + by)
            if e.update(Fix(coord: p, horizontalAccuracy: 8, timestamp: t)) { return (true, s) }
            if let stop, stop(e, s) { return (false, s) }
            t = t.addingTimeInterval(1); s += step
        }
        return (false, s)
    }

    func testWrongTurnOntoAForkIsNoticedSoonerThanFiftyMetres() {
        var e = engine(loop)
        walk(&e, [P(0, 0), P(300, 0)])
        let r = walk(&e, [P(300, 0), P(1300, 364)])
        XCTAssertTrue(r.wentOff)
        XCTAssertEqual(e.wrongTrail, "Fork Trail")
        // 20 degrees off: 25 m from the route after about 73 m; caught well before the 50 m alarm (146 m)
        XCTAssertLessThan(r.at, 120, "noticed after \(r.at) m on the fork")
    }

    func testNoFalseAlarmWalkingPastCloseJunctionsWithDriftingGPS() {
        var alarms = 0
        for run in 0..<60 {
            seed = UInt64(1000 + run)
            var e = engine(loop)
            if walk(&e, loop.coords, step: 1.5, noise: 5, drift: 20).wentOff { alarms += 1 }
        }
        XCTAssertEqual(alarms, 0, "\(alarms) of 60 walks alarmed on the right route")
    }

    func testTheWayBackFollowsTrailsAndANewWayIsOfferedNotTaken() throws {
        var e = engine(loop)
        walk(&e, [P(0, 0), P(500, 0)])
        let r = walk(&e, [P(500, 0), P(500, 400)])
        XCTAssertTrue(r.wentOff)
        XCTAssertEqual(e.wrongTrail, "Middle Trail")
        let here = P(500, 400)
        let a = try XCTUnwrap(Reroute.advise(e, at: here, builder: builder))
        guard case .trails(_, let m, let names) = a.back else { return XCTFail("back along trails") }
        XCTAssertEqual(m, 400, accuracy: 25)
        XCTAssertEqual(names, ["Middle Trail"])
        XCTAssertEqual(a.rejoinAlong, 500, accuracy: 45)
        // carrying on up Middle Trail to Canyon Trail: 600 + 1,500 = 2,100 m against 400 + 3,500 = 3,900
        let n = try XCTUnwrap(a.newWay)
        XCTAssertEqual(n.meters, 2100, accuracy: 60)
        XCTAssertEqual(n.savesM, 1800, accuracy: 80)
        XCTAssertEqual(n.skipsM, 2000, accuracy: 80)
        XCTAssertEqual(n.names.first, "Middle Trail")
        XCTAssertEqual(e.trail.id, "loop", "the route never changes by itself")
        // if she picks it: navigation from here on the new way, joining Canyon Trail with a turn cue
        var ne = engine(n.trail)
        ne.update(Fix(coord: here, horizontalAccuracy: 5, timestamp: Date()))
        XCTAssertEqual(ne.status, .onRoute)
        XCTAssertEqual(ne.distanceLeft, 2100, accuracy: 60)
        let join = try XCTUnwrap(n.cues.first { $0.trailName == "Ridge and Canyon Loop" && abs($0.along - 600) < 40 })
        XCTAssertEqual(join.kind, .left, "heading north up Middle Trail, the loop turns west on Canyon Trail: a left turn")
        XCTAssertEqual(n.cues.last?.kind, .finish)
    }

    func testNoNewWayWhenGoingBackIsBest() throws {
        var e = engine(loop)
        walk(&e, [P(0, 0), P(300, 0)])
        walk(&e, [P(300, 0), P(450, 55)])
        let a = try XCTUnwrap(Reroute.advise(e, at: P(450, 55), builder: builder))
        guard case .trails(_, _, let names) = a.back else { return XCTFail("back along Fork Trail") }
        XCTAssertEqual(names, ["Fork Trail"])
        XCTAssertNil(a.newWay, "Fork Trail never meets the loop again")
    }

    func testNoMappedTrailNearGivesAStraightLineSaidAsSuch() throws {
        var e = engine(loop)
        walk(&e, [P(0, 0), P(700, 0)])
        walk(&e, [P(700, 0), P(700, -200)], step: 3)
        XCTAssertEqual(e.status, .offRoute)
        let a = try XCTUnwrap(Reroute.advise(e, at: P(700, -200), builder: builder))
        guard case .straight(_, let m, let bearing) = a.back else { return XCTFail("straight line: nothing mapped here") }
        XCTAssertEqual(m, 200, accuracy: 15)
        XCTAssertEqual(Reroute.compass(bearing), "north")
        XCTAssertNil(a.newWay)
        // no network at all: the same
        guard case .straight = try XCTUnwrap(Reroute.advise(e, at: P(700, -200), builder: nil)).back else { return XCTFail() }
    }

    func testNoSignalAndBadFixesChangeNothing() {
        var e = engine(loop)
        walk(&e, [P(0, 0), P(600, 0)])
        let before = e.along
        var t = Date()
        // a minute of fixes 300 m off with 100 m accuracy (no real signal), then one 90 m glitch
        for _ in 0..<60 {
            e.update(Fix(coord: P(600, 300), horizontalAccuracy: 100, timestamp: t)); t = t.addingTimeInterval(1)
        }
        XCTAssertEqual(e.status, .onRoute)
        XCTAssertEqual(e.along, before, accuracy: 1)
        e.update(Fix(coord: P(610, 90), horizontalAccuracy: 15, timestamp: t))
        XCTAssertEqual(e.status, .onRoute, "one jump isn't off route")
        e.update(Fix(coord: P(615, 2), horizontalAccuracy: 6, timestamp: t.addingTimeInterval(1)))
        XCTAssertEqual(e.status, .onRoute)
    }

    func testOutAndBackHeadingOutNeverSkipsTheFarEnd() throws {
        // out and back on Ridge Trail to (1000,1000); a wrong turn up Middle Trail
        var e = engine(ridge)
        walk(&e, [P(0, 0), P(500, 0)])
        walk(&e, [P(500, 0), P(500, 300)])
        let a = try XCTUnwrap(Reroute.advise(e, at: P(500, 300), builder: builder))
        XCTAssertLessThanOrEqual(a.rejoinAlong, ridge.oneWayM + 1)
        if let n = a.newWay {
            // any new way must still reach the far end before heading back
            XCTAssertTrue(Polyline(n.trail.coords).project(P(1000, 1000)).distanceFromLine < 20)
        }
    }

    func testBackOnTheRouteClearsTheAlert() {
        var e = engine(loop)
        walk(&e, [P(0, 0), P(300, 0)])
        XCTAssertTrue(walk(&e, [P(300, 0), P(1300, 364)]).wentOff)
        walk(&e, [P(400, 36), P(300, 0), P(600, 0)])
        XCTAssertEqual(e.status, .onRoute)
        XCTAssertNil(e.wrongTrail)
        XCTAssertEqual(e.along, 600, accuracy: 30)
    }

    /// Two paths 30 m apart (a trail beside a wash, say) for 350 m: walking the right one with GPS drifting
    /// up to 20 m doesn't call a wrong turn; walking the other one does.
    func testParallelTrailThirtyMetresAway() {
        let wash = trail("wash", "Wash Trail", [P(600, -30), P(950, -30)]) { _ in 1000 }
        let rl = Geo.length(ridge.coords), cl = Geo.length(canyon.coords)
        let net = TrailNetwork(nodes: [P(0, 0), P(1000, 1000), P(600, -30), P(950, -30)], connectors: [], edges: [
            NetEdge(line: "ridge", a0: 0, a1: rl, n0: 0, n1: 1, length: rl),
            NetEdge(line: "canyon", a0: 0, a1: cl, n0: 1, n1: 0, length: cl),
            NetEdge(line: "wash", a0: 0, a1: 350, n0: 2, n1: 3, length: 350),
        ])
        let b = RouteBuilder(network: net, trails: [ridge, canyon, wash])
        var alarms = 0
        for run in 0..<60 {
            seed = UInt64(5000 + run)
            var e = NavigationEngine(trail: loop)
            e.nearbyTrail = { p in b.nearestTrail(p) }
            if walk(&e, [P(0, 0), P(1000, 0)], step: 1.5, noise: 5, drift: 20).wentOff { alarms += 1 }
        }
        XCTAssertEqual(alarms, 0, "\(alarms) of 60 walks alarmed beside the parallel path")
        var e = NavigationEngine(trail: loop)
        e.nearbyTrail = { p in b.nearestTrail(p) }
        walk(&e, [P(0, 0), P(580, 0)])
        XCTAssertTrue(walk(&e, [P(580, 0), P(600, -30), P(950, -30)]).wentOff, "on the other path the whole way")
    }
}
