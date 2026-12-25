import XCTest
@testable import SwitchbackCore

final class SearchTests: XCTestCase {
    func trail(_ name: String, at p: LonLat, combo: [String]? = nil) -> Trail {
        let pts = [p, Geo.offset(p, east: 500, north: 0)]
        return Trail(id: name, name: name, subtitle: nil, source: combo == nil ? "osm" : "combo", parkId: nil, parkName: nil,
                     areas: [], locality: nil, start: p, routeKind: combo == nil ? "osm" : "combo", lengthM: 500, oneWayM: 500,
                     gainM: 0, lossM: 0, difficulty: .easy, minutes: 10, routeType: .outAndBack, maxEleM: 0, minEleM: 0,
                     startEleM: 0, coords: pts, display: [pts], profile: [], bbox: [0, 0, 0, 0], downloadBytes: nil,
                     city: "Sedona", state: "AZ", combo: combo.map { Combo(parts: $0, stemM: 0, reverseJunctions: nil) })
    }

    func testOwnNameNearbyBeatsExactNameFarAwayAndLoopsStayApart() {
        let sedona = LonLat(-111.78, 34.88), flagstaff = LonLat(-111.69, 35.14)
        let all = [trail("Soldier", at: flagstaff),
                   trail("Soldier to Bridge Loop", at: flagstaff, combo: ["Soldier", "Bridge"]),
                   trail("Soldier Pass Trail", at: sedona),
                   trail("Cibola Pass Trail", at: sedona)]
        let r = Search.results("soldier", in: all, near: sedona)
        XCTAssertEqual(r.trails.map(\.name), ["Soldier Pass Trail", "Soldier"])
        XCTAssertEqual(r.loops.map(\.name), ["Soldier to Bridge Loop"])
    }

    func testATapShowsEveryHikeAtThatTrailheadAndLoopsUsingTheTrailNearestFirst() {
        let th = LonLat(-111.80, 34.82), far = Geo.offset(th, east: 3000, north: 0)
        let baldwin = trail("Baldwin Trail", at: th)
        let all = [baldwin,
                   trail("Red Rock Crossing Trail", at: Geo.offset(th, east: 20, north: 10)),
                   trail("Baldwin to Templeton Loop", at: far, combo: ["Baldwin Trail", "Templeton Trail"]),
                   trail("Bell Rock Trail", at: far)]
        let r = Search.hikesAt(tapped: [baldwin], all: all, tap: th)
        XCTAssertEqual(r.map(\.name), ["Baldwin Trail", "Red Rock Crossing Trail", "Baldwin to Templeton Loop"])
    }
}

extension SearchTests {
    /// Joining words needn't match and word order doesn't matter (her "baldwin trail to cathedral" found nothing).
    func testJoiningWordsAndOrderDontMatter() {
        let name = "Cathedral Rock via Baldwin", place = "Sedona"
        XCTAssertGreaterThan(Search.score("baldwin trail to cathedral", name: name, place: place), 0)
        XCTAssertGreaterThan(Search.score("cathedral via baldwin", name: name, place: place), 0)
        XCTAssertGreaterThan(Search.score("cathedral rock", name: name, place: place), 0)
        XCTAssertEqual(Search.score("baldwin to courthouse", name: name, place: place), 0)
        // a query of joining words alone still works
        XCTAssertGreaterThan(Search.score("trail", name: "Baldwin Trail", place: place), 0)
        XCTAssertEqual(Search.score("trail", name: "Cathedral Rock via Baldwin", place: place), 0)
    }
}
