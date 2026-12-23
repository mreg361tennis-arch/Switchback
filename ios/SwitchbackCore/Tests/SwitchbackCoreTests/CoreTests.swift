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

    func testTurningBackEarlyCountsDownToTheStart() {
        let trail = makeTrail([P(0, 0), P(1000, 0)], type: .outAndBack)
        var nav = NavigationEngine(trail: trail)
        let t0 = Date()
        for (i, x) in stride(from: 0.0, through: 600, by: 100).enumerated() {
            nav.update(Fix(coord: P(x, 3), horizontalAccuracy: 5, timestamp: t0 + Double(i * 60)))
        }
        XCTAssertEqual(nav.distanceLeft, 1400, accuracy: 10)
        // turns round at 600 m, short of the far end
        for (i, x) in stride(from: 500.0, through: 200, by: -100).enumerated() {
            nav.update(Fix(coord: P(x, -3), horizontalAccuracy: 5, timestamp: t0 + 600 + Double(i * 60)))
        }
        XCTAssertTrue(nav.turnedBackEarly)
        XCTAssertEqual(nav.distanceLeft, 200, accuracy: 15)
    }

    func testJoiningPartwayTracksRoutePositionNotDistanceWalked() {
        let trail = makeTrail([P(0, 0), P(1000, 0)], type: .outAndBack)
        var nav = NavigationEngine(trail: trail)
        let t0 = Date()
        // started in the car park 500 m away: no position on the route yet
        nav.update(Fix(coord: P(500, 500), horizontalAccuracy: 5, timestamp: t0))
        XCTAssertEqual(nav.along, 0)
        // reaches the trail 700 m in
        nav.update(Fix(coord: P(700, 2), horizontalAccuracy: 5, timestamp: t0 + 600))
        XCTAssertEqual(nav.along, 700, accuracy: 5)
        XCTAssertEqual(nav.distanceLeft, 1300, accuracy: 5)
        // a detour comes back 400 m further along, beyond the search window
        nav.update(Fix(coord: P(750, 150), horizontalAccuracy: 5, timestamp: t0 + 700))
        nav.update(Fix(coord: P(1000, 300), horizontalAccuracy: 5, timestamp: t0 + 800))
        nav.update(Fix(coord: P(1000, 300), horizontalAccuracy: 5, timestamp: t0 + 810))
        nav.update(Fix(coord: P(995, 3), horizontalAccuracy: 5, timestamp: t0 + 900))
        XCTAssertGreaterThan(nav.along, 950)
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
        XCTAssertEqual(Units.shortDuration(minutes: 93), "1h 33m")
        XCTAssertEqual(Units.shortDuration(minutes: 645), "10h 45m")
        XCTAssertEqual(Units.shortDuration(minutes: 45), "45m")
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
        let rise = try XCTUnwrap(Sun.sunrise(on: day, lat: 34.87, lon: -111.76, timeZone: tz))
        let r = cal.dateComponents([.day, .hour, .minute], from: rise)
        XCTAssertEqual(r.day, 22)
        XCTAssertTrue((7 * 60 + 15)...(7 * 60 + 45) ~= (r.hour ?? 0) * 60 + (r.minute ?? 0), "sunrise \(r)")
        // 2 km left at 1 m/s plus 100 m climb at 30 min per 1,000 ft: 2000 s + 591 s
        XCTAssertEqual(FinishEstimate.secondsLeft(distanceLeft: 2000, climbLeft: 100, distanceSoFar: 1200, movingSeconds: 1200), 2591, accuracy: 1)
        // before 10 minutes of walking, the 2 mph hiking pace
        XCTAssertEqual(FinishEstimate.secondsLeft(distanceLeft: 1609.344, climbLeft: 0, distanceSoFar: 100, movingSeconds: 60), 1800, accuracy: 1)
        // Soldier Pass Trail, 3.6 mi and 465 ft: 1.8 h + 14 min = about 2 h 2 min (0.4.1 said 1 h 16 min)
        XCTAssertEqual(HikingPace.minutes(lengthM: 3.6 * 1609.344, gainM: 465 / 3.28084), 122)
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

    // MARK: live speed

    private func simWalk(filter: Double = 0) -> [SimWalk.Reading] {
        let route = (0...300).map { P(Double($0) * 5, sin(Double($0) / 20) * 30) }   // 1.5 km, gently winding
        return SimWalk.filtered(SimWalk.readings(route: route, joinAlong: 300, start: Date(timeIntervalSince1970: 1_000_000)), filter: filter)
    }

    /// Replays the walk second by second and returns (phase, true speed, shown speed) for every second.
    private func replay(_ rs: [SimWalk.Reading], all: [SimWalk.Reading], window: TimeInterval = SpeedMeter.speedWindow) -> [(Int, Double, Double?)] {
        var m = SpeedMeter()
        var next = 0
        var out: [(Int, Double, Double?)] = []
        for r in all {
            while next < rs.count, rs[next].t <= r.t { m.add(rs[next].fix); next += 1 }
            out.append((r.phase, r.trueSpeed, m.speed(window: window, now: r.fix.timestamp)))
        }
        return out
    }

    func testLiveSpeedLikeASpeedometer() {
        let all = simWalk()
        let rows = replay(all, all: all)
        // steady phases with the phone's own speed: within 0.25 m/s (about 0.6 mph) nearly every second
        for phase in [2, 6] {
            let r = rows.filter { $0.0 == phase }.dropFirst(4)
            let ok = r.filter { abs(($0.2 ?? -9) - $0.1) <= 0.25 }.count
            XCTAssertGreaterThanOrEqual(Double(ok) / Double(r.count), 0.95, "phase \(phase)")
        }
        // responds fast: within 4 s of speeding up from 0.8 to 1.6 m/s it reads over 1.3
        let up = rows.firstIndex { $0.0 == 2 }!
        XCTAssertGreaterThan(rows[up + 4].2 ?? 0, 1.3)
        // standing still shows a dash within 4 s, every second after
        let stop = rows.filter { $0.0 == 4 }
        XCTAssertTrue(stop.dropFirst(4).allSatisfy { SpeedMeter.isStopped($0.2) })
        // phone gives no speed: the 10 s position fallback stays within 0.5 m/s once it has 10 s of readings
        let fb = rows.filter { $0.0 == 5 }.dropFirst(12)
        XCTAssertGreaterThanOrEqual(Double(fb.filter { abs(($0.2 ?? -9) - 1.2) <= 0.5 }.count) / Double(fb.count), 0.85)
        // how noisy each choice is, in the test log
        let phase5Start = all.first(where: { $0.phase == 5 })!.t
        func rmsWithoutPhoneSpeed(_ w: TimeInterval) -> Double {
            var m = SpeedMeter(); var errs: [Double] = []
            for r in all where r.phase == 5 {
                var f = r.fix; f.speed = -1; m.add(f)
                if r.t > phase5Start + 12, let v = m.speed(window: w, fallback: w, now: f.timestamp) { errs.append(v - 1.2) }
            }
            return (errs.map { $0 * $0 }.reduce(0, +) / Double(max(1, errs.count))).squareRoot()
        }
        let steady = rows.filter { $0.0 == 2 || $0.0 == 6 }.compactMap { r in r.2.map { ($0 - r.1) * ($0 - r.1) } }
        let rmsPhone = (steady.reduce(0, +) / Double(max(1, steady.count))).squareRoot()
        print(String(format: "SPEED rms error: phone speed over 3 s %.2f m/s; position over 3 s %.2f m/s; position over 10 s %.2f m/s",
                     rmsPhone, rmsWithoutPhoneSpeed(3), rmsWithoutPhoneSpeed(10)))
        // pace keeps a 20 s average: steadier than speed
        XCTAssertEqual(SpeedMeter.paceText(0.76), "35:18")
        XCTAssertEqual(SpeedMeter.mphText(0.76), "1.7")
        XCTAssertEqual(SpeedMeter.mphText(0.1), "–")
        XCTAssertEqual(SpeedMeter.paceText(nil), "–")
    }

    func testThreeMetreFilterStopsAndModeSwitchAddsNoFalseDistance() {
        let all = simWalk()
        // with the 3 m filter (map off screen), no readings arrive while standing: the stop timeout shows the dash
        let sparse = SimWalk.filtered(all, filter: 3)
        let rows = replay(sparse, all: all)
        let stop = rows.filter { $0.0 == 4 }
        XCTAssertTrue(stop.dropFirst(Int(SpeedMeter.stoppedAfter) + 2).allSatisfy { SpeedMeter.isStopped($0.2) })
        // switching between one reading a second and the 3 m filter mid-walk: same distance within 3%
        var a = TrackRecorder(), b = TrackRecorder()
        for r in all { a.add(r.fix) }
        var mapOn = true
        var lastSent: LonLat?
        for r in all {
            if r.t % 50 == 0 { mapOn.toggle() }
            if !mapOn, let l = lastSent, Geo.distance(l, r.fix.coord) < 3 { continue }
            b.add(r.fix); lastSent = r.fix.coord
        }
        XCTAssertEqual(b.distance, a.distance, accuracy: a.distance * 0.03)
        // the true distance walked on the trail plus the 40 m approach
        let truth = SimWalk.phases.reduce(0.0) { $0 + Double($1.seconds) * $1.speed }
        XCTAssertEqual(a.distance, truth, accuracy: truth * 0.08, "recorded \(a.distance) vs \(truth)")
        // standing still for 40 s at one reading a second adds almost nothing
        var c = TrackRecorder()
        for r in all where r.phase >= 3 && r.phase <= 4 { c.add(r.fix) }
        let walked = Double(SimWalk.phases[3].seconds) * SimWalk.phases[3].speed
        XCTAssertLessThan(c.distance - walked, 8, "standing still added distance")
        print("SPEED recorded \(Int(a.distance)) m vs walked \(Int(truth)) m; with map switching \(Int(b.distance)) m")
    }

    func testRemainingTimeAndFreeHikeSunset() {
        XCTAssertNil(TimeLeft.seconds(distanceLeft: 1000, distanceSoFar: 20, movingSeconds: 30))
        XCTAssertEqual(TimeLeft.seconds(distanceLeft: 1000, distanceSoFar: 600, movingSeconds: 600)!, 1000, accuracy: 0.1)
        let s = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(FreeHikeSunset.backBy(now: s.addingTimeInterval(3600), started: s), s.addingTimeInterval(7200))
    }

    func testMergedSpellingStillFoundAndCityState() {
        var t = makeTrail([P(0, 0), P(1000, 0)], type: .loop)
        t.name = "Soldier Pass Trail"; t.aka = ["Solider Pass Trail"]; t.city = "Sedona"; t.state = "AZ"
        XCTAssertEqual(Search.trails("solider pass", in: [t]).count, 1)
        XCTAssertEqual(Search.trails("soldier pass", in: [t]).count, 1)
        XCTAssertEqual(t.cityState, "Sedona, AZ")
        XCTAssertTrue(t.placeLine.hasSuffix("Sedona, AZ"))
    }

    func testTrailSplitsParseChainAndTrail() throws {
        let hits = TrailSplits.hits(Data(#"{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Point","coordinates":[-83.5,35.6]},"properties":{"osm_relation_id":123,"name":"Alum Cave","distance_m":7400,"ascent_m":700}},{"properties":{"name":""}}]}"#.utf8))
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].relationId, 123)
        XCTAssertEqual(hits[0].point, LonLat(-83.5, 35.6))
        // three parts out of order, one reversed
        let a = [LonLat(0, 0), LonLat(0.001, 0)], b = [LonLat(0.002, 0), LonLat(0.001, 0)], c = [LonLat(0.002, 0), LonLat(0.004, 0)]
        let rel = #"{"type":"Feature","geometry":{"type":"MultiLineString","coordinates":[[[0.002,0],[0.001,0]],[[0.002,0],[0.004,0]],[[0,0],[0.001,0]]]},"properties":{}}"#
        let parts = TrailSplits.parts(Data(rel.utf8))
        XCTAssertEqual(parts.count, 3)
        let line = TrailSplits.chain([b, c, a])
        XCTAssertEqual(line.count, 4)
        XCTAssertEqual(Geo.length(line), Geo.distance(LonLat(0, 0), LonLat(0.004, 0)), accuracy: 1)
        let t = try XCTUnwrap(TrailSplits.trail(hit: hits[0], line: line, ascent: 100))
        XCTAssertEqual(t.routeType, RouteType.outAndBack)
        XCTAssertEqual(t.gainM, 200)
        XCTAssertEqual(t.external, "trailsplits")
    }

    func testBusynessHolidaysAndShape() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Phoenix")!
        func d(_ y: Int, _ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day, hour: 12))! }
        XCTAssertTrue(Busyness.isHolidayOrBreak(d(2026, 12, 25), calendar: cal))
        XCTAssertTrue(Busyness.isHolidayOrBreak(d(2026, 7, 3), calendar: cal))    // Friday before July 4 (Saturday)
        XCTAssertTrue(Busyness.isHolidayOrBreak(d(2026, 11, 26), calendar: cal))  // Thanksgiving 2026
        XCTAssertTrue(Busyness.isHolidayOrBreak(d(2026, 9, 7), calendar: cal))    // Labor Day 2026
        XCTAssertFalse(Busyness.isHolidayOrBreak(d(2026, 10, 7), calendar: cal))
        let rise = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 7, minute: 30))!
        let set = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 17, minute: 25))!
        let sat = Busyness.estimate(day: d(2026, 12, 26), calendar: cal, sunrise: rise, sunset: set, popularity: 1)
        XCTAssertTrue([10, 11].contains(sat.max(by: { $0.score < $1.score })?.hour ?? 0))
        XCTAssertEqual(sat.first(where: { $0.hour == 11 })?.level, .busy)
        XCTAssertEqual(sat.first?.level, .quiet)
        let wet = Busyness.estimate(day: d(2026, 12, 26), calendar: cal, sunrise: rise, sunset: set, popularity: 1, rain: [11: 1])
        XCTAssertLessThan(wet.first(where: { $0.hour == 11 })!.score, sat.first(where: { $0.hour == 11 })!.score)
        let tue = Busyness.estimate(day: d(2026, 10, 6), calendar: cal, sunrise: rise, sunset: set, popularity: 0.2)
        XCTAssertTrue(tue.allSatisfy { $0.level == .quiet })
    }

    func testHikeMessageShuttleAndLandmarks() throws {
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        let msg = HikeMessage.text(trail: "Hangover Trail", start: start, backBy: start.addingTimeInterval(3 * 3600),
                                   location: LonLat(-111.75, 34.88), trailhead: LonLat(-111.74, 34.87),
                                   timeZone: TimeZone(identifier: "America/Phoenix")!)
        XCTAssertTrue(msg.contains("I'm hiking Hangover Trail"))
        XCTAssertTrue(msg.contains("ll=34.88000,-111.75000"))
        XCTAssertTrue(msg.contains("not live tracking"))
        XCTAssertEqual(SedonaShuttle.stop(names: ["Soldiers Pass Trailhead"]), "Soldier Pass")
        XCTAssertNil(SedonaShuttle.stop(names: ["Hangover Trail", ""]))
        let json = #"{"landmarks":[[250.5,"viewpoint","",-111.8,34.87]],"parking":{"name":"Lot","coord":[-111.8,34.86],"dist_m":120}}"#
        struct Probe: Decodable { var landmarks: [Landmark]; var parking: TrailParking }
        let p = try JSONDecoder().decode(Probe.self, from: Data(json.utf8))
        XCTAssertEqual(p.landmarks[0].title, "Viewpoint")
        XCTAssertEqual(p.parking.distM, 120)
    }

    func testRatingReadFromGoogleAndAllTrailsPageText() {
        let g = PageRatingText.read("Soldier Pass Trailhead\n4.9\n(20)\nHiking area")
        XCTAssertEqual(g?.rating, 4.9); XCTAssertEqual(g?.count, 20)
        let a = PageRatingText.read("Soldier Pass Trail\nModerate • 4.7(6,395)\nRed Rock")
        XCTAssertEqual(a?.rating, 4.7); XCTAssertEqual(a?.count, 6395)
        let b = PageRatingText.read("4.7\n\n6,395 reviews")
        XCTAssertEqual(b?.rating, 4.7); XCTAssertEqual(b?.count, 6395)
        let c = PageRatingText.read("Moderate · 4.7 ★★★★★ 6,395 reviews")
        XCTAssertEqual(c?.count, 6395)
        XCTAssertNil(PageRatingText.read("Length 3.6 mi Elevation gain 465 ft"))
    }
}

final class AltitudeSmootherTests: XCTestCase {
    func testGPSAloneSmoothsAndHoldsStill() {
        var a = AltitudeSmoother()
        let t0 = Date()
        XCTAssertNil(a.text(now: t0))
        a.add(altitude: 1378, verticalAccuracy: 100, at: t0)       // too rough: ignored
        XCTAssertNil(a.text(now: t0))
        a.add(altitude: 1378, verticalAccuracy: 5, at: t0)         // 4,520.98 ft
        XCTAssertEqual(a.text(now: t0), "4,521 ft")
        // standing still with a wobble of half a metre: the number doesn't change (GPS alone moves in 3 ft steps)
        for i in 1..<20 { a.add(altitude: 1378 + (i % 2 == 0 ? 0.5 : -0.5), verticalAccuracy: 5, at: t0 + Double(i)) }
        XCTAssertEqual(a.text(now: t0 + 20), "4,521 ft")
        // rough readings: "~"
        for i in 20..<60 { a.add(altitude: 1378, verticalAccuracy: 30, at: t0 + Double(i)) }
        XCTAssertTrue(a.isRough)
        XCTAssertTrue(a.text(now: t0 + 60)?.hasPrefix("~") ?? false)
        XCTAssertNil(a.text(now: t0 + 59 + 121))
    }

    func testBarometerCountsAFootAtATime() {
        var a = AltitudeSmoother()
        let t0 = Date()
        a.add(altitude: 1378, verticalAccuracy: 5, at: t0)          // 4,521 ft
        a.addBarometer(relative: 0, at: t0)
        XCTAssertTrue(a.usesBarometer)
        a.addBarometer(relative: 0.31, at: t0 + 1)                  // +1.0 ft
        XCTAssertEqual(a.text(now: t0 + 1), "4,522 ft")
        a.addBarometer(relative: 0.35, at: t0 + 2)                  // +0.15 ft more: no change
        XCTAssertEqual(a.text(now: t0 + 2), "4,522 ft")
        a.addBarometer(relative: 0.62, at: t0 + 3)                  // +2.0 ft from the start
        XCTAssertEqual(a.text(now: t0 + 3), "4,523 ft")
    }
}

final class AllTrailsFiguresTests: XCTestCase {
    func testImperialPage() throws {
        let f = try XCTUnwrap(AllTrailsFigures.read("Cathedral Rock Trail Moderate • 4.8(12,345) Length 1.2 mi Elevation gain 741 ft Route type Out & back Est. 1h 4m"))
        XCTAssertEqual(f.difficulty, "Moderate")
        XCTAssertEqual(f.miles ?? 0, 1.2, accuracy: 0.001)
        XCTAssertEqual(f.gainFeet ?? 0, 741, accuracy: 0.1)
        XCTAssertEqual(f.routeType, "Out & back")
        XCTAssertEqual(f.time, "1h 4m")
        XCTAssertEqual(f.line, "Moderate · 1.2 mi · 741 ft gain · 1h 4m · Out & back")
    }
    func testMetricPageAndRange() throws {
        let f = try XCTUnwrap(AllTrailsFigures.read("Difficulty: Hard Length 6.4 km Elevation gain 1,293 m Route type Loop Estimated time 2–2.5 hr"))
        XCTAssertEqual(f.difficulty, "Hard")
        XCTAssertEqual(f.miles ?? 0, 3.977, accuracy: 0.01)
        XCTAssertEqual(f.gainFeet ?? 0, 4242, accuracy: 1)
        XCTAssertEqual(f.routeType, "Loop")
        XCTAssertEqual(f.time, "2–2.5 hr")
    }
    func testNothingReadableIsNil() {
        XCTAssertNil(AllTrailsFigures.read("A lovely hike with great views. Moderate effort."))
    }
}

extension CoreTests {
    /// At the trailhead of a loop or an out-and-back, Start places her at the beginning, never the finish.
    func testFirstFixAtTrailheadIsTheStart() {
        let loop = makeTrail([P(0, 0), P(500, 0), P(500, 500), P(0, 500), P(0, 0)], type: .loop)
        let oab = makeTrail([P(0, 0), P(1000, 0)], type: .outAndBack)
        for t in [loop, oab] {
            for (dx, dy) in [(3.0, 2.0), (-4.0, 1.0), (1.0, -5.0), (0.0, 0.0), (-2.0, -3.0)] {
                var nav = NavigationEngine(trail: t)
                nav.update(Fix(coord: P(dx, dy), horizontalAccuracy: 5, timestamp: Date()))
                XCTAssertLessThan(nav.along, 20, "\(t.routeType) started at \(nav.along) m for a fix at (\(dx), \(dy))")
                XCTAssertGreaterThan(nav.distanceLeft, nav.route.length - 25)
            }
        }
    }
}

extension CoreTests {
    /// A made-up out-and-back export shaped like AllTrails' GPX Track: one track, elevation on every point,
    /// names in CDATA, the way back the same as the way out.
    func makeGPX(points: [LonLat], eles: [Double], creator: String = "AllTrails.com", route: Bool = false) -> Data {
        let tag = route ? "rtept" : "trkpt"
        let body = zip(points, eles).map { p, e in
            String(format: "<%@ lat=\"%.5f\" lon=\"%.5f\"><ele>%.1f</ele></%@>", tag, p.lat, p.lon, e, tag)
        }.joined(separator: "\n")
        let wrapOpen = route ? "<rte><name><![CDATA[Test Peak via Test Trail]]></name>" : "<trk><name><![CDATA[Test Peak via Test Trail]]></name><trkseg>"
        let wrapClose = route ? "</rte>" : "</trkseg></trk>"
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="\(creator)" xmlns="http://www.topografix.com/GPX/1/1">
        <metadata><name><![CDATA[Test Peak via Test Trail]]></name></metadata>
        \(wrapOpen)
        \(body)
        \(wrapClose)
        </gpx>
        """.utf8)
    }

    func testGPXOutAndBackImport() {
        let out = (0...200).map { P(Double($0) * 10, 0) }                    // 2 km out
        var outEle: [Double] = []
        for i in 0...200 {   // 200 m up, with ±1.5 m noise
            let noise: Double = i % 2 == 0 ? 1.5 : -1.5
            outEle.append(1000.0 + Double(i) + noise)
        }
        let pts: [LonLat] = out + Array(out.reversed().dropFirst())
        let eles: [Double] = outEle + Array(outEle.reversed().dropFirst())
        guard let f = GPXFile.parse(makeGPX(points: pts, eles: eles)) else { return XCTFail("not parsed") }
        XCTAssertEqual(f.name, "Test Peak via Test Trail")
        XCTAssertTrue(f.fromAllTrails)
        XCTAssertFalse(f.isRouteOnly)
        XCTAssertEqual(f.points.count, 401)
        guard let t = GPXImport.makeTrail(f, id: "import-x") else { return XCTFail("no trail") }
        XCTAssertEqual(t.routeType, RouteType.outAndBack)
        XCTAssertEqual(t.oneWayM, 2000, accuracy: 30)
        XCTAssertEqual(t.lengthM, 4000, accuracy: 60)
        // 200 m up and 200 m back down; the ±1.5 m noise mustn't add climb
        XCTAssertEqual(t.gainM, 400, accuracy: 40)
        XCTAssertTrue(t.isImported && t.isFromAllTrails)
        XCTAssertEqual(t.source, "alltrails")
    }

    func testGPXPointToPointAndRouteOnly() {
        let pts = (0...100).map { P(Double($0) * 20, Double($0) * 5) }
        let eles = pts.map { _ in 1500.0 }
        guard let f = GPXFile.parse(makeGPX(points: pts, eles: eles, creator: "Other app")),
              let t = GPXImport.makeTrail(f, id: "import-y") else { return XCTFail("no trail") }
        XCTAssertEqual(t.routeLabel, "Point to point")
        XCTAssertFalse(t.isFromAllTrails)
        let few = GPXFile.parse(makeGPX(points: Array(pts.prefix(6)), eles: Array(eles.prefix(6)), route: true))
        XCTAssertEqual(few?.isRouteOnly, true)
        XCTAssertNil(GPXFile.parse(Data("not xml".utf8)))
    }
}
