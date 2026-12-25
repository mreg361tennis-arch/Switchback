import XCTest
@testable import SwitchbackCore

/// Placing a hike from the names in its title, before matching (the Cathedral Rock near Tucson mistake).
final class HikeLocatorTests: XCTestCase {
    let sedonaRock = LonLat(-111.7923, 34.8189), tucsonRock = LonLat(-110.80, 32.40)
    let baldwin = LonLat(-111.8081, 34.8219)

    func testTitleSplitsIntoItsNamedParts() {
        XCTAssertEqual(HikeLocator.parts("Cathedral Rock via Baldwin Trail"), ["Cathedral Rock", "Baldwin Trail"])
        XCTAssertEqual(HikeLocator.parts("Brins Mesa, Soldier Pass, and Cibola Pass Loop"), ["Brins Mesa", "Soldier Pass", "Cibola Pass"])
        XCTAssertEqual(HikeLocator.parts("Rim Trail: Mather Point to Bright Angel Trailhead"), ["Rim Trail", "Mather Point", "Bright Angel Trailhead"])
    }

    func testTheSpotIsWhereAllNamesAreFoundTogether() {
        // "Cathedral Rock" is found near Sedona and near Tucson; "Baldwin Trail" only near Sedona
        XCTAssertEqual(HikeLocator.spots([[tucsonRock, sedonaRock], [baldwin]]), .one(sedonaRock))
        XCTAssertEqual(HikeLocator.spots([[tucsonRock], [baldwin]]), .none)
        // two places that both fit: a question, never a guess
        if case .several(let s) = HikeLocator.spots([[tucsonRock, sedonaRock]]) { XCTAssertEqual(s.count, 2) } else { XCTFail() }
    }

    func testOurNamesFitAPart() {
        XCTAssertTrue(HikeLocator.fits("Baldwin Trail", "Baldwin Trail"))
        XCTAssertTrue(HikeLocator.fits("Cathedral Rock", "Cathedral Rock Trail #26"))
        XCTAssertFalse(HikeLocator.fits("Cathedral Rock", "Courthouse Butte Loop"))
    }

    func testAnswerTextOnlyNamesPlacesOurMapKnows() {
        let said = HikeLocator.mentioned(in: "Park at the Baldwin Trailhead on Verde Valley School Road, then take Templeton Trail.",
                                         among: ["Baldwin Trailhead", "Templeton Trail", "Brins Mesa Trail"])
        XCTAssertEqual(Set(said), ["Baldwin Trailhead", "Templeton Trail"])
    }

    func testSuggestedPointsMustBeOnTrailsAndNoFartherApartThanTheWalk() {
        let far = [LonLat(-111.77136, 34.81861), LonLat(-111.79228, 34.81888), LonLat(-111.80795, 34.81590)]
        // about 3.4 km straight through them; AllTrails says 4.0 mi round trip, so 3.2 km one way
        XCTAssertFalse(HikeLocator.plausible(far, oneWayM: 3_219, nearTrail: { _ in true }))
        XCTAssertFalse(HikeLocator.plausible([baldwin], oneWayM: 3_219, nearTrail: { _ in false }))
        XCTAssertTrue(HikeLocator.plausible([baldwin, sedonaRock], oneWayM: 3_219, nearTrail: { _ in true }))
    }

    func testAProbableRouteMustFitTheClimb() {
        let page = AllTrailsPage(name: "Cathedral Rock via Baldwin Trail", miles: 4.0, gainFeet: 961, routeType: "Out & back", near: nil, region: nil, url: "x")
        var t = Trail(id: "t", name: "Cathedral Rock Trail #26", subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                      start: tucsonRock, routeKind: "osm", lengthM: 6437, oneWayM: 3219, gainM: 1764 / 3.28084, lossM: 0,
                      difficulty: .hard, minutes: 10, routeType: .outAndBack, maxEleM: 0, minEleM: 0, startEleM: 0, coords: [tucsonRock],
                      display: [[tucsonRock]], profile: [], bbox: [0, 0, 0, 0], downloadBytes: nil)
        XCTAssertFalse(ProbableRoute.climbFits(page, t))
        t.gainM = 961 / 3.28084
        XCTAssertTrue(ProbableRoute.climbFits(page, t))
    }
}
