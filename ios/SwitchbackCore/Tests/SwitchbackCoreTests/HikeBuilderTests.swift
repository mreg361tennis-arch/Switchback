import XCTest
@testable import SwitchbackCore

/// Building a hike for a page's name on our own trails. Names and figures are made up.
///
///   Ridge Trail  (0,0) east to (1000,0), north to (1000,1000), climbing 1000 -> 1200 m
///   Canyon Trail (1000,1000) west to (0,1000), south to (0,0)
///   Middle Trail (500,0) north to (500,1000), flat
///   Ridge Trailhead at (0,0); Eagle Point, a viewpoint, at (500,1000)
final class HikeBuilderTests: XCTestCase {
    func P(_ x: Double, _ y: Double) -> LonLat { Geo.offset(LonLat(-111.76, 34.9), east: x, north: y) }
    func trail(_ id: String, _ name: String, _ pts: [LonLat], ele: (Double) -> Double) -> Trail {
        let len = Geo.length(pts)
        let prof = stride(from: 0.0, through: len, by: 10).map { ProfilePoint(distance: $0, elevation: ele($0)) }
        return Trail(id: id, name: name, subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                     start: pts[0], routeKind: "osm", lengthM: 2 * len, oneWayM: len, gainM: 0, lossM: 0,
                     difficulty: .easy, minutes: 10, routeType: .outAndBack, maxEleM: 0, minEleM: 0, startEleM: 0, coords: pts,
                     display: [pts], profile: prof, bbox: [0, 0, 0, 0], downloadBytes: nil)
    }
    func builder(names: [String: String] = [:], routes: [OsmRoute] = [], cutAt: [Place] = []) -> RouteBuilder {
        let ridge = trail("ridge", names["ridge"] ?? "Ridge Trail", [P(0, 0), P(1000, 0), P(1000, 1000)]) { 1000 + $0 * 0.1 }
        let canyon = trail("canyon", names["canyon"] ?? "Canyon Trail", [P(1000, 1000), P(0, 1000), P(0, 0)]) { 1200 - $0 * 0.1 }
        let middle = trail("middle", names["middle"] ?? "Middle Trail", [P(500, 0), P(500, 1000)]) { _ in 1050 }
        let net = TrailNetwork(nodes: [P(0, 0), P(500, 0), P(1000, 1000), P(500, 1000)], connectors: [], edges: [
            NetEdge(line: "ridge", a0: 0, a1: 500, n0: 0, n1: 1, length: 500),
            NetEdge(line: "ridge", a0: 500, a1: 2000, n0: 1, n1: 2, length: 1500),
            NetEdge(line: "canyon", a0: 0, a1: 500, n0: 2, n1: 3, length: 500),
            NetEdge(line: "canyon", a0: 500, a1: 2000, n0: 3, n1: 0, length: 1500),
            NetEdge(line: "middle", a0: 0, a1: 1000, n0: 1, n1: 3, length: 1000),
        ])
        return RouteBuilder(network: net, trails: [ridge, canyon, middle], routes: routes, places: cutAt)
    }
    lazy var places = [Place(name: "Ridge Trailhead", kind: "trailhead", coord: P(0, 0)),
                       Place(name: "Eagle Point", kind: "viewpoint", coord: P(500, 1000))]
    func page(_ name: String, _ m: Double, _ type: String, feet: Double? = nil) -> AllTrailsPage {
        AllTrailsPage(name: name, miles: m / 1609.344, gainFeet: feet, routeType: type, near: nil, region: nil, url: "x")
    }

    func testALoopTheNameGivesIsBuilt() {
        let r = HikeBuilder.build(page("Ridge and Canyon Loop", 4000, "Loop", feet: 656), at: P(0, 0), places: places, builder: builder(), id: "b")
        // 0.7.5: no start is named, so the one loop through both trails is a best guess, not the hike
        XCTAssertEqual(r.filter(\.fits).count, 0, "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare) })")
        XCTAssertTrue(r[0].trail.matchNote?.contains("our best guess") == true)
        XCTAssertNotNil(HikeBuilder.bestGuess(r, near: P(0, 0)))
        XCTAssertTrue(r.allSatisfy(\.loopStartUnknown))
        XCTAssertEqual(HikeBuilder.loopsWithoutStart, .bestGuess)   // Sharon's switch, as set now
        let t = r[0].trail
        XCTAssertEqual(t.lengthM, 4000, accuracy: 5)
        XCTAssertEqual(t.subtitle, "Built to match")
        XCTAssertTrue(t.matchNote?.hasPrefix("Built to match, not verified") == true)
        XCTAssertFalse(t.matchNote?.contains("Matched") == true)
    }

    func testOutAndBackToANamedPlaceWithAnUnnamedApproach() {
        // the first 500 m is on Ridge Trail, which the name doesn't give: an approach, the rest is Middle Trail
        let r = HikeBuilder.build(page("Eagle Point via Middle Trail", 3000, "Out & back"), at: P(0, 0), places: places, builder: builder(), id: "b")
        XCTAssertTrue(r.first?.fits == true, "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare) })")
        XCTAssertEqual(r.first?.trail.lengthM ?? 0, 3000, accuracy: 5)
        XCTAssertTrue(r.first?.trail.matchNote?.contains("turning around at Eagle Point") == true)
    }

    func testARouteRelationCountsAsNamed() {
        let loop = [P(0, 0), P(1000, 0), P(1000, 1000), P(0, 1000), P(0, 0)]
        let rel = OsmRoute(id: "osmr1", name: "Great Circle Route", lengthM: 4000, start: P(0, 0), end: P(0, 0), line: loop)
        let r = HikeBuilder.build(page("Great Circle Route", 4000, "Loop"), at: P(0, 0), places: places, builder: builder(routes: [rel]), id: "b")
        XCTAssertTrue(r.first?.fits == true, "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare) })")
    }

    func testNothingFitsWhenTheNameIsntOurs() {
        XCTAssertTrue(HikeBuilder.build(page("Lost Lake Loop", 4000, "Loop"), at: P(0, 0), places: places, builder: builder(), id: "b").isEmpty)
    }

    func testDistanceOrClimbOffIsNotAFit() {
        let r = HikeBuilder.build(page("Ridge and Canyon Loop", 4000, "Loop", feet: 2000), at: P(0, 0), places: places, builder: builder(), id: "b")
        XCTAssertFalse(r.contains(where: \.fits))
    }

    func testNameVariants() {
        let pw = HikeBuilder.pageWords("Tea Cup Trail to Sugar Loaf")
        XCTAssertNotNil(HikeBuilder.accounts("Teacup Trail", in: pw))
        XCTAssertNotNil(HikeBuilder.accounts("Sugarloaf", in: pw))
        XCTAssertNotNil(HikeBuilder.accounts("Romero Canyon Trail", in: HikeBuilder.pageWords("Romero Pools via Romero Trail")))
        XCTAssertNil(HikeBuilder.accounts("Bear Canyon Trail", in: HikeBuilder.pageWords("Romero Pools via Romero Trail")))
    }
}

/// Fees, passes and park entries: only what an official source says, with its date; no data never reads as free.
final class BeforeYouGoTests: XCTestCase {
    let o = LonLat(-111.76, 34.9)
    func trail(parkId: String? = nil, entries: [ParkEntry]? = nil) -> Trail {
        var t = Trail(id: "t", name: "Test Trail", subtitle: nil, source: "osm", parkId: parkId, parkName: nil, areas: [], locality: nil,
                      start: o, routeKind: "osm", lengthM: 2000, oneWayM: 1000, gainM: 0, lossM: 0, difficulty: .easy, minutes: 30,
                      routeType: .outAndBack, maxEleM: 0, minEleM: 0, startEleM: 0, coords: [o, Geo.offset(o, east: 1000, north: 0)],
                      display: [], profile: [], bbox: [0, 0, 0, 0], downloadBytes: nil)
        t.entries = entries
        return t
    }

    func testNoDataSaysCheckNeverFree() {
        let l = BeforeYouGo.lines(trail(), fees: [], parks: [])
        XCTAssertEqual(l.map(\.title), ["No fee or permit information here"])
        XCTAssertFalse(l.contains { $0.title.lowercased().contains("free") })
    }

    func testAForestFeeNamesItsSourceAndDate() {
        var f = FeeSite(at: Geo.offset(o, east: 100, north: 0), site: "Test Trailhead", read: "2026-12-25", fee: true)
        f.feeType = "Day use"; f.passes = "Red Rock Pass"
        let l = BeforeYouGo.lines(trail(), fees: [f, FeeSite(at: Geo.offset(o, east: 3000, north: 0), site: "Far", read: "2026-12-25", fee: false)], parks: [])
        XCTAssertEqual(l.first?.title, "Fee at Test Trailhead: Day use")
        XCTAssertTrue(l.first?.detail.contains("read 2026-12-25") == true)
        XCTAssertTrue(l.contains { $0.title == "Passes accepted" && $0.detail.hasPrefix("Red Rock Pass") })
        XCTAssertFalse(l.contains { $0.title.contains("Far") })
    }

    func testEnteringAParkSaysCheckForAPass() {
        let e = ParkEntry(park: "Red Rock State Park", parkId: "p", at: Geo.offset(o, east: 500, north: 0), along: 500)
        let l = BeforeYouGo.lines(trail(entries: [e]), fees: [], parks: [])
        XCTAssertEqual(l.first?.title, "Enters Red Rock State Park at \(Units.miles(500))")
        XCTAssertEqual(l.first?.detail, "Check for a pass or permit here.")
    }
}

extension BeforeYouGoTests {
    func testLandManagerAndTrustLand() {
        var t = trail(); t.state = "AZ"
        t.land = LandInfo(manager: "State Department of Land", designation: "State Trust Land", unit: nil)
        let l = BeforeYouGo.lines(t, fees: [], parks: [])
        XCTAssertEqual(l.first?.title, "Managed by State Department of Land")
        XCTAssertTrue(l.contains { $0.title == "Arizona State Trust Land" })
        t.land = LandInfo(manager: nil, designation: nil, unit: nil, unknown: true)
        XCTAssertEqual(BeforeYouGo.lines(t, fees: [], parks: []).first?.title, "Land manager not in the public land data")
        XCTAssertFalse(BeforeYouGo.lines(t, fees: [], parks: []).contains { $0.detail.lowercased().contains("private") })
        t.land = LandInfo(manager: "Forest Service", designation: "National Forest", unit: "Coconino National Forest")
        XCTAssertEqual(BeforeYouGo.lines(t, fees: [], parks: []).first?.title, "On Coconino National Forest")
        t.land = LandInfo(manager: "Unknown", designation: nil, unit: nil)
        XCTAssertEqual(BeforeYouGo.lines(t, fees: [], parks: []).first?.title, "Land manager not in the public land data")
    }
}

extension HikeBuilderTests {
    func testCanyonInThePageForOurTrailWithoutIt() {
        XCTAssertEqual(HikeBuilder.covered(["peralta"], page: TrailMatcher.tokens("Peralta Canyon Trail")), 2)
        XCTAssertEqual(HikeBuilder.covered(["fremont"], page: TrailMatcher.tokens("Canyon to Fremont")), 1)
    }
}

extension HikeBuilderTests {
    func testOneWayBetweenTrailheads() {
        var ps = places
        ps.append(Place(name: "Canyon Trailhead", kind: "trailhead", coord: P(1000, 1000)))
        let r = HikeBuilder.build(page("Ridge Trail", 2000, "Point to point"), at: P(0, 0), places: ps, builder: builder(), id: "b")
        XCTAssertTrue(r.first?.fits == true, "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare) })")
        XCTAssertEqual(r.first?.trail.routeLabel, "Point to point")
        XCTAssertEqual(r.first?.trail.lengthM ?? 0, 2000, accuracy: 5)
    }

    func testNamedTurnaroundAllowsMoreDistanceButSaysBoth() {
        // ours is 3,000 m out and back; the page says 3,400 (13% more): a fit, because Eagle Point is reached
        let r = HikeBuilder.build(page("Eagle Point via Middle Trail", 3400, "Out & back"), at: P(0, 0), places: places, builder: builder(), id: "b")
        XCTAssertTrue(r.first?.fits == true, "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare) })")
        XCTAssertTrue(r.first?.trail.matchNote?.contains("Not AllTrails' own line") == true)
        XCTAssertTrue(r.first?.trail.matchNote?.contains("AllTrails 2.1 mi") == true)
        // without a named place the 7% rule holds
        let r2 = HikeBuilder.build(page("Middle Trail", 3400, "Out & back"), at: P(0, 0), places: places, builder: builder(), id: "b")
        XCTAssertFalse(r2.contains(where: \.fits))
    }

    func testAUSGSVariantNamesThePlace() {
        var p = Place(name: "Havasu Point", kind: "named", coord: P(500, 1000)); p.aka = ["Eagle Point"]
        let r = HikeBuilder.build(page("Eagle Point via Middle Trail", 3000, "Out & back"),
                                  at: P(0, 0), places: [places[0], p], builder: builder(), id: "b")
        XCTAssertTrue(r.first?.fits == true)
    }

    func testPlaceKeepsItsUSGSDetailsAndOldAppsCanReadIt() throws {
        let json = #"[["Havasupai Gardens","named",-112.12,36.08,"Grand Canyon Village",[],{"gnis":"24439","aka":["Indian Garden"]}],["Bright Angel Trailhead","trailhead",-112.14,36.05,"",[-112.14,36.05]]]"#
        let ps = try JSONDecoder().decode([Place].self, from: Data(json.utf8))
        XCTAssertEqual(ps[0].aka, ["Indian Garden"]); XCTAssertEqual(ps[0].gnisId, "24439"); XCTAssertNil(ps[0].drivable)
        XCTAssertEqual(ps[1].drivable, true)
        XCTAssertEqual(Search.places("Indian Garden", in: ps).first?.name, "Havasupai Gardens")
        let back = try JSONDecoder().decode([Place].self, from: JSONEncoder().encode(ps))
        XCTAssertEqual(back[0].aka, ["Indian Garden"])
    }
}

extension HikeBuilderTests {
    func testNumbersAndPartsOfATrail() {
        let pw = HikeBuilder.pageWords("1.5 Mile Resthouse via Bright Angel Trail")
        XCTAssertNotNil(HikeBuilder.accounts("Mile-and-a-Half Resthouse", in: pw))
        XCTAssertNotNil(HikeBuilder.accounts("Three Mile Resthouse", in: HikeBuilder.pageWords("3-Mile Resthouse")))
        XCTAssertNotNil(HikeBuilder.accounts("Lower Rhyolite Canyon Trail", in: HikeBuilder.pageWords("Rhyolite Canyon Trail")))
        XCTAssertNil(HikeBuilder.accounts("Lower Bear Canyon Trail", in: HikeBuilder.pageWords("Rhyolite Canyon Trail")))
    }
}

extension HikeBuilderTests {
    /// Tribal or closed land: never a goal, never walked into, never "Matched"; the card and Navigate say which part.
    func testClosedOrTribalLandIsNeverAGoalOrMatched() {
        let eagle = places.first { $0.name == "Eagle Point" }!.coord
        let d = 0.002
        let box = LandArea(name: "Test Reservation", kind: "tribal", rings: [[LonLat(eagle.lon - d, eagle.lat - d), LonLat(eagle.lon + d, eagle.lat - d),
                                                                         LonLat(eagle.lon + d, eagle.lat + d), LonLat(eagle.lon - d, eagle.lat + d)]])
        XCTAssertTrue(box.contains(eagle))
        XCTAssertFalse(box.contains(LonLat(eagle.lon + 2 * d, eagle.lat)))
        let open = HikeBuilder.build(page("Eagle Point via Middle Trail", 3000, "Out & back"), at: P(0, 0), places: places, builder: builder(), id: "b")
        XCTAssertTrue(open.first?.fits == true)
        let shut = HikeBuilder.build(page("Eagle Point via Middle Trail", 3000, "Out & back"), at: P(0, 0), places: places, builder: builder(),
                                     land: [box], id: "b")
        XCTAssertFalse(shut.contains(where: \.fits))
        XCTAssertFalse(shut.contains { LandCheck.crossings($0.trail.coords, [box]).count > 0 })
        // a route of ours that runs onto it: the crossing is found, worded, and blocks "Matched"
        if let t = open.first?.trail {
            let cs = LandCheck.crossings(t.coords, [box])
            XCTAssertFalse(cs.isEmpty)
            XCTAssertTrue(LandCheck.words(cs[0], total: t.lengthM).contains("tribal land"))
            XCTAssertTrue(BeforeYouGo.lines(t, fees: [], parks: [], land: [box]).contains { $0.title == "Tribal land: Test Reservation" })
            let pg = page("Eagle Point via Middle Trail", t.lengthM, "Out & back")
            XCTAssertTrue(MatchCheck.differences(pg, t, land: [box]).contains { $0.hasPrefix("land") })
        }
    }
}


extension HikeBuilderTests {
    /// 0.7.4: a trailhead with no car park still starts a hike; a named place mid-trail can be the turnaround;
    /// a named trail with no trailhead starts at its own start; numbers in a place's name must agree.
    func testTrailheadWithoutParkingStillStarts() {
        var th = places[0]; th.drivable = false
        let r = HikeBuilder.build(page("Eagle Point via Middle Trail", 3000, "Out & back"), at: P(0, 0), places: [th, places[1]], builder: builder(), id: "b")
        XCTAssertTrue(r.first?.fits == true)
    }

    func testTurnsAroundAtANamedPlaceMidTrail() {
        let lookout = Place(name: "Lookout", kind: "viewpoint", coord: P(1000, 400))   // 1,400 m along Ridge Trail, no junction there
        let ps = places + [lookout]
        let pg = page("Lookout via Ridge Trail", 2800, "Out & back")
        XCTAssertFalse(HikeBuilder.build(pg, at: P(0, 0), places: ps, builder: builder(), id: "b").contains(where: \.fits))
        let r = HikeBuilder.build(pg, at: P(0, 0), places: ps, builder: builder(cutAt: ps), id: "b")
        XCTAssertTrue(r.first?.fits == true, "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare) })")
        XCTAssertEqual(r.first?.trail.lengthM ?? 0, 2800, accuracy: 10)
        XCTAssertTrue(r.first?.trail.matchNote?.contains("turning around at Lookout") == true)
        // pieces made on the cut network carry the data's own edge numbers again
        if let pcs = r.first?.trail.pieces {
            let plain = builder()
            XCTAssertTrue(plain.renumber(pcs).allSatisfy { $0.edge < plain.network.edges.count && plain.network.edges[$0.edge].line == $0.line })
        }
    }

    func testANamedTrailWithNoTrailheadStartsAtItsOwnStart() {
        // 0.7.5 reachable start: a trail line's own beginning counts only where someone can arrive (a trailhead, a car
        // park or a road end of ours); with none there, it is never a match. Walked end to end as one named trail, it
        // stays a labeled best guess that says its start isn't near a road; a walk that isn't gets nothing.
        let none = HikeBuilder.build(page("Canyon Trail", 4000, "Out & back"), at: P(1000, 1000), places: [], builder: builder(), id: "b")
        XCTAssertFalse(none.contains(where: \.fits))
        XCTAssertTrue(none.allSatisfy(\.noReachableStart))
        XCTAssertTrue(HikeBuilder.bestGuess(none, near: P(1000, 1000))?.trail.matchNote?.contains("isn't near a road") == true)
        let part = HikeBuilder.build(page("Canyon Trail", 2400, "Out & back"), at: P(1000, 1000), places: [], builder: builder(), id: "b")
        XCTAssertNil(HikeBuilder.bestGuess(part, near: P(1000, 1000)))
        let lot = Place(name: "Canyon Trailhead", kind: "trailhead", coord: P(1000, 1050))   // 50 m from the line's start
        let r = HikeBuilder.build(page("Canyon Trail", 4000, "Out & back"), at: P(1000, 1000), places: [lot], builder: builder(), id: "b")
        XCTAssertTrue(r.contains(where: \.fits), "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare) })")
    }

    func testAWalkMissingPartOfItsNameIsALabeledBestGuessOnlyWhenCloseOnEverythingElse() {
        // Hermit's Rest to Santa Maria Spring (Dec 28): the walk is right but one word of the title isn't on our map
        var t = trail("w", "Ridge Trail", [P(0, 0), P(1000, 0), P(1000, 1000)]) { 1000 + $0 * 0.1 }
        t.lengthM = 4000; t.gainM = 2000 / 3.28084
        var b = HikeBuilder.Built(trail: t, fits: false, score: 0.5, coverage: 0.67, namedShare: 1)
        b.missingNames = ["santa"]
        let g = HikeBuilder.bestGuess([b], near: P(0, 0), pageGainFeet: 2000, pageLengthM: 4000)
        XCTAssertNotNil(g)
        XCTAssertTrue(g?.trail.matchNote?.contains("Part of the name wasn't found") == true)
        XCTAssertFalse(g?.fits ?? true)
        // 5% off in length, or 15% off in climb, or less than half the name: figures only
        XCTAssertNil(HikeBuilder.bestGuess([b], near: P(0, 0), pageGainFeet: 2000, pageLengthM: 4200))
        XCTAssertNil(HikeBuilder.bestGuess([b], near: P(0, 0), pageGainFeet: 2300, pageLengthM: 4000))
        var half = b; half.coverage = 0.4
        XCTAssertNil(HikeBuilder.bestGuess([half], near: P(0, 0), pageGainFeet: 2000, pageLengthM: 4000))
        // and never from where nobody can arrive
        var far = b; far.noReachableStart = true
        XCTAssertNil(HikeBuilder.bestGuess([far], near: P(0, 0), pageGainFeet: 2000, pageLengthM: 4000))
    }

    func testThePagesTextCanNameTheTrailsButOnlyForALabeledBestGuess() {
        // made-up text (her rule: AllTrails' own descriptions never go in tests)
        let b = builder(names: ["middle": "Dixie Peak Trail"])
        let ps = places + [Place(name: "Middle Trailhead", kind: "trailhead", coord: P(500, 0))]
        let pg = page("Two Bit Peak Trail", 2000, "Out & back")
        XCTAssertFalse(HikeBuilder.build(pg, at: P(500, 0), places: ps, builder: b, id: "d").contains(where: \.fits))
        let text = "A short climb, also known as Dixie Peak, with views of Ridge Lake."
        XCTAssertEqual(HikeBuilder.descriptionTitles(text, page: pg, here: P(500, 0), builder: b, places: ps).first, "Dixie Peak Trail")
        let g = HikeBuilder.fromDescription(text, page: pg, at: P(500, 0), places: ps, builder: b, id: "d")
        XCTAssertNotNil(g)
        XCTAssertFalse(g?.fits ?? true)
        XCTAssertEqual(g?.trail.name, "Two Bit Peak Trail")
        XCTAssertTrue(g?.trail.matchNote?.contains("Dixie Peak Trail") == true)
        // a common word isn't a trail's name, and text naming nothing of ours gives nothing
        XCTAssertTrue(HikeBuilder.descriptionTitles("A canyon walk past a ridge.", page: page("Somewhere", 2000, "Out & back"),
                                                    here: P(0, 0), builder: builder(), places: places).isEmpty)
        XCTAssertNil(HikeBuilder.fromDescription("Great views of distant peaks.", page: pg, at: P(500, 0), places: ps, builder: b, id: "d"))
    }

    func testALoopThatIsOneClosedTrailIsTheHike() {
        // "Lewis and Clark Trail and Clark Trail Loop" (Dec 28): one closed trail of ours with every name on it has no
        // other loop to choose, so its start not being named doesn't make it a best guess
        let ring = [P(0, 0), P(1000, 0), P(1000, 1000), P(0, 1000), P(0, 0)]
        let clark = trail("clark", "Clark Trail", ring) { _ in 200 }
        let net = TrailNetwork(nodes: [P(0, 0), P(1000, 1000)], connectors: [], edges: [
            NetEdge(line: "clark", a0: 0, a1: 2000, n0: 0, n1: 1, length: 2000),
            NetEdge(line: "clark", a0: 2000, a1: 4000, n0: 1, n1: 0, length: 2000)])
        let b = RouteBuilder(network: net, trails: [clark], routes: [], places: [])
        let th = [Place(name: "Lewis & Clark Trailhead", kind: "trailhead", coord: P(0, 0))]
        let r = HikeBuilder.build(page("Lewis and Clark Trail and Clark Trail Loop", 4000, "Loop"), at: P(0, 0), places: th, builder: b, id: "c")
        XCTAssertEqual(r.filter(\.fits).count, 1, "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare, $0.trail.matchNote ?? "") })")
        XCTAssertFalse(r.first(where: \.fits)?.loopStartUnknown ?? true)
    }

    func testAWalkThatBeginsNearTheCarParkIsMeasuredFromIt() {
        // Linda Vista (Dec 28): the loop began 35 m up the trail; the stretch from the trailhead counts both ways
        let ring = [P(0, 0), P(1000, 0), P(1000, 1000), P(0, 1000), P(0, 0)]
        let clark = trail("clark", "Clark Trail", ring) { _ in 200 }
        let stem = trail("stem", "Clark Trail", [P(-60, 0), P(0, 0)]) { _ in 200 }
        let net = TrailNetwork(nodes: [P(0, 0), P(1000, 1000), P(-60, 0)], connectors: [], edges: [
            NetEdge(line: "clark", a0: 0, a1: 2000, n0: 0, n1: 1, length: 2000),
            NetEdge(line: "clark", a0: 2000, a1: 4000, n0: 1, n1: 0, length: 2000),
            NetEdge(line: "stem", a0: 0, a1: 60, n0: 2, n1: 0, length: 60)])
        let b = RouteBuilder(network: net, trails: [clark, stem], routes: [], places: [])
        let th = [Place(name: "Clark Trailhead", kind: "trailhead", coord: P(-60, 0))]
        let r = HikeBuilder.build(page("Clark Trail Loop", 4120, "Loop"), at: P(0, 0), places: th, builder: b, id: "c")
        let f = r.first(where: \.fits)
        XCTAssertEqual(f?.trail.lengthM ?? 0, 4120, accuracy: 15, "\(r.map { ($0.trail.lengthM, $0.fits, $0.trail.matchNote ?? "") })")
        XCTAssertLessThan(Geo.distance(f?.trail.start ?? P(0, 0), P(-60, 0)), 10)
    }

    func testTheInferredStartsKeptAreTheOnesNearestTheHike() {
        // Mule Deer Trail (Maricopa Trail), Dec 29: a long named trail has road ends all along it, and only 12 are
        // tried; they are the 12 nearest the hike's place, not the 12 nearest the line
        let xs = stride(from: -400.0, through: 6000, by: 400).map { $0 }          // 17 points along one trail
        let long = trail("long", "Long Trail", xs.map { P($0, 0) }) { _ in 500 }
        // node ids: the point at x = 0 (where the hike is) gets the highest id, so a tie on the line puts it last
        var ids = Array(0..<xs.count); let at0 = xs.firstIndex(of: 0)!
        ids.remove(at: at0); ids.append(at0)                                      // ids[k] = position index of node k
        let nodeOf = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let edges = (0..<(xs.count - 1)).map { i in
            NetEdge(line: "long", a0: Double(i) * 400, a1: Double(i + 1) * 400, n0: nodeOf[i]!, n1: nodeOf[i + 1]!, length: 400) }
        var net = TrailNetwork(nodes: ids.map { P(xs[$0], 0) }, connectors: [], edges: edges)
        net.starts = (0..<xs.count).filter { $0 != at0 && $0 != 0 }.map { NetStart(node: nodeOf[$0]!, kind: "road", name: "") }
            + [NetStart(node: nodeOf[at0]!, kind: "parking", name: "")]
        let b = RouteBuilder(network: net, trails: [long], routes: [], places: [])
        let r = HikeBuilder.build(page("Long Trail", 2400, "Out & back"), at: P(0, 0), places: [], builder: b, id: "m")
        let starts = r.map { $0.trail.start }
        XCTAssertTrue(starts.contains { Geo.distance($0, P(0, 0)) < 10 }, "\(r.map { ($0.trail.lengthM, $0.fits, Geo.distance($0.trail.start, P(0, 0))) })")
    }

    func testAWordThatBeginsAFamilyOfTrailsNamesThem() {
        // "Al Foster and Zombie Short Loop" (Dec 29): "Zombie" is on Zombie Trail East and Zombie Trail West, so it
        // names that family and the loop on Al Foster Trail and Zombie Trail West counts both names
        let foster = trail("foster", "Al Foster Trail", [P(0, 0), P(1000, 0), P(1000, 500)]) { _ in 150 }
        let west = trail("west", "Zombie Trail West", [P(1000, 500), P(0, 500), P(0, 0)]) { _ in 150 }
        let east = trail("east", "Zombie Trail East", [P(3000, 0), P(4000, 0)]) { _ in 150 }
        let net = TrailNetwork(nodes: [P(0, 0), P(1000, 500), P(3000, 0), P(4000, 0)], connectors: [], edges: [
            NetEdge(line: "foster", a0: 0, a1: 1500, n0: 0, n1: 1, length: 1500),
            NetEdge(line: "west", a0: 0, a1: 1500, n0: 1, n1: 0, length: 1500),
            NetEdge(line: "east", a0: 0, a1: 1000, n0: 2, n1: 3, length: 1000)])
        let b = RouteBuilder(network: net, trails: [foster, west, east], routes: [], places: [])
        let th = [Place(name: "Sherman Beach", kind: "trailhead", coord: P(0, 0))]
        let r = HikeBuilder.build(page("Al Foster and Zombie Short Loop", 3000, "Loop"), at: P(0, 0), places: th, builder: b, id: "z")
        XCTAssertTrue(r.contains { $0.coverage >= 0.99 }, "\(r.map { ($0.trail.lengthM, $0.coverage, $0.namedShare, $0.fits) })")
    }

    func testNumbersInAPlaceNameMustAgree() {
        let pw = HikeBuilder.pageWords("1.5 Mile Resthouse via Bright Angel Trail")
        XCTAssertNil(HikeBuilder.accounts("3 Mile Resthouse", in: pw))
        XCTAssertNotNil(HikeBuilder.accounts("1.5 Mile Resthouse", in: pw))
        XCTAssertNotNil(HikeBuilder.accounts("3 Mile Resthouse", in: HikeBuilder.pageWords("3-Mile Resthouse via Bright Angel Trail")))
    }

    func testNearestParkingWhenTheTrailheadHasNone() {
        var th = Place(name: "Summit Trailhead", kind: "trailhead", coord: P(1000, 1000)); th.drivable = false
        var lot = places[0]; lot.drivable = true
        let pk = NearestParking.pick(for: th.coord, places: [th, lot], trails: [], builder: builder())
        XCTAssertEqual(pk?.name, "Ridge Trailhead")
        XCTAssertEqual(pk?.walkM ?? 0, 2000, accuracy: 20)
        XCTAssertEqual(pk?.onTrails, true)
        XCTAssertTrue(NearestParking.walkLine(pk!, to: "Summit Trailhead").contains("Not counted in the hike"))
    }
}

extension HikeBuilderTests {
    func testTheSameHikeFromBothNetworksComesOnceFittingCopyKept() {
        let pg = page("Eagle Point via Middle Trail", 3000, "Out & back")
        let a = HikeBuilder.build(pg, at: P(0, 0), places: places, builder: builder(cutAt: places), id: "b")
        let b = HikeBuilder.build(pg, at: P(0, 0), places: places, builder: builder(), id: "b")
        let m = HikeBuilder.merge(a, b)
        XCTAssertEqual(m.filter(\.fits).count, 1)
        var unfit = a; for i in unfit.indices { unfit[i].fits = false }
        XCTAssertEqual(HikeBuilder.merge(unfit, b).filter(\.fits).count, 1)
    }
}

extension HikeBuilderTests {
    /// A hike on a named trail that has its own trailhead starts on a named trail, not at another lot that joins it later.
    func testStartsOnTheNamedTrailWhenItHasItsOwnTrailhead() {
        let pg = page("Eagle Point via Middle Trail", 3000, "Out & back")
        // Middle Trail has no trailhead of its own: from Ridge Trailhead, 500 m along Ridge Trail first, is fine
        XCTAssertTrue(HikeBuilder.build(pg, at: P(0, 0), places: places, builder: builder(), id: "b").first?.fits == true)
        // with a Middle Trail trailhead at its foot, starting at Ridge Trailhead no longer fits
        let ps = places + [Place(name: "Middle Trailhead", kind: "trailhead", coord: P(500, 0))]
        XCTAssertFalse(HikeBuilder.build(pg, at: P(0, 0), places: ps, builder: builder(), id: "b").contains(where: \.fits))
        // the same walk from its own trailhead does
        XCTAssertTrue(HikeBuilder.build(page("Eagle Point via Middle Trail", 2000, "Out & back"), at: P(0, 0), places: ps, builder: builder(), id: "b")
            .first { $0.fits }?.trail.matchNote?.contains("Middle Trailhead") == true)
    }
}

extension HikeBuilderTests {
    /// Two real starts that both fit and that the name doesn't settle: both are kept, for her to pick, each with its own parking.
    func testTwoStartsThatBothFitAreBothOffered() {
        var lot = Place(name: "North Lot", kind: "trailhead", coord: P(1000, 1000)); lot.drivable = true
        var th = places[0]; th.drivable = true
        let r = HikeBuilder.build(page("Ridge and Canyon Loop", 4000, "Loop", feet: 656), at: P(0, 0), places: [th, lot, places[1]], builder: builder(), id: "b")
        let fits = r.filter(\.fits)
        XCTAssertEqual(Set(fits.compactMap { $0.trail.parking?.name }), ["Ridge Trailhead", "North Lot"], "\(fits.map { $0.trail.matchNote ?? "" })")
    }
}

final class TitleRolesTests: XCTestCase {
    func testTheTitlesPartsByRole() {
        func r(_ t: String, loop: Bool = false) -> [String?] { let x = HikeBuilder.titleRoles(t, loop: loop); return [x.start, x.end] }
        XCTAssertEqual(r("Paradise Trail via Gateway Trailhead"), ["Gateway", nil])
        XCTAssertEqual(r("Blackett's Ridge Trail from Bear Canyon"), ["Bear Canyon", nil])
        XCTAssertEqual(r("South Kaibab Trail to Skeleton Point"), ["South Kaibab Trail", "Skeleton Point"])
        XCTAssertEqual(r("Rim Trail: Mather Point to Bright Angel Trailhead"), ["Mather Point", "Bright Angel"])
        // a loop's "to" only lists trails; "via X" without "Trailhead" is a trail or place on the walk
        XCTAssertEqual(r("Lost Dog Wash to Ringtail Loop", loop: true), [nil, nil])
        XCTAssertEqual(r("Cathedral Rock via Baldwin"), [nil, nil])
    }
    func testRoleNamesMatchEachPartOfAPlacesNames() {
        XCTAssertTrue(HikeBuilder.roleMatch("Bear Canyon", "Bear Canyon Trailhead"))
        XCTAssertTrue(HikeBuilder.roleMatch("Bright Angel Trails", "Bright Angel Trail"))
        XCTAssertTrue(HikeBuilder.roleMatch("Tip Off", "The Tipoff"))
        XCTAssertTrue(HikeBuilder.roleMatch("Saguaro", "Maricopa Trail Trailhead;Saguaro Trail Trailhead"))
        XCTAssertFalse(HikeBuilder.roleMatch("Gateway", "Maricopa Trail Trailhead;Saguaro Trail Trailhead;Bajada Nature Trail"))
    }
}
