import XCTest
@testable import SwitchbackCore

/// 0.7.3 matching fixes. Trail names as on public maps; every figure here is made up.
final class MatchFixTests: XCTestCase {
    let o = LonLat(-111.76, 33.4)

    func trail(_ name: String, oneWayM: Double, kind: String = "osm", type: RouteType = .outAndBack, combo: [String]? = nil,
               north: Double = 0) -> Trail {
        let a = Geo.offset(o, east: 0, north: north), b = Geo.offset(a, east: oneWayM, north: 0)
        let pts = type == .loop ? [a, b, Geo.offset(a, east: oneWayM / 2, north: 300), a] : [a, b]
        let len = type == .outAndBack ? 2 * oneWayM : Geo.length(pts)
        var t = Trail(id: name, name: name, subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                      start: a, routeKind: kind, lengthM: len, oneWayM: oneWayM, gainM: 100, lossM: 100, difficulty: .easy,
                      minutes: 30, routeType: type, maxEleM: 1400, minEleM: 1300, startEleM: 1300, coords: pts, display: [pts],
                      profile: [ProfilePoint(distance: 0, elevation: 1300), ProfilePoint(distance: oneWayM, elevation: 1400)],
                      bbox: [0, 0, 0, 0], downloadBytes: nil, combo: combo.map { Combo(parts: $0, stemM: 0, reverseJunctions: nil) })
        if kind == "via" { t.viaTo = name.components(separatedBy: " via ").first }
        return t
    }
    func page(_ name: String, _ miles: Double, _ type: String) -> AllTrailsPage {
        AllTrailsPage(name: name, miles: miles, gainFeet: nil, routeType: type, near: nil, region: nil, url: "x")
    }
    func isSure(_ d: TrailMatcher.Decision, _ id: String, _ msg: String = "") {
        if case .sure(let t) = d { XCTAssertEqual(t.id, id, msg) } else { XCTFail("\(msg): \(d)") }
    }

    func testTrailNumbersExtraWordsAndSpacing() {
        let summit = trail("Summit Trail 300", oneWayM: 1610)
        let other = trail("Picketpost Mountain Summit Trail", oneWayM: 1600, north: 3000)
        isSure(TrailMatcher.decide(page("Piestewa Peak Summit Trail #300", 2.0, "Out & back"), among: [summit, other]), summit.id, "#300")
        let glyph = trail("Hieroglyphics Trail #101", oneWayM: 2400)
        isSure(TrailMatcher.decide(page("Hieroglyphic Trail to Petroglyphs", 3.0, "Out & back"), among: [glyph]), glyph.id, "to Petroglyphs")
        let time = trail("Pickle Springs Natural Area Trail Through Time", oneWayM: 1300, kind: "lollipop", type: .loop)
        isSure(TrailMatcher.decide(page("Trail Through Time", Geo.length(time.coords) / 1609.344, "Loop"), among: [time]), time.id, "Through Time")
        let river = trail("Riverscene Trail", oneWayM: 2000)
        isSure(TrailMatcher.decide(page("River Scene Trail", 2.5, "Out & back"), among: [river]), river.id, "River Scene")
        // a loose name with a length that doesn't agree is not offered as this hike
        if case .none = TrailMatcher.decide(page("Piestewa Peak Summit Trail #300", 4.0, "Out & back"), among: [summit]) {} else {
            XCTFail("loose name, 4.0 vs 2.0 mi: none")
        }
    }

    func testASuggestedRouteOnlyWhenThePageNamesWhereItGoes() {
        let wall = trail("Gardeners Wall via Tom's Thumb", oneWayM: 3200, kind: "via")
        if case .sure = TrailMatcher.decide(page("Tom's Thumb Trail", 4.0, "Out & back"), among: [wall]) {
            XCTFail("Gardeners Wall isn't the hike the page is about")
        }
        let east = trail("East End via Tom's Thumb", oneWayM: 2750, kind: "via")
        isSure(TrailMatcher.decide(page("East End via Tom's Thumb Trail", 3.4, "Out & back"), among: [wall, east]), east.id)
    }

    func testNeverOneOfOursFarOffThePagesLength() {
        let point = trail("Bright Angel Point Trail", oneWayM: 400)
        if case .none = TrailMatcher.decide(page("Plateau Point via Bright Angel", 12.0, "Out & back"), among: [point]) {} else {
            XCTFail("a 0.5 mi trail isn't a 12 mi hike")
        }
        let lc = trail("Lewis & Clark Trail", oneWayM: 2600)
        if case .lengthDiffers = TrailMatcher.decide(page("Lewis and Clark Trail", 8.0, "Out & back"), among: [lc]) {
            XCTFail("3.2 against 8.0 mi: more than 35% off")
        }
        // within 35% it's still our trail, with the difference said
        if case .lengthDiffers = TrailMatcher.decide(page("Lewis and Clark Trail", 4.2, "Out & back"), among: [lc]) {} else {
            XCTFail("3.2 against 4.2 mi: our trail, distance differs")
        }
    }

    func testExactNameAtAnotherLengthMakesAChoice() {
        let combo = trail("Gateway Loop to Horseshoe Loop", oneWayM: 3400, kind: "combo", type: .loop, combo: ["Gateway Loop", "Horseshoe Loop"])
        let own = trail("Gateway Loop Trail", oneWayM: 2500, type: .loop, north: 800)
        let want = Geo.length(combo.coords) / 1609.344
        if case .choose(let ts) = TrailMatcher.decide(page("Gateway Loop Trail", want, "Loop"), among: [combo, own]) {
            XCTAssertEqual(Set(ts.map(\.id)), [combo.id, own.id])
        } else { XCTFail("our Gateway Loop Trail has the page's exact name: a choice") }
    }

    /// A hike that is part of a longer trail, to a place the name gives.
    func testTurnsAroundAtTheNamedPlace() throws {
        let long = trail("Peralta Trail #102", oneWayM: 6000)
        let other = trail("Bluff Spring Trail", oneWayM: 3000, north: 2000)
        let saddle = Geo.offset(o, east: 2000, north: 10)
        let places = [Place(name: "Fremont Saddle", kind: "saddle", coord: saddle),
                      Place(name: "Peralta Trailhead", kind: "trailhead", coord: o)]
        let net = TrailNetwork(nodes: [o, long.coords[1], other.coords[0], other.coords[1]], connectors: [], edges: [
            NetEdge(line: long.id, a0: 0, a1: 6000, n0: 0, n1: 1, length: 6000),
            NetEdge(line: other.id, a0: 0, a1: 3000, n0: 2, n1: 3, length: 3000),
        ])
        let b = RouteBuilder(network: net, trails: [long, other])
        let p = page("Fremont Saddle via Peralta Trail", 2.5, "Out & back")
        let r = try XCTUnwrap(ProbableRoute.toNamedPlace(p, places: places, trails: [long, other], builder: b, id: "at-1"))
        XCTAssertEqual(r.place, "Fremont Saddle")
        XCTAssertEqual(r.trail.lengthM, 4000, accuracy: 40)
        XCTAssertEqual(r.trail.routeType, .outAndBack)
        XCTAssertTrue(r.trail.matchNote?.contains("turned around there") == true)
        // the page's distance far from the way there: no such route
        XCTAssertNil(ProbableRoute.toNamedPlace(page("Fremont Saddle via Peralta Trail", 8.0, "Out & back"), places: places,
                                                trails: [long, other], builder: b, id: "at-2"))
        // and nothing named: nothing made here (the length cut, labeled as such, comes after)
        XCTAssertNil(ProbableRoute.toNamedPlace(page("Peralta Trail", 2.5, "Out & back"), places: places, trails: [long, other], builder: b, id: "at-3"))
    }

    func testLooseNamesNeedTheSameKindOfRouteAndNotAnotherTrail() {
        // a point-to-point page joining two of our trails isn't one of them
        let finger = trail("Finger Rock Trail #42", oneWayM: 3000)
        let pima = trail("Pima Canyon Trail #62", oneWayM: 5000, north: 2000)
        if case .sure = TrailMatcher.decide(page("Finger Rock Trail #42 to Pima Canyon Trail #62", 3.7, "Point to point"), among: [finger, pima]) {
            XCTFail("the page joins two trails")
        }
        if case .sure = TrailMatcher.decide(page("Finger Rock Trail to Pima Canyon", 3.7, "Out & back"), among: [finger, pima]) {
            XCTFail("the rest of the name is another of our trails")
        }
    }

    func testALooseNameDoesntCrowdOutTheTrailItself() {
        let summit = trail("Lookout Mountain Summit Trail #308", oneWayM: 1000)
        let lookout = trail("Lookout Trail", oneWayM: 1020, north: 1500)
        isSure(TrailMatcher.decide(page("Lookout Mountain Summit Trail", 1.25, "Out & back"), among: [summit, lookout]), summit.id)
        let dog = trail("Dogwood Trail", oneWayM: 1800, type: .loop)
        let ridge = trail("Dogwood Ridge Trail", oneWayM: 1800, type: .loop, north: 900)
        isSure(TrailMatcher.decide(page("Dogwood Trail", Geo.length(dog.coords) / 1609.344, "Loop"), among: [dog, ridge]), dog.id)
    }

    func testFreshSetFixes() {
        // one word of ours can't match two of the page's, and "wave" isn't a slip of "cave"
        let cave = trail("Cave Trail #233", oneWayM: 2000)
        let wave = trail("Wave Cave via Carney Springs", oneWayM: 2000, kind: "via", north: 1500)
        if case .sure(let t) = TrailMatcher.decide(page("Wave Cave Trail", 2.5, "Out & back"), among: [cave, wave]) {
            XCTAssertNotEqual(t.id, cave.id, "Wave Cave isn't Cave Trail")
        }
        XCTAssertTrue(TrailMatcher.near("kiln", "klin"))
        XCTAssertTrue(TrailMatcher.near("pinacle", "pinnacle"))
        XCTAssertFalse(TrailMatcher.near("wave", "cave"))
        XCTAssertFalse(TrailMatcher.near("lime", "line"))
        // a trail number alone doesn't make the name loose: still our trail with its distance said
        let pima = trail("Pima Canyon Trail #62", oneWayM: 3000)
        if case .lengthDiffers(let t) = TrailMatcher.decide(page("Pima Canyon Trail", 4.65, "Out & back"), among: [pima]) {
            XCTAssertEqual(t.id, pima.id)
        } else { XCTFail("Pima Canyon Trail #62, 28% off: our trail, distance differs") }
        // a shared trail number settles it, even with another trail's name in the rest
        let summit = trail("Summit Trail 300", oneWayM: 1610)
        let peak = trail("Piestewa Peak Trail", oneWayM: 900, north: 2500)
        isSure(TrailMatcher.decide(page("Piestewa Peak Summit Trail #300", 2.0, "Out & back"), among: [summit, peak]), summit.id)
        // an out-and-back page never gets loops to choose from
        let l1 = trail("Shaw Butte Loop", oneWayM: 2500, type: .loop)
        let l2 = trail("Shaw Butte Trail Loop", oneWayM: 2600, type: .loop, north: 1000)
        switch TrailMatcher.decide(page("Shaw Butte Trail", 4.0, "Out & back"), among: [l1, l2]) {
        case .none: break
        default: XCTFail("loops for an out-and-back page: a new card instead")
        }
    }

    func testNamedPlaceWithTheTrailsFullWording() throws {
        let long = trail("Peralta Trail #102", oneWayM: 6000)
        let saddle = Geo.offset(o, east: 2000, north: 10)
        let places = [Place(name: "Fremont Saddle", kind: "saddle", coord: saddle), Place(name: "Peralta Trailhead", kind: "trailhead", coord: o)]
        let net = TrailNetwork(nodes: [o, long.coords[1]], connectors: [], edges: [NetEdge(line: long.id, a0: 0, a1: 6000, n0: 0, n1: 1, length: 6000)])
        let b = RouteBuilder(network: net, trails: [long])
        let r = try XCTUnwrap(ProbableRoute.toNamedPlace(page("Fremont Saddle via Peralta Canyon Trail", 2.5, "Out & back"),
                                                         places: places, trails: [long], builder: b, id: "at-9"))
        XCTAssertEqual(r.trail.lengthM, 4000, accuracy: 40)
    }

    func testStrictMatchedLabel() {
        var t = trail("Devil's Bridge Trail", oneWayM: 1290)   // 2,580 m round trip = 1.6 mi
        t.gainM = 100
        var p = AllTrailsPage(name: "Devil's Bridge Trail", miles: 1.6, gainFeet: 371, routeType: "Out & back", near: nil, region: nil, url: "x")
        XCTAssertTrue(MatchCheck.verified(p, t), "\(MatchCheck.differences(p, t))")   // 100 m = 328 ft, within our low climb readings
        XCTAssertTrue(MatchCheck.note(p, t, how: "x").hasPrefix("Matched"))
        p.miles = 2.0
        XCTAssertEqual(MatchCheck.differences(p, t), ["distance"])
        XCTAssertTrue(MatchCheck.note(p, t, how: "our route has its name").hasPrefix("Not verified"))
        p.miles = 1.6; p.gainFeet = 700
        XCTAssertEqual(MatchCheck.differences(p, t), ["climb"])
        p.gainFeet = 371; p.routeType = "Loop"
        XCTAssertEqual(MatchCheck.differences(p, t), ["route type"])
        let numbered = trail("Pima Canyon Trail #62", oneWayM: 3000)
        let q = AllTrailsPage(name: "Pima Canyon Trail", miles: 3.73, gainFeet: 328, routeType: "Out & back", near: nil, region: nil, url: "x")
        XCTAssertTrue(MatchCheck.verified(q, numbered), "a trail number alone isn't a name difference")
    }

    func testAPageNamingAnotherOfOurTrailsIsNotVerified() {
        let loop = trail("Soldier Pass to Cibola Pass to Brins Mesa Loop", oneWayM: 3400, kind: "combo", type: .loop,
                         combo: ["Soldier Pass Trail", "Cibola Pass Trail", "Brins Mesa Trail"])
        let jordan = trail("Jordan Trail", oneWayM: 1500, north: 600)
        let miles = Geo.length(loop.coords) / 1609.344
        var p = AllTrailsPage(name: "Brins Mesa, Soldier Pass, Jordan Trail, and Cibola Pass Loop", miles: miles, gainFeet: 328,
                              routeType: "Loop", near: nil, region: nil, url: "x")
        XCTAssertEqual(MatchCheck.differences(p, loop, others: [loop, jordan]), ["route (it doesn't include Jordan Trail)"])
        XCTAssertTrue(MatchCheck.note(p, loop, how: "x", others: [loop, jordan]).hasPrefix("Not verified"))
        p.name = "Brins Mesa, Soldier Pass and Cibola Pass Loop"
        XCTAssertTrue(MatchCheck.verified(p, loop, others: [loop, jordan]))
    }

    /// "Shut-Ins Trail" (Johnson's Shut-Ins) against our Mudlick Hike Only to Shut-Ins Loop in another park (Dec 27 2026):
    /// a loop that adds a trail the hike doesn't name, or ours far from where the hike was placed while another of
    /// our trails with its name is nearer, is never "Matched".
    func testMatchedNeedsTheSamePlace() {
        let combo = trail("Mudlick Hike Only to Shut-Ins Loop", oneWayM: 2000, kind: "combo", type: .loop,
                          combo: ["Mudlick Hike Only Trail", "Shut-Ins Trail"], north: 40_000)
        let miles = Geo.length(combo.coords) / 1609.344
        let p = AllTrailsPage(name: "Shut-Ins Trail", miles: miles, gainFeet: 0, routeType: "Loop", near: nil, region: nil, url: "x")
        XCTAssertTrue(MatchCheck.differences(p, combo).contains("route (it adds Mudlick Hike Only Trail)"))
        var far = trail("Shut-Ins Trail", oneWayM: 2000, north: 40_000)
        far.id = "far-shut-ins"
        let near = trail("Shut-Ins Trail", oneWayM: 2000)
        let here = near.start
        XCTAssertTrue(MatchCheck.differences(p, far, others: [far, near], near: here).contains("place (our Shut-Ins Trail is nearer)"))
        XCTAssertFalse(MatchCheck.differences(p, near, others: [far, near], near: here).contains { $0.hasPrefix("place") })
    }
}
