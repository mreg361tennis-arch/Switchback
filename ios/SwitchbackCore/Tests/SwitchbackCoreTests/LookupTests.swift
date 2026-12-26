import XCTest
@testable import SwitchbackCore

/// The climb limit on matching and the names a model reads from web results. Pages, trails and text are made up.
final class LookupTests: XCTestCase {
    let ft = 3.28084

    func testClimbLimitBoundaries() {
        // 1,000 ft climb: 25% is 250 ft
        XCTAssertEqual(ClimbLimit.check(pageGainM: 1000 / ft, oursM: 760 / ft), .fits)
        if case .notVerified(let d) = ClimbLimit.check(pageGainM: 1000 / ft, oursM: 740 / ft) { XCTAssertEqual(d, 260) } else { XCTFail("26% under") }
        // 3,000 ft climb: 25% is 750, but 500 ft caps sure
        XCTAssertEqual(ClimbLimit.check(pageGainM: 3000 / ft, oursM: 2510 / ft), .fits)
        if case .notVerified = ClimbLimit.check(pageGainM: 3000 / ft, oursM: 2480 / ft) {} else { XCTFail("520 ft off") }
        // 1,000 ft off is never that hike
        if case .tooFar(let d) = ClimbLimit.check(pageGainM: 4000 / ft, oursM: 2999 / ft) { XCTAssertEqual(d, 1001) } else { XCTFail("1,000 ft") }
        if case .notVerified = ClimbLimit.check(pageGainM: 4000 / ft, oursM: 3010 / ft) {} else { XCTFail("990 ft") }
        // short, flat hike: 100 ft allowed even where 25% is less
        XCTAssertEqual(ClimbLimit.check(pageGainM: 120 / ft, oursM: 215 / ft), .fits)
        if case .notVerified = ClimbLimit.check(pageGainM: 120 / ft, oursM: 230 / ft) {} else { XCTFail("110 ft on a flat hike") }
        XCTAssertEqual(ClimbLimit.check(pageGainM: nil, oursM: 300), .unknown)
    }

    func trail(_ name: String, gainFt: Double, oneWayM: Double = 3000) -> Trail {
        let a = LonLat(-111.76, 34.87), b = Geo.offset(a, east: oneWayM, north: 0)
        return Trail(id: name, name: name, subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                     start: a, routeKind: "osm", lengthM: 2 * oneWayM, oneWayM: oneWayM, gainM: gainFt / ft, lossM: gainFt / ft,
                     difficulty: .moderate, minutes: 90, routeType: .outAndBack, maxEleM: 1500, minEleM: 1300, startEleM: 1300,
                     coords: [a, b], display: [[a, b]],
                     profile: [ProfilePoint(distance: 0, elevation: 1300), ProfilePoint(distance: oneWayM, elevation: 1500)],
                     bbox: [0, 0, 0, 0], downloadBytes: nil, combo: nil)
    }
    func page(_ gain: Double?) -> AllTrailsPage {
        AllTrailsPage(name: "Bear Mountain Trail", miles: 6000 / 1609.344, gainFeet: gain, routeType: "Out & back", near: nil, region: nil, url: "x")
    }

    func testDecideFollowsTheClimbLimit() {
        let t = trail("Bear Mountain Trail", gainFt: 1500)
        if case .sure = TrailMatcher.decide(page(1700), among: [t]) {} else { XCTFail("200 ft off: sure") }
        if case .climbDiffers = TrailMatcher.decide(page(2200), among: [t]) {} else { XCTFail("700 ft off: not verified") }
        if case .none = TrailMatcher.decide(page(2600), among: [t]) {} else { XCTFail("1,100 ft off: never that hike") }
        if case .sure = TrailMatcher.decide(page(nil), among: [t]) {} else { XCTFail("no climb on the page: name and distance decide") }
        XCTAssertTrue(MatchCheck.differences(page(nil), t).contains("climb unknown"))
        XCTAssertTrue(MatchCheck.differences(page(2200), t).contains("climb"))
        XCTAssertTrue(ProbableRoute.compare(page(2200), t).contains("700 ft apart"))
    }

    func testMadeUpOrUnmentionedNamesAreDropped() {
        let text = "Cathedral Rock via Baldwin Trail starts at the Baldwin Trailhead on Verde Valley School Road near Sedona and joins the Templeton Trail."
        let answer = """
        ```json
        {"town": "Sedona", "trailhead": "Baldwin Trailhead", "trails": ["Baldwin Trail", "Templeton Trail", "Hidden Unicorn Trail"],
         "lat": 34.82, "lon": -111.81, "coords": "34.82,-111.81"}
        ```
        """
        let n = LookupNames.parse(answer, sourceText: text)
        XCTAssertEqual(n?.town, "Sedona")
        XCTAssertEqual(n?.trailhead, "Baldwin Trailhead")
        XCTAssertEqual(n?.trails, ["Baldwin Trail", "Templeton Trail"], "a trail the text never names is dropped")
        // a name the search text doesn't hold at all
        XCTAssertNil(LookupNames.parse(#"{"town": "Moab", "trails": ["Fiery Furnace"]}"#, sourceText: text))
        // not JSON, or coordinates only
        XCTAssertNil(LookupNames.parse("Sorry, I can't help with that.", sourceText: text))
        XCTAssertNil(LookupNames.parse(#"{"town": "34.82, -111.81", "trails": []}"#, sourceText: nil))
        // from the model's own knowledge (no search text): names kept, but only as search terms
        XCTAssertEqual(LookupNames.parse(#"{"town": "Sedona", "trails": ["Baldwin Trail"]}"#, sourceText: nil)?.trails, ["Baldwin Trail"])
    }

    func testSearchTermsNeverPlaceAHikeByThemselves() {
        let sedonaRock = LonLat(-111.792, 34.819), baldwin = LonLat(-111.806, 34.822)
        let utahRock = LonLat(-111.2, 38.3)              // a real "Cathedral Rock" elsewhere, no Baldwin Trail near it
        let parts: [[LonLat]] = [[sedonaRock, utahRock], [baldwin]]
        // the model's term finds a spot in another state: the title's other part isn't there, so no route
        XCTAssertEqual(HikeLocator.confirmAt([LonLat(-111.21, 38.31)], parts: parts), .none)
        // a made-up name finds nothing at all
        XCTAssertEqual(HikeLocator.confirmAt([], parts: parts), .none)
        // a term that lands where every part is found: the spot comes from our map, not the term
        XCTAssertEqual(HikeLocator.confirmAt([LonLat(-111.80, 34.82)], parts: parts), .one(sedonaRock))
        // two spots that both hold the title: it asks, the model doesn't settle it
        let parts2: [[LonLat]] = [[sedonaRock, utahRock], [baldwin, LonLat(-111.21, 38.29)]]
        if case .several = HikeLocator.confirmAt([LonLat(-111.80, 34.82), LonLat(-111.2, 38.3)], parts: parts2) {} else { XCTFail("ask") }
    }

    func testWebCheckAgreesOrPointsElsewhere() {
        let spot = LonLat(-111.79, 34.82)
        XCTAssertEqual(HikeLocator.webCheck(spot, web: []), .nothing)
        XCTAssertEqual(HikeLocator.webCheck(spot, web: [LonLat(-111.81, 34.82)]), .agreed)
        if case .elsewhere = HikeLocator.webCheck(spot, web: [LonLat(-110.9, 32.4)]) {} else { XCTFail("elsewhere") }
    }

    // Places from the 0.7.4 check (Dec 26): our names alone put these in the wrong place.
    let tucson = LonLat(-110.93, 32.25), sedona = LonLat(-111.77, 34.87), stLouis = LonLat(-90.6, 38.5)
    func stateAt(_ p: LonLat) -> String? { p.lon < -109 ? "az" : "mo" }

    func testStateCodes() {
        XCTAssertEqual(USState.code("arizona"), "AZ")
        XCTAssertEqual(USState.code("new-mexico"), "NM")
        XCTAssertEqual(USState.code("South Carolina"), "SC")
        XCTAssertEqual(USState.code("MO"), "MO")
        XCTAssertNil(USState.code("costa-rica"))
        XCTAssertNil(USState.code(nil))
    }

    func testOnlyPointsInThePagesStateCount() {
        // Bell Mountain Loop is in Missouri; our only "Bell Mountain" near Tucson doesn't count
        let bell = HikeLocator.inState([[tucson]], state: "missouri", stateAt: stateAt)
        XCTAssertEqual(HikeLocator.spots(bell), .none)
        XCTAssertEqual(HikeLocator.spots(HikeLocator.inState([[tucson, stLouis]], state: "missouri", stateAt: stateAt)), .one(stLouis))
        // a hike from a state we don't cover ("Table Rock Trail", South Carolina) never lands on one of ours in Arizona
        XCTAssertEqual(HikeLocator.spots(HikeLocator.inState([[sedona]], state: "south-carolina", stateAt: stateAt)), .none)
        // a point whose state isn't known is dropped when the page names one
        XCTAssertEqual(HikeLocator.inState([[sedona]], state: "arizona", stateAt: { _ in nil })[0], [])
        // no state on the page: every point counts
        XCTAssertEqual(HikeLocator.inState([[sedona]], state: nil, stateAt: stateAt)[0], [sedona])
    }

    func testOneSpotByNameAloneNeedsSomethingElse() {
        // "Broken Arrow" (Sedona): our map's single spot 401 km off has no trail of that name and distance
        let page = AllTrailsPage(name: "Broken Arrow Trail", miles: 3.0, gainFeet: 500, routeType: "Out & back", near: nil, region: "arizona", url: "x")
        let wrongSpot = tucson
        var here = trail("Broken Arrow Trail", gainFt: 500, oneWayM: 2400)
        here.start = sedona
        XCTAssertFalse(HikeLocator.trailFits(page, at: wrongSpot, trails: [here]))
        XCTAssertTrue(HikeLocator.trailFits(page, at: sedona, trails: [here]))
        // the name but twice the distance isn't that hike
        var long = here; long.lengthM = 2 * 3.0 * 1609.344
        XCTAssertFalse(HikeLocator.trailFits(page, at: sedona, trails: [long]))
        // Apple or the web agreeing within 10 km is the other way to trust it
        XCTAssertTrue(HikeLocator.agrees(sedona, [Geo.offset(sedona, east: 8_000, north: 0)]))
        XCTAssertFalse(HikeLocator.agrees(sedona, [Geo.offset(sedona, east: 12_000, north: 0)]))
    }
}
