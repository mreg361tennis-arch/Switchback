import XCTest
@testable import SwitchbackCore

/// The web step for the start (0.7.5). Points from Sharon's Baldwin test case; the other names are made up.
final class WebStartTests: XCTestCase {
    let right = (lat: 34.82206, lon: -111.80772)   // the Baldwin Trailhead sign
    let wrong = (lat: 34.81861, lon: -111.77136)   // a published point 2.57 km off the trail

    func answer(_ lat: Double, _ lon: Double, url: String) -> String {
        #"{"status":"FOUND","latitude":\#(lat),"longitude":\#(lon),"location_type":"trailhead_parking","source_url":"\#(url)","verification_note":"x"}"#
    }

    func testNumbersMustBeInThatResultsText() {
        let res = [(url: "https://example.gov/baldwin", text: "Baldwin Trailhead parking: 34.82206, -111.80772 off Verde Valley School Rd")]
        XCTAssertNotNil(WebStartCheck.parse(answer(right.lat, right.lon, url: res[0].url), results: res))
        // a point the model made up, or copied from another result
        XCTAssertNil(WebStartCheck.parse(answer(34.8221, -111.8090, url: res[0].url), results: res))
        XCTAssertNil(WebStartCheck.parse(answer(right.lat, right.lon, url: "https://other.example/x"), results: res))
        // never from AllTrails' pages
        let at = [(url: "https://www.alltrails.com/trail/x", text: "34.82206, -111.80772")]
        XCTAssertNil(WebStartCheck.parse(answer(right.lat, right.lon, url: at[0].url), results: at))
        // not found is not a point
        XCTAssertNil(WebStartCheck.parse(#"{"status":"NOT_FOUND","latitude":null,"longitude":null}"#, results: res))
    }

    func testDegreesMinutesSecondsCount() {
        XCTAssertTrue(WebStartCheck.appears(34.82206, in: #"Parking at 34°49'19.4"N 111°48'27.8"W"#))
        XCTAssertTrue(WebStartCheck.appears(-111.80772, in: #"Parking at 34°49'19.4"N 111°48'27.8"W"#))
        XCTAssertFalse(WebStartCheck.appears(34.81861, in: #"Parking at 34°49'19.4"N"#))
    }

    func testOnlyAPointByTheNamedTrailAndOurCarParkIsAStart() {
        let a = LonLat(-111.80810, 34.82230), c = LonLat(-111.80000, 34.83000)
        let len = Geo.distance(a, c)
        let t = Trail(id: "baldwin", name: "Baldwin Trail", subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                      start: a, routeKind: "osm", lengthM: 2 * len, oneWayM: len, gainM: 0, lossM: 0, difficulty: .easy, minutes: 10,
                      routeType: .outAndBack, maxEleM: 0, minEleM: 0, startEleM: 0, coords: [a, c], display: [[a, c]],
                      profile: [ProfilePoint(distance: 0, elevation: 1200), ProfilePoint(distance: len, elevation: 1250)], bbox: [0, 0, 0, 0], downloadBytes: nil)
        var net = TrailNetwork(nodes: [a, c], connectors: [], edges: [NetEdge(line: "baldwin", a0: 0, a1: len, n0: 0, n1: 1, length: len)])
        net.starts = [NetStart(node: 0, kind: "parking", name: "")]
        let b = RouteBuilder(network: net, trails: [t], routes: [], places: [])
        let page = AllTrailsPage(name: "Cathedral Rock via Baldwin", miles: 3.8, gainFeet: 1000, routeType: "Out & back", near: "Sedona", region: "Arizona", url: "x")
        let here = LonLat(-111.80772, 34.82206)
        let s = WebStartCheck.ourStart(for: LonLat(right.lon, right.lat), page: page, here: here, builder: b, places: [])
        XCTAssertEqual(s, a)   // our own point, not the web's
        XCTAssertNil(WebStartCheck.ourStart(for: LonLat(wrong.lon, wrong.lat), page: page, here: here, builder: b, places: []))
        // the right spot but a trail the title doesn't name: not a start
        let other = AllTrailsPage(name: "Templeton Trail", miles: 3, gainFeet: 500, routeType: "Out & back", near: nil, region: nil, url: "x")
        XCTAssertNil(WebStartCheck.ourStart(for: LonLat(right.lon, right.lat), page: other, here: here, builder: b, places: []))
    }
}
