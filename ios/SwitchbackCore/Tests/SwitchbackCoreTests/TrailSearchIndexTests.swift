import XCTest
@testable import SwitchbackCore

final class TrailSearchIndexTests: XCTestCase {
    func doc(_ rows: [(String, Double, Double, String, String, String, Int)]) -> Data {
        var parks: [String] = [], towns: [String] = [], regions: [String] = []
        func idx(_ a: inout [String], _ v: String) -> Int { if let i = a.firstIndex(of: v) { return i }; a.append(v); return a.count - 1 }
        var o: [String: Any] = ["v": 1]
        var cols: [String: [Any]] = [:]
        for k in ["name", "lon", "lat", "bw", "bs", "be", "bn", "len", "park", "town", "region", "kind"] { cols[k] = [] }
        for r in rows {
            cols["name"]!.append(r.0); cols["lon"]!.append(Int(r.1 * 1e5)); cols["lat"]!.append(Int(r.2 * 1e5))
            for k in ["bw", "bs", "be", "bn"] { cols[k]!.append(20) }
            cols["len"]!.append(3000); cols["park"]!.append(idx(&parks, r.3)); cols["town"]!.append(idx(&towns, r.4))
            cols["region"]!.append(idx(&regions, r.5)); cols["kind"]!.append(r.6)
        }
        for (k, v) in cols { o[k] = v }
        o["parks"] = parks; o["towns"] = towns; o["regions"] = regions; o["alt"] = [[0, "Old Name Trail"]]
        return try! JSONSerialization.data(withJSONObject: o)
    }

    func testOrderAndPlaces() throws {
        var ix = TrailSearchIndex()
        try ix.add(json: doc([
            ("Skyline Trail", -121.73, 46.79, "Mount Rainier National Park", "Paradise", "Washington", 0),
            ("Skyline Trail", -80.0, 35.0, "", "Albemarle", "North Carolina", 0),
            ("Skyline Ridge Trail", -121.70, 46.80, "", "Paradise", "Washington", 0),
            ("Skyline Divide Trail", -80.01, 35.01, "", "Albemarle", "North Carolina", 0),
            ("Angels Landing Trail", -112.95, 37.27, "Zion National Park", "Springdale", "Utah", 0),
            ("Appalachian Trail", -78.0, 38.5, "", "Luray", "Virginia", 1)]))
        // the exact name wherever it is, nearest first among those; then the near partial names
        let near = ix.search("skyline trail", near: LonLat(-80.0, 35.0))
        XCTAssertEqual(near.map(\.region), ["North Carolina", "Washington", "North Carolina", "Washington"])
        XCTAssertEqual(near[0].name, "Skyline Trail"); XCTAssertEqual(near[1].name, "Skyline Trail")
        XCTAssertEqual(near[1].placeLine, "Mount Rainier National Park · Paradise, Washington")
        XCTAssertEqual(ix.search("angels landing", near: LonLat(-80, 35)).first?.placeLine, "Zion National Park · Springdale, Utah")
        XCTAssertTrue(ix.search("appalachian", near: LonLat(-80, 35)).first?.isRoute == true)
        XCTAssertEqual(ix.search("old name", near: LonLat(-80, 35)).first?.name, "Skyline Trail")     // its other name
        XCTAssertTrue(ix.search("trail", near: LonLat(-80, 35)).isEmpty)                            // joining words alone
        XCTAssertEqual(ix.search("angel", near: LonLat(-80, 35)).first?.name, "Angels Landing Trail")   // a word being typed
        XCTAssertTrue(ix.search("landing zion", near: LonLat(-80, 35)).isEmpty)                      // every word on the name
        // a park's name finds the trails in it, after any trail with the name
        XCTAssertEqual(ix.search("zion", near: LonLat(-80, 35)).first?.name, "Angels Landing Trail")
        let h = ix.search("angels landing", near: LonLat(-80, 35))[0]
        XCTAssertTrue(h.contains(LonLat(-112.95, 37.271)))
    }

    func testHiddenOnlyWhereOurOwnDataHasTheTrail() throws {
        // a Missouri square's box reaches into Illinois (mo-n38w91 is -91 to -90, 38 to 39): an Illinois trail there
        // that our Missouri data lacks still shows; a trail our square has is hidden (our card answers), a namesake far away isn't
        var ix = TrailSearchIndex()
        try ix.add(json: doc([
            ("Goat Cliff Trail", -90.41, 38.97, "Pere Marquette State Park", "Grafton", "Illinois", 0),
            ("Al Foster Trail", -90.62, 38.54, "", "Sherman", "Missouri", 0),
            ("Al Foster Trail", -84.0, 40.0, "", "Lima", "Ohio", 0),
            ("Peralta Trail #102", -111.35, 33.40, "Superstition Wilderness", "Gold Canyon", "Arizona", 0)]))
        let own = OwnTrails([(name: "Al Foster Trail", at: LonLat(-90.624987, 38.543065)), (name: "Peralta Trail", at: LonLat(-111.348, 33.398))])
        let stl = LonLat(-90.6, 38.6)
        XCTAssertEqual(ix.search("goat cliff", near: stl, hiding: own).first?.region, "Illinois")
        XCTAssertEqual(ix.search("al foster", near: stl, hiding: own).map(\.region), ["Ohio"])
        XCTAssertTrue(ix.search("peralta", near: LonLat(-111.4, 33.4), hiding: own).isEmpty)      // "#102" and "Trail" aside
    }

    func testACommonWordNearABuiltAreaStillShowsTrailsElsewhere() throws {
        // 80 "Creek" trails our own data has near St. Louis, and one it doesn't, far away: the hidden ones don't use up the list
        var rows: [(String, Double, Double, String, String, String, Int)] = []
        var ownItems: [(name: String, at: LonLat)] = []
        for i in 0..<80 {
            let p = LonLat(-90.6 + Double(i) * 0.01, 38.6)
            rows.append(("Creek \(i) Trail", p.lon, p.lat, "", "Eureka", "Missouri", 0)); ownItems.append((name: "Creek \(i) Trail", at: p))
        }
        rows.append(("Creek Bend Trail", -105.0, 40.0, "", "Lyons", "Colorado", 0))
        var ix = TrailSearchIndex()
        try ix.add(json: doc(rows))
        let hits = ix.search("creek", near: LonLat(-90.6, 38.6), limit: 25, hiding: OwnTrails(ownItems))
        XCTAssertEqual(hits.map(\.name), ["Creek Bend Trail"])
    }

    func testSpeedOnALargeIndex() throws {
        var rows: [(String, Double, Double, String, String, String, Int)] = []
        let words = ["Ridge", "Creek", "Canyon", "Lake", "Falls", "Pine", "Oak", "Cedar", "Bear", "Eagle", "Hollow", "Mesa"]
        for i in 0..<300_000 {
            rows.append(("\(words[i % 12]) \(words[(i / 12) % 12]) \(i) Trail", -120 + Double(i % 500) * 0.1, 30 + Double(i / 500) * 0.03,
                         "", "Town \(i % 900)", "State \(i % 50)", 0))
        }
        var ix = TrailSearchIndex()
        try ix.add(json: doc(rows))
        let t = Date()
        for q in ["cedar", "bear creek", "eagle hollow trail", "pine 12"] { _ = ix.search(q, near: LonLat(-100, 40)) }
        let ms = Date().timeIntervalSince(t) * 1000 / 4
        print("SPEED trail search, 300,000 names: ms per search", Int(ms))
        XCTAssertLessThan(ms, 2000)
    }
}
