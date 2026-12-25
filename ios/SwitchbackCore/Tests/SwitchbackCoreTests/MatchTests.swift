import XCTest
@testable import SwitchbackCore

/// Open in Switchback: reading a trail page's figures, matching our trail, and making a probable route.
/// Pages and trails here are made up.
final class MatchTests: XCTestCase {
    let sedona = LonLat(-111.76, 34.87)

    func trail(_ name: String, oneWayM: Double, kind: String = "osm", type: RouteType = .outAndBack, combo: [String]? = nil) -> Trail {
        let a = sedona, b = Geo.offset(sedona, east: oneWayM, north: 0)
        let pts = type == .loop ? [a, b, Geo.offset(sedona, east: oneWayM / 2, north: 300), a] : [a, b]
        let len = type == .outAndBack ? 2 * oneWayM : Geo.length(pts)
        return Trail(id: name, name: name, subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                     start: a, routeKind: kind, lengthM: len, oneWayM: oneWayM, gainM: 100, lossM: 100, difficulty: .easy,
                     minutes: 30, routeType: type, maxEleM: 1400, minEleM: 1300, startEleM: 1300, coords: pts, display: [pts],
                     profile: [ProfilePoint(distance: 0, elevation: 1300), ProfilePoint(distance: oneWayM, elevation: 1400)],
                     bbox: [0, 0, 0, 0], downloadBytes: nil, combo: combo.map { Combo(parts: $0, stemM: 0, reverseJunctions: nil) })
    }

    func testReadsLabeledFiguresAndPlace() {
        let text = "Devil's Bridge Trail\nModerate · 4.6(9,000)\nLength\n1.6 mi\nElevation gain\n350 ft\nRoute type\nOut & back\nNearby: Long Canyon Trail 5.8 mi"
        let p = AllTrailsPage.read(url: "https://www.alltrails.com/trail/us/arizona/devils-bridge-trail", h1: "Devil's Bridge Trail",
                                   title: "", description: "Get to know this 1.6-mile out-and-back trail near Sedona, Arizona.", text: text)
        XCTAssertEqual(p?.name, "Devil's Bridge Trail")
        XCTAssertEqual(p?.miles, 1.6)
        XCTAssertEqual(p?.gainFeet, 350)
        XCTAssertEqual(p?.routeType, "Out & back")
        XCTAssertEqual(p?.near, "Sedona, Arizona")
        XCTAssertEqual(p?.region, "arizona")
    }

    func testTitleWithoutHeadingAndStatsUnderName() {
        let p = AllTrailsPage.read(url: "https://www.alltrails.com/trail/us/missouri/dogwood-trail", h1: "",
                                   title: "Dogwood Trail, Missouri - 120 Reviews, Map | AllTrails", description: "",
                                   text: "Dogwood Trail\n2.0 mi · 279 ft · Est. 1h 2m\nReviews\nA 9.1 mi hike")
        XCTAssertEqual(p?.name, "Dogwood Trail")
        XCTAssertEqual(p?.miles, 2.0)
        XCTAssertEqual(p?.gainFeet, 279)
    }

    func testNameWords() {
        XCTAssertEqual(TrailMatcher.tokens("Devil's Bridge Trail"), ["devils", "bridge"])
        XCTAssertEqual(TrailMatcher.nameScore("Mt. Wilson Trail", "Mount Wilson"), 1)
    }

    func testPicksSameNameAtDistanceNotAViaRoute() {
        let page = AllTrailsPage(name: "Wilson Canyon Trail", miles: 3.0, gainFeet: 500, routeType: "Out & back", near: nil, region: nil, url: "x")
        let plain = trail("Wilson Canyon Trail", oneWayM: 2400)
        let via = trail("Steamboat Rock via Wilson Canyon", oneWayM: 2400, kind: "via")
        XCTAssertEqual(TrailMatcher.best(page, among: [via, plain])?.trail.id, plain.id)
        // too far off in distance: no close match
        let far = AllTrailsPage(name: "Wilson Canyon Trail", miles: 6.0, gainFeet: nil, routeType: "Out & back", near: nil, region: nil, url: "x")
        XCTAssertNil(TrailMatcher.best(far, among: [via, plain]))
    }

    func testLoopOfNamedTrailsIgnoresConnectors() {
        let page = AllTrailsPage(name: "Dogwood Trail", miles: 2.0, gainFeet: nil, routeType: "Loop", near: nil, region: nil, url: "x")
        let loop = trail("White Connector 1 to Dogwood Loop", oneWayM: 1000, kind: "combo", type: .loop, combo: ["White Connector 1", "Dogwood Trail"])
        let other = trail("Dogwood Ridge Trail", oneWayM: 1000, type: .loop)
        let len = loop.lengthM / 1609.344
        let p2 = AllTrailsPage(name: page.name, miles: len, gainFeet: nil, routeType: "Loop", near: nil, region: nil, url: "x")
        XCTAssertEqual(TrailMatcher.best(p2, among: [other, loop])?.trail.id, loop.id)
    }

    func testProbableRouteTurnsAroundAtThePagesDistance() {
        // no climb given: our flat test trail can't be judged on it (a probable route must fit the climb when there is one)
        let page = AllTrailsPage(name: "Boynton Canyon Trail", miles: 5.0, gainFeet: nil, routeType: "Out & back", near: nil, region: nil, url: "x")
        let ours = trail("Boynton Canyon Trail", oneWayM: 4900)   // 6.1 mi there and back: too long for a close match
        XCTAssertNil(TrailMatcher.best(page, among: [ours]))
        guard let made = ProbableRoute.fromOurTrails(page, among: [ours], id: "at-1") else { return XCTFail() }
        XCTAssertEqual(made.0.lengthM / 1609.344, 5.0, accuracy: 0.05)
        XCTAssertEqual(made.0.routeType, .outAndBack)
        var t = made.0
        ProbableRoute.label(&t, page: page, from: made.1, live: false)
        XCTAssertEqual(t.name, "Boynton Canyon Trail")
        XCTAssertTrue(t.matchNote?.hasPrefix("Probable route") ?? false)
    }

    func testJoinsWaysThatMeet() {
        let a = sedona, b = Geo.offset(a, east: 500, north: 0), c = Geo.offset(a, east: 1000, north: 0)
        let line = ProbableRoute.join([[c, b], [a, b]], near: a)
        XCTAssertEqual(line.first, a)
        XCTAssertEqual(Geo.length(line), 1000, accuracy: 5)
    }

    func testNoRouteCardKeepsFiguresAndTakesAGPX() {
        let page = AllTrailsPage(name: "Teacup Trail", miles: 4.0, gainFeet: 200, routeType: "Out & back", near: "Sedona, Arizona", region: "arizona", url: "x")
        let card = ProbableRoute.noRouteCard(page, at: sedona, id: "at-2")
        XCTAssertEqual(card.noRoute, true)
        XCTAssertEqual(card.lengthM / 1609.344, 4.0, accuracy: 0.01)
        let out = [sedona, Geo.offset(sedona, east: 800, north: 0)]
        let f = GPXFile(name: "Teacup", creator: "x", points: out + out.reversed().dropFirst(), elevations: [1300, 1350, 1300], isRouteOnly: false)
        let t = ProbableRoute.attach(f, to: card)
        XCTAssertEqual(t?.id, "at-2")
        XCTAssertEqual(t?.name, "Teacup Trail")
        XCTAssertNil(t?.noRoute)
    }

    func testTwoCloseRoutesBecomeAChoiceAndLengthAloneIsSaidPlainly() {
        let page = AllTrailsPage(name: "Fay Canyon Trail", miles: 2.2, gainFeet: nil, routeType: "Out & back", near: nil, region: nil, url: "x")
        var a = trail("Fay Canyon Trail", oneWayM: 1770)
        var b = trail("Fay Canyon", oneWayM: 1800)
        b.start = Geo.offset(sedona, east: 0, north: 2000)
        a.id = "a"; b.id = "b"
        if case .choose(let ts) = TrailMatcher.decide(page, among: [a, b]) { XCTAssertEqual(ts.count, 2) } else { XCTFail("expected a choice") }
        let long = AllTrailsPage(name: "Fay Canyon Trail", miles: 1.8, gainFeet: nil, routeType: "Out & back", near: nil, region: nil, url: "x")
        if case .lengthDiffers(let t) = TrailMatcher.decide(long, among: [a]) { XCTAssertEqual(t.id, "a") } else { XCTFail("expected length differs") }
        XCTAssertEqual(ProbableRoute.version(of: a, page: long, id: "at-3")?.lengthM ?? 0, 1.8 * 1609.344, accuracy: 60)
    }

    func testSlipsInNames() {
        XCTAssertEqual(TrailMatcher.nameScore("Lime Kiln Loop Trail", "Lime Klin Loop Trail"), 1)
        XCTAssertEqual(TrailMatcher.nameScore("Schuerman Mtn Trail", "Scheurman Mountain"), 1)
    }

    func testParkOnThePageDecidesAndLoopTitlesDropConnectors() {
        let page = AllTrailsPage(name: "Dogwood Trail", miles: 2.3, gainFeet: 314, routeType: "Loop", near: nil, region: nil, url: "x")
        var babler = trail("White Connector 1 to Dogwood Loop", oneWayM: 1800, kind: "combo", type: .loop, combo: ["White Connector 1", "Dogwood Trail"])
        babler.parkName = "Dr. Edmund A. Babler Memorial State Park"
        var other = trail("Dogwood Trail", oneWayM: 1800, type: .loop)
        other.parkName = "Greensfelder County Park"
        other.start = Geo.offset(sedona, east: 0, north: 9000)
        XCTAssertEqual(TrailMatcher.cleanName(babler), "Dogwood Loop")
        if case .choose = TrailMatcher.decide(page, among: [babler, other]) {} else { XCTFail("two parks, no park named: a choice") }
        let hints = TrailMatcher.Hints(text: "Dogwood Trail\nDr. Edmund A. Babler Memorial State Park\nLength 2.3 mi")
        if case .sure(let t) = TrailMatcher.decide(page, among: [babler, other], hints: hints) { XCTAssertEqual(t.id, babler.id) } else { XCTFail("park named: sure") }
    }

    func testDescriptionNamesBreakATie() {
        let page = AllTrailsPage(name: "Soldier Pass Trail", miles: 4.0, gainFeet: nil, routeType: "Out & back", near: nil, region: nil, url: "x")
        var a = trail("Soldier Pass Trail", oneWayM: 3200); a.id = "a"
        var b = trail("Soldier Pass Trail", oneWayM: 3250); b.id = "b"; b.start = Geo.offset(sedona, east: 0, north: 3000)
        b.landmarks = [Landmark(along: 400, kind: "spring", name: "Seven Sacred Pools", coord: sedona)]
        if case .choose = TrailMatcher.decide(page, among: [a, b]) {} else { XCTFail("no hints: a choice") }
        let hints = TrailMatcher.Hints(text: "It continues to the Seven Sacred Pools.")
        if case .sure(let t) = TrailMatcher.decide(page, among: [a, b], hints: hints) { XCTAssertEqual(t.id, "b") } else { XCTFail("hint: sure") }
    }

    /// Checkpoints: places on public maps the page names. A route passing them wins a tie; a sure pick that
    /// passes clearly fewer than another fitting route becomes a choice; a place only seen from the trail
    /// ("views of") counts against nobody.
    func testCheckpointsFromPublicMapPoints() {
        func north(_ t: Trail, _ m: Double) -> Trail {
            var t = t; let b = Geo.offset(sedona, east: 0, north: m); t.coords = [sedona, b]; t.display = [t.coords]; return t
        }
        let page = AllTrailsPage(name: "Soldier Pass Trail", miles: 4.0, gainFeet: nil, routeType: "Out & back", near: nil, region: nil, url: "x")
        var a = trail("Soldier Pass Trail", oneWayM: 3200); a.id = "a"
        a.start = Geo.offset(sedona, east: 0, north: -400); a.coords = [a.start, Geo.offset(a.start, east: 3200, north: 0)]
        var b = north(trail("Soldier Pass Trail", oneWayM: 3250), 3250); b.id = "b"
        let places = [Place(name: "Jordan Trailhead", kind: "trailhead", coord: Geo.offset(sedona, east: 0, north: 200)),
                      Place(name: "Red Tank Spring", kind: "spring", coord: Geo.offset(sedona, east: 20, north: 1500)),
                      Place(name: "Wilson Mountain", kind: "peak", coord: Geo.offset(sedona, east: -4000, north: 2000))]
        let text = "Start at the Jordan Trailhead. Views of Wilson Mountain open up before you reach Red Tank Spring."
        XCTAssertEqual(TrailMatcher.checkpoints(.init(text: text, places: places), page: page).map(\.name),
                       ["Jordan Trailhead", "Wilson Mountain", "Red Tank Spring"])
        if case .choose = TrailMatcher.decide(page, among: [a, b], hints: .init(text: text)) {} else { XCTFail("no map points: a choice") }
        if case .sure(let t) = TrailMatcher.decide(page, among: [a, b], hints: .init(text: text, places: places)) { XCTAssertEqual(t.id, "b") }
        else { XCTFail("b passes the trailhead and the spring, in order") }

        // the only route with the name passes neither; a via route of about the right length passes both
        let only = trail("Soldier Pass Trail", oneWayM: 3220)
        var via = north(trail("Soldier Pass via Jordan", oneWayM: 3400), 3400); via.id = "via"
        if case .choose(let ts) = TrailMatcher.decide(page, among: [only, via], hints: .init(text: text, places: places)) {
            XCTAssertEqual(ts.map(\.id), ["via", only.id])
        } else { XCTFail("low checkpoint score: unsure, not a match") }
        if case .sure = TrailMatcher.decide(page, among: [only, via], hints: .init(text: text)) {} else { XCTFail("without points: sure as before") }
    }
}
