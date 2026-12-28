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
        let res = [WebResult(url: "https://example.gov/baldwin", text: "Baldwin Trailhead parking: 34.82206, -111.80772 off Verde Valley School Rd")]
        XCTAssertNotNil(WebStartCheck.parse(answer(right.lat, right.lon, url: res[0].url), results: res))
        // a point the model made up, or copied from another result
        XCTAssertNil(WebStartCheck.parse(answer(34.8221, -111.8090, url: res[0].url), results: res))
        XCTAssertNil(WebStartCheck.parse(answer(right.lat, right.lon, url: "https://other.example/x"), results: res))
        // never from AllTrails' pages
        let at = [WebResult(url: "https://www.alltrails.com/trail/x", text: "34.82206, -111.80772")]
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

    // made-up web answers for the whole step
    func fetch(_ text: String?, answer: String?) -> WebStartFlow.Fetch {
        { text.map { (results: [WebResult(url: "https://example.gov/a", text: $0)], answer: answer) } }
    }
    let ours = LonLat(-111.80822, 34.82175)
    func checkNearBaldwin(_ p: LonLat) -> LonLat? { Geo.distance(p, LonLat(-111.80772, 34.82206)) <= 300 ? ours : nil }

    func testWrongTownIsNotAStart() async {
        // a point the text holds, but in another town: our map has no named trail by it
        let a = answer(36.10000, -112.10000, url: "https://example.gov/a")
        let r = await WebStartFlow.run(tries: [("Tavily", fetch("Trailhead parking 36.10000, -112.10000", answer: a))], hasKey: true,
                                       until: .distantFuture, check: checkNearBaldwin)
        XCTAssertEqual(r, .failedChecks)
    }

    func testRightTownWrongStartIsShownBesideOurs() async {
        // the web's start passes, but our route starts 900 m away: she picks
        let a = answer(right.lat, right.lon, url: "https://example.gov/a")
        let r = await WebStartFlow.run(tries: [("Tavily", fetch("Parking 34.82206, -111.80772", answer: a))], hasKey: true,
                                       until: .distantFuture, check: checkNearBaldwin)
        XCTAssertEqual(r, .found(start: ours, by: "Tavily"))
        guard case .found(let s, _) = r else { return }
        let routeStart = Geo.offset(s, east: 900, north: 0)
        if case .differ(let d) = WebStartCheck.compare(ours: routeStart, web: s) { XCTAssertEqual(d, 900, accuracy: 5) } else { XCTFail() }
        XCTAssertEqual(WebStartCheck.compare(ours: Geo.offset(s, east: 200, north: 0), web: s), .agree)
    }

    func testOfSeveralStartPointsOneByOurCarParkWins() async {
        // the first point the web gives has no trailhead or car park of ours by it; another one does (Lewis and Clark case)
        let a = #"{"status":"FOUND","latitude":\#(wrong.lat),"longitude":\#(wrong.lon),"source_url":"https://example.gov/a","others":[{"latitude":\#(right.lat),"longitude":\#(right.lon),"source_url":"https://trails.example/b"}]}"#
        let txt = "Area point 34.81861, -111.77136. Trailhead parking 34.82206, -111.80772."
        let r = await WebStartFlow.run(tries: [("Tavily", { ([WebResult(url: "https://example.gov/a", text: txt), WebResult(url: "https://trails.example/b", text: txt)], a) })],
                                       hasKey: true, until: .distantFuture, check: checkNearBaldwin)
        XCTAssertEqual(r, .found(start: ours, by: "Tavily"))
        XCTAssertEqual(WebStartCheck.parseAll(a, results: [WebResult(url: "https://example.gov/a", text: txt)]).count, 1)   // b's text not read
    }

    func testNoAnswerNoKeyAndTheCap() async {
        let none = await WebStartFlow.run(tries: [("Tavily", fetch(nil, answer: nil)), ("Exa", fetch(nil, answer: nil))], hasKey: true,
                                          until: .distantFuture, check: checkNearBaldwin)
        XCTAssertEqual(none, .noAnswer)
        let noKey = await WebStartFlow.run(tries: [("Tavily", fetch("x", answer: nil))], hasKey: false, until: .distantFuture, check: checkNearBaldwin)
        XCTAssertEqual(noKey, .noKey)
        let a = answer(right.lat, right.lon, url: "https://example.gov/a")
        let late = await WebStartFlow.run(tries: [("Tavily", fetch("Parking 34.82206, -111.80772", answer: a))], hasKey: true,
                                          until: Date(timeIntervalSince1970: 0), check: checkNearBaldwin)
        XCTAssertEqual(late, .capReached)
        // the next source is tried when the first gives no usable point
        let second = await WebStartFlow.run(tries: [("Tavily", fetch("nothing here", answer: #"{"status":"NOT_FOUND"}"#)),
                                                    ("Exa", fetch("Parking 34.82206, -111.80772", answer: a))],
                                            hasKey: true, until: .distantFuture, check: checkNearBaldwin)
        XCTAssertEqual(second, .found(start: ours, by: "Exa"))
    }
}
