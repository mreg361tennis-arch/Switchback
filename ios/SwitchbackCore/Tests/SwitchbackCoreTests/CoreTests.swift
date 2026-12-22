import XCTest
@testable import SwitchbackCore

final class CoreTests: XCTestCase {
    let lat0 = 35.0
    func P(_ x: Double, _ y: Double) -> LonLat {
        Geo.offset(LonLat(-111.5, lat0), east: x, north: y)
    }

    func makeTrail(_ coords: [LonLat], type: RouteType, display: [[LonLat]]? = nil) -> Trail {
        let len = Geo.length(coords)
        let prof = stride(from: 0.0, through: len, by: max(1, len / 20)).map { ProfilePoint(distance: $0, elevation: 1000 + $0 * 0.1) }
        return Trail(id: "t", name: "Test Trail", subtitle: nil, source: "osm", parkId: nil, parkName: "Park",
                     areas: [], locality: nil, start: coords[0], routeKind: type.rawValue,
                     lengthM: type == .outAndBack ? 2 * len : len, oneWayM: len, gainM: 100, lossM: 0,
                     difficulty: .easy, minutes: 30, routeType: type, maxEleM: 1100, minEleM: 1000, startEleM: 1000,
                     coords: coords, display: display ?? [coords], profile: prof, bbox: [0, 0, 0, 0], downloadBytes: nil)
    }

    func testDistance() {
        XCTAssertEqual(Geo.distance(LonLat(0, 0), LonLat(0, 1)), 111_195, accuracy: 50)
        XCTAssertEqual(Geo.distance(P(0, 0), P(1000, 0)), 1000, accuracy: 1)
    }

    func testProjection() {
        let line = Polyline([P(0, 0), P(1000, 0)])
        let pr = line.project(P(400, 30))
        XCTAssertEqual(pr.distanceFromLine, 30, accuracy: 0.5)
        XCTAssertEqual(pr.along, 400, accuracy: 1)
        XCTAssertEqual(Geo.distance(line.point(at: 250), P(250, 0)), 0, accuracy: 0.5)
    }

    func testElevationTrackerIgnoresNoise() {
        var e = ElevationTracker(threshold: 3)
        for a in [100.0, 101, 99, 101, 100] { e.add(a) }
        XCTAssertEqual(e.gain, 0); XCTAssertEqual(e.loss, 0)
        for a in [104.0, 110, 108, 102] { e.add(a) }
        XCTAssertEqual(e.gain, 10, accuracy: 0.01)
        XCTAssertEqual(e.loss, 8, accuracy: 0.01)
    }

    func testTrackRecorderDropsBadFixes() {
        var r = TrackRecorder()
        let t0 = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(r.add(Fix(coord: P(0, 0), horizontalAccuracy: 5, timestamp: t0)))
        XCTAssertFalse(r.add(Fix(coord: P(2, 0), horizontalAccuracy: 5, timestamp: t0 + 2)))      // jitter
        XCTAssertFalse(r.add(Fix(coord: P(50, 0), horizontalAccuracy: 80, timestamp: t0 + 30)))   // inaccurate
        XCTAssertFalse(r.add(Fix(coord: P(500, 0), horizontalAccuracy: 5, timestamp: t0 + 31)))   // jump
        XCTAssertTrue(r.add(Fix(coord: P(20, 0), horizontalAccuracy: 5, timestamp: t0 + 20)))
        XCTAssertEqual(r.distance, 20, accuracy: 0.5)
    }

    func testOutAndBackNavigation() {
        let trail = makeTrail([P(0, 0), P(1000, 0)], type: .outAndBack)
        var nav = NavigationEngine(trail: trail)
        XCTAssertEqual(nav.route.length, 2000, accuracy: 1)
        let t0 = Date()
        nav.update(Fix(coord: P(0, 5), horizontalAccuracy: 5, timestamp: t0))
        XCTAssertEqual(nav.status, .onRoute)
        for (i, x) in stride(from: 100.0, through: 1000, by: 100).enumerated() {
            nav.update(Fix(coord: P(x, 3), horizontalAccuracy: 5, timestamp: t0 + Double(i * 60)))
        }
        XCTAssertEqual(nav.along, 1000, accuracy: 5)
        // walking back: progress keeps increasing, not snapping to the outbound leg
        for (i, x) in stride(from: 900.0, through: 600, by: -100).enumerated() {
            nav.update(Fix(coord: P(x, -3), horizontalAccuracy: 5, timestamp: t0 + 700 + Double(i * 60)))
        }
        XCTAssertEqual(nav.along, 1400, accuracy: 10)
        XCTAssertEqual(nav.distanceLeft, 600, accuracy: 10)
    }

    func testOffRouteNeedsTwoFixesAndRecovers() {
        let trail = makeTrail([P(0, 0), P(1000, 0)], type: .outAndBack)
        var nav = NavigationEngine(trail: trail)
        let t0 = Date()
        nav.update(Fix(coord: P(100, 0), horizontalAccuracy: 5, timestamp: t0))
        XCTAssertFalse(nav.update(Fix(coord: P(200, 70), horizontalAccuracy: 5, timestamp: t0 + 10)))
        XCTAssertEqual(nav.status, .onRoute)
        XCTAssertTrue(nav.update(Fix(coord: P(210, 80), horizontalAccuracy: 5, timestamp: t0 + 20)))
        XCTAssertEqual(nav.status, .offRoute)
        XCTAssertFalse(nav.update(Fix(coord: P(220, 90), horizontalAccuracy: 5, timestamp: t0 + 30)), "alert fires once")
        nav.update(Fix(coord: P(230, 20), horizontalAccuracy: 5, timestamp: t0 + 40))
        XCTAssertEqual(nav.status, .onRoute)
    }

    func testOffRouteIgnoresInaccurateFixes() {
        let trail = makeTrail([P(0, 0), P(1000, 0)], type: .loop)
        var nav = NavigationEngine(trail: trail)
        let t0 = Date()
        nav.update(Fix(coord: P(0, 0), horizontalAccuracy: 5, timestamp: t0))
        nav.update(Fix(coord: P(100, 200), horizontalAccuracy: 120, timestamp: t0 + 5))
        nav.update(Fix(coord: P(100, 200), horizontalAccuracy: 120, timestamp: t0 + 10))
        XCTAssertEqual(nav.status, .onRoute)
    }

    func testSpurOnDisplayCountsAsOnTrail() {
        let main = [P(0, 0), P(1000, 0)]
        let spur = [P(500, 0), P(500, 300)]
        let trail = makeTrail(main, type: .outAndBack, display: [main, spur])
        var nav = NavigationEngine(trail: trail)
        let t0 = Date()
        nav.update(Fix(coord: P(500, 0), horizontalAccuracy: 5, timestamp: t0))
        nav.update(Fix(coord: P(500, 200), horizontalAccuracy: 5, timestamp: t0 + 60))
        nav.update(Fix(coord: P(500, 250), horizontalAccuracy: 5, timestamp: t0 + 90))
        XCTAssertEqual(nav.status, .onRoute)
    }

    func testClimbLeftMatchesListedGainForOutAndBack() {
        // up 60 m with small 1 m wiggles, one way; listed round-trip gain = up + back up = 60 + 0
        let line = [P(0, 0), P(1000, 0)]
        var t = makeTrail(line, type: .outAndBack)
        t.profile = (0...100).map { i in ProfilePoint(distance: Double(i) * 10, elevation: 1000 + Double(i) * 0.6 + (i % 2 == 0 ? 0 : 1)) }
        let nav = NavigationEngine(trail: t)
        XCTAssertEqual(nav.climbLeft.gain, 60, accuracy: 4)   // wiggles ignored
        XCTAssertEqual(nav.climbLeft.loss, 60, accuracy: 4)
    }

    func testClimbLeft() {
        let trail = makeTrail([P(0, 0), P(1000, 0)], type: .loop)
        let nav = NavigationEngine(trail: trail)
        XCTAssertEqual(nav.climbLeft.gain, 100, accuracy: 1)
    }

    func testFilters() {
        var f = TrailFilter()
        let t = makeTrail([P(0, 0), P(3000, 0)], type: .outAndBack)  // 6000 m = 3.7 mi
        XCTAssertTrue(f.matches(t))
        f.lengths = [.from3to6]
        XCTAssertTrue(f.matches(t))
        f.lengths = [.under3]
        XCTAssertFalse(f.matches(t))
        f = TrailFilter(); f.routeTypes = [.loop]
        XCTAssertFalse(f.matches(t))
        f = TrailFilter(); f.gains = [.under500]       // 100 m = 328 ft
        XCTAssertTrue(f.matches(t))
    }

    func testSearch() {
        XCTAssertGreaterThan(Search.score("devils", name: "Devil's Bridge Trail", place: "Red Rock"), 0)
        XCTAssertGreaterThan(Search.score("island walnut", name: "Island Trail", place: "Walnut Canyon National Monument"), 0)
        XCTAssertEqual(Search.score("bell", name: "Devil's Bridge Trail", place: "Red Rock"), 0)
        XCTAssertGreaterThan(Search.score("sol", name: "Soldier Pass Trail", place: ""),
                             Search.score("pass", name: "Soldier Pass Trail", place: ""))
    }

    func testExactNameRanksFirst() {
        func t(_ n: String) -> Trail { var x = makeTrail([P(0, 0), P(100, 0)], type: .loop); x.name = n; x.id = n; return x }
        let r = Search.trails("Soldier Pass", in: [t("Soldier Pass Cave Trail"), t("Soldier Pass Road"), t("Soldier Pass Trail")])
        XCTAssertEqual(r.first?.name, "Soldier Pass Trail")
    }

    func testAreaEstimateSkipsMissingZoom15AndSplitsSources() throws {
        // average tile sizes from the Dec 22, 2026 data build
        let json = """
        {"base_avg_bytes":{"8":105448,"9":56573,"10":32928,"11":14874,"12":7671,"13":6116,"14":5726},
         "contour_avg_bytes":{"11":13759,"12":10078,"13":7369,"14":2555},
         "terrain_avg_bytes":{"8":82278,"9":71828,"10":57870,"11":129964,"12":115134,"13":100127}}
        """
        let stats = try JSONDecoder().decode(TileStats.self, from: Data(json.utf8))
        let e = TileMath.estimate(bbox: [-113.1, 33.35, -110.3, 35.95], zooms: 10...15, stats: stats)
        XCTAssertEqual(e.baseTiles, 25084)                       // zooms 10-14 only
        XCTAssertLessThan(e.totalBytes, 1_000_000_000)           // was 2.55 GB before the fix
        XCTAssertGreaterThan(e.terrainBytes, e.baseBytes)        // shading is most of it
        let small = TileMath.estimate(bbox: [-111.53, 35.15, -111.49, 35.19], zooms: 10...15, stats: stats)
        XCTAssertLessThan(small.baseTiles, 3000)
    }

    func testFormats() {
        XCTAssertEqual(Units.miles(1609.344 * 2.26), "2.3 mi")
        XCTAssertEqual(Units.duration(minutes: 95), "1 h 35 min")
        XCTAssertEqual(Units.pace(meters: 1609.344, seconds: 1200), "20:00 /mi")
    }

    func testGPXAndTiles() {
        let t = makeTrail([P(0, 0), P(1000, 0)], type: .loop)
        let g = GPX.trail(t)
        XCTAssertTrue(g.contains("<trkpt lat=\"35.000000\""))
        XCTAssertTrue(g.contains("<name>Test Trail</name>"))
        XCTAssertEqual(TileMath.tileCount(bbox: [-111.6, 35.1, -111.5, 35.2], zoom: 0), 1)
        XCTAssertGreaterThan(TileMath.estimateBytes(bbox: [-111.6, 35.1, -111.5, 35.2], zooms: 10...15, stats: nil), 0)
    }

    func testSplitAreaIntoDownloadParts() throws {
        let view = [-112.5, 34.3, -111.0, 35.6]   // about 137 x 144 km around Sedona and Flagstaff
        let whole = TileMath.estimate(bbox: view, zooms: 10...15, stats: nil)
        XCTAssertGreaterThan(whole.baseTiles, 3000)
        let parts = try XCTUnwrap(TileMath.split(bbox: view, zooms: 10...15, stats: nil, maxTiles: 3000, maxBytes: 50_000_000))
        XCTAssertGreaterThan(parts.count, 1)
        for p in parts {
            let e = TileMath.estimate(bbox: p, zooms: 10...15, stats: nil)
            XCTAssertLessThanOrEqual(e.baseTiles, 3000)
            XCTAssertLessThanOrEqual(e.baseBytes, 50_000_000)
        }
        // the parts cover the whole view with no gaps
        let area = parts.reduce(0) { $0 + ($1[2] - $1[0]) * ($1[3] - $1[1]) }
        XCTAssertEqual(area, (view[2] - view[0]) * (view[3] - view[1]), accuracy: 1e-9)
        XCTAssertEqual(parts.map { $0[0] }.min()!, view[0], accuracy: 1e-12)
        XCTAssertEqual(parts.map { $0[3] }.max()!, view[3], accuracy: 1e-12)
        // a small view is one part
        XCTAssertEqual(TileMath.split(bbox: [-111.80, 34.85, -111.75, 34.90], zooms: 10...15, stats: nil,
                                      maxTiles: 3000, maxBytes: 50_000_000)?.count, 1)
    }

    func testTurnCuesInWalkingOrder() {
        var t = makeTrail([P(0, 0), P(1000, 0)], type: .outAndBack)
        t.junctions = [Junction(along: 300, turn: -30, names: "Brins Mesa Trail"), Junction(along: 600, turn: 90, names: "")]
        let cues = TurnCues.build(for: t)
        XCTAssertEqual(cues.map(\.kind), [.slightLeft, .right, .turnAround, .left, .slightRight, .finish])
        XCTAssertEqual(cues.map { Int($0.along.rounded()) }, [300, 600, 1000, 1400, 1700, 2000])
        XCTAssertEqual(cues[0].spoken(distance: 91.44), "In 300 ft, keep left on Test Trail")
        XCTAssertEqual(cues[0].spoken(distance: 10), "Keep left on Test Trail")
        XCTAssertEqual(TurnCues.next(cues, after: 0)?.along, 300)
        XCTAssertEqual(TurnCues.next(cues, after: 305)?.along, 300)   // just passed: still shown briefly
        XCTAssertEqual(TurnCues.next(cues, after: 320)?.along, 600)
        let loop = makeTrail([P(0, 0), P(500, 0), P(500, 500), P(0, 0)], type: .loop)
        XCTAssertEqual(TurnCues.build(for: loop).map(\.kind), [.finish])
        XCTAssertEqual(Units.shortDistance(1000), "0.6 mi")
    }

    func testSunsetSedonaAndFinish() throws {
        let tz = TimeZone(identifier: "America/Phoenix")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let day = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 9))!
        let set = try XCTUnwrap(Sun.sunset(on: day, lat: 34.87, lon: -111.76, timeZone: tz))
        let c = cal.dateComponents([.day, .hour, .minute], from: set)
        XCTAssertEqual(c.day, 22)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        XCTAssertTrue((17 * 60 + 15)...(17 * 60 + 40) ~= minutes, "sunset \(c)")
        // 2 km left at 1 m/s plus 100 m climb: 2000 s + 600 s
        XCTAssertEqual(FinishEstimate.secondsLeft(distanceLeft: 2000, climbLeft: 100, distanceSoFar: 1200, movingSeconds: 1200), 2600, accuracy: 1)
        let prof = [ProfilePoint(distance: 0, elevation: 1000), ProfilePoint(distance: 200, elevation: 1000),
                    ProfilePoint(distance: 400, elevation: 1060), ProfilePoint(distance: 600, elevation: 1060)]
        XCTAssertEqual(ProfileMath.grade(prof, at: 300), 0.30, accuracy: 0.01)
        XCTAssertEqual(ProfileMath.steepStretches(prof, threshold: 0.15).count, 1)
    }

    func testDecodeBundle() throws {
        let json = """
        {"schema":1,"region":{"id":"r","name":"R","bbox":[0,0,1,1]},"built_at":"2026-12-22T00:00:00Z",
         "trails":[{"id":"a","name":"Island Trail","key":"island","source":"osm","official":{},"park_id":"p","park_name":"Walnut Canyon",
           "areas":["Walnut Canyon"],"start":[-111.5,35.1],"route_kind":"lollipop","length_m":1500,"one_way_m":1500,
           "gain_m":60,"difficulty":"easy","minutes":35,"route_type":"loop","loss_m":60,"max_ele_m":2040,"min_ele_m":1980,
           "start_ele_m":2040,"coords":[[-111.5,35.1],[-111.49,35.1]],"display":[[[-111.5,35.1],[-111.49,35.1]]],
           "profile":[[0,2040],[1500,2040]],"bbox":[-111.5,35.1,-111.49,35.1],"download_bytes":1234,"junctions":[[250.5,-32,"Rim Trail"]]}],
         "parks":[{"id":"p","name":"Walnut Canyon","designation":"National Monument","protect_class":"3","website":"",
           "bbox":[0,0,1,1],"area_km2":14.5,"outline":{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]},
           "trail_ids":["a"],"download_bytes":null}],
         "trailheads":[{"name":null,"coord":[-111.5,35.1]}],"tiles":{}}
        """
        let b = try RegionBundle.decode(Data(json.utf8))
        XCTAssertEqual(b.trails.first?.routeType, .loop)
        XCTAssertEqual(b.parks.first?.outline.polygons.first?.first?.count, 4)
        XCTAssertNil(b.parks.first?.downloadBytes)
        XCTAssertEqual(b.trails.first?.junctions?.first?.names, "Rim Trail")
    }
}
