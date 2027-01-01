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
        // a word may be the park's, as long as one is on the name
        XCTAssertEqual(ix.search("landing zion", near: LonLat(-80, 35)).first?.name, "Angels Landing Trail")
        XCTAssertTrue(ix.search("landing yosemite", near: LonLat(-80, 35)).isEmpty)                  // but every word somewhere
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

    func testPlacesAndTownWords() throws {
        // The Narrows is a canyon (a place, no line); the trails beside it are trails. The Incline is in Manitou Springs.
        let o: [String: Any] = ["v": 1, "parks": ["Zion National Park", ""], "towns": ["Springdale", "Manitou Springs"],
            "regions": ["Utah", "Colorado"], "pkinds": ["Canyon"],
            "name": ["The Narrows", "The Narrows Day Hike Section", "Riverside Walk", "The Incline", "Narrows Trail", "Lake Trail"],
            "lon": [-11294700, -11294800, -11295000, -10492400, -15000000, -11295100],
            "lat": [3730500, 3729900, 3728500, 3885700, 6100000, 3728600],
            "bw": [10, 30, 20, 10, 20, 20], "bs": [10, 30, 20, 10, 20, 20], "be": [10, 30, 20, 10, 20, 20], "bn": [10, 30, 20, 10, 20, 20],
            "len": [0, 9000, 3500, 1400, 2000, 2000], "park": [0, 0, 0, 1, 1, 0], "town": [0, 0, 0, 1, 1, 0],
            "region": [0, 0, 0, 1, 0, 0], "kind": [2, 0, 0, 0, 0, 0], "pkind": [0, -1, -1, -1, -1, -1],
            "alt": [[3, "Manitou Incline"]]]
        var ix = TrailSearchIndex()
        try ix.add(json: try JSONSerialization.data(withJSONObject: o))
        let stl = LonLat(-90.6, 38.6)
        let r = ix.search("the narrows", near: stl)
        XCTAssertEqual(r.first?.name, "The Narrows"); XCTAssertEqual(r.first?.placeKind, "Canyon")
        XCTAssertEqual(r.first?.placeLine, "Canyon · Zion National Park · Springdale, Utah")
        XCTAssertTrue(r.contains { $0.name == "The Narrows Day Hike Section" && $0.placeKind == nil })
        // near the place: trails only, nearest first; never the place itself
        let near = ix.trailsNear(r[0].coord)
        XCTAssertEqual(near.first?.name, "The Narrows Day Hike Section"); XCTAssertFalse(near.contains { $0.placeKind != nil })
        XCTAssertFalse(near.contains { $0.name == "Narrows Trail" })                                   // far away
        XCTAssertEqual(ix.search("manitou incline", near: stl).first?.name, "The Incline")             // its other name
        // a town word beside a name word: found, ranked below full name matches
        let z = ix.search("narrows springdale", near: stl)
        XCTAssertEqual(Set(z.prefix(2).map(\.name)), ["The Narrows", "The Narrows Day Hike Section"])
        XCTAssertFalse(z.contains { $0.name == "Riverside Walk" })                                       // no word on its name
        let lake = ix.search("lake zion", near: stl)
        XCTAssertEqual(lake.first?.name, "Lake Trail")
    }

    func testPlacesNeverCrowdOutTrails() throws {
        var names: [String] = [], kinds: [Int] = [], pk: [Int] = []
        for i in 0..<30 { names.append("Eagle Rock \(i)"); kinds.append(2); pk.append(0) }
        for i in 0..<30 { names.append("Eagle Rock Trail \(i)"); kinds.append(0); pk.append(-1) }
        let n = names.count
        let o: [String: Any] = ["v": 1, "parks": [""], "towns": [""], "regions": ["Missouri"], "pkinds": ["Rock"], "name": names,
            "lon": (0..<n).map { -9000000 - $0 * 100 }, "lat": [Int](repeating: 3850000, count: n),
            "bw": [Int](repeating: 5, count: n), "bs": [Int](repeating: 5, count: n), "be": [Int](repeating: 5, count: n), "bn": [Int](repeating: 5, count: n),
            "len": [Int](repeating: 1000, count: n), "park": [Int](repeating: 0, count: n), "town": [Int](repeating: 0, count: n),
            "region": [Int](repeating: 0, count: n), "kind": kinds, "pkind": pk, "alt": [[Any]]()]
        var ix = TrailSearchIndex()
        try ix.add(json: try JSONSerialization.data(withJSONObject: o))
        let r = ix.search("eagle rock", near: LonLat(-90, 38.5), limit: 25)
        XCTAssertEqual(r.count, 25); XCTAssertLessThanOrEqual(r.filter { $0.placeKind != nil }.count, 8)
    }

    func testAmongTheSameNameFarAwayTheOneOthersAreNamedAfterFirst() throws {
        // a saddle called The Narrows nearer St. Louis, and Zion's canyon with trails named after it: Zion's first
        let o: [String: Any] = ["v": 1, "parks": ["", "Zion National Park"], "towns": ["Scotia", "Springdale"], "regions": ["Missouri", "Utah"],
            "pkinds": ["Saddle", "Canyon"],
            "name": ["The Narrows", "The Narrows", "The Narrows Day Hike Section", "Zion Narrows Top-Down Route"],
            "lon": [-9115000, -11294700, -11294800, -11293000], "lat": [3780000, 3730500, 3729900, 3732000],
            "bw": [5, 5, 30, 30], "bs": [5, 5, 30, 30], "be": [5, 5, 30, 30], "bn": [5, 5, 30, 30],
            "len": [0, 0, 9000, 26000], "park": [0, 1, 1, 1], "town": [0, 1, 1, 1], "region": [0, 1, 1, 1],
            "kind": [2, 2, 0, 1], "pkind": [0, 1, -1, -1], "alt": [[Any]]()]
        var ix = TrailSearchIndex()
        try ix.add(json: try JSONSerialization.data(withJSONObject: o))
        let r = ix.search("the narrows", near: LonLat(-90.6, 38.6))
        XCTAssertEqual(r.first?.region, "Utah"); XCTAssertEqual(r.first?.placeKind, "Canyon")
        // within 50 km the nearer one still comes first
        XCTAssertEqual(ix.search("the narrows", near: LonLat(-91.2, 37.8)).first?.region, "Missouri")
    }

    func testAParkIsAPlaceByItsOwnName() throws {
        // "Tent Rocks" is a monument whose trails don't carry that name; a Tent Rocks Trail elsewhere has it in its name
        let o: [String: Any] = ["v": 1, "parks": ["", "Kasha-Katuwe Tent Rocks National Monument"], "towns": ["Aztec", "Cochiti"],
            "regions": ["New Mexico"], "pkinds": [String](),
            "name": ["Tent Rocks Trail", "Cave Loop Trail", "Slot Canyon Trail", "Veterans Memorial Loop Trail"],
            "lon": [-10800000, -10641500, -10642500, -10640500], "lat": [3680000, 3565700, 3565800, 3565300],
            "bw": [20, 10, 10, 10], "bs": [20, 10, 10, 10], "be": [20, 10, 10, 10], "bn": [20, 10, 10, 10],
            "len": [3000, 1200, 2300, 1600], "park": [0, 1, 1, 1], "town": [0, 1, 1, 1], "region": [0, 0, 0, 0],
            "kind": [0, 0, 0, 0], "pkind": [-1, -1, -1, -1], "alt": [[Any]]()]
        var ix = TrailSearchIndex()
        try ix.add(json: try JSONSerialization.data(withJSONObject: o))
        let r = ix.search("tent rocks", near: LonLat(-90.6, 38.6))
        XCTAssertEqual(r.first?.name, "Kasha-Katuwe Tent Rocks National Monument"); XCTAssertEqual(r.first?.placeKind, "Park")
        XCTAssertTrue(r.contains { $0.name == "Tent Rocks Trail" })
        XCTAssertEqual(Set(ix.trailsNear(r[0].coord).map(\.name)), ["Cave Loop Trail", "Slot Canyon Trail", "Veterans Memorial Loop Trail"])
        // a word or two of a long park name is not its name: "rocks" alone doesn't put the monument first
        XCTAssertNotEqual(ix.search("rocks", near: LonLat(-108, 36.8)).first?.placeKind, "Park")
    }
}
