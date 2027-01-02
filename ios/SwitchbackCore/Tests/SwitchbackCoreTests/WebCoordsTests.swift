import XCTest
@testable import SwitchbackCore

/// 0.7.6: coordinates printed on the web as a source for placing a hike. Texts are made up for the tests.
final class WebCoordsTests: XCTestCase {
    func testReadsTheUsualWaysOfPrintingAPoint() {
        let a = WebCoords.extract("Parking GPS: 51.32684, -116.1834 (lot fills early)")
        XCTAssertEqual(a.count, 1); XCTAssertEqual(a[0].lat, 51.32684, accuracy: 1e-6); XCTAssertEqual(a[0].lon, -116.1834, accuracy: 1e-6)
        let b = WebCoords.extract("Trailhead at 51.3266° N, 116.1834° W.")
        XCTAssertEqual(b.first?.lon ?? 0, -116.1834, accuracy: 1e-6)
        let c = WebCoords.extract("Start: N 51.32664 W 116.18344")
        XCTAssertEqual(c.first?.lat ?? 0, 51.32664, accuracy: 1e-6)
        let d = WebCoords.extract("GPS N 36° 14.123' W 112° 03.456'")
        XCTAssertEqual(d.first?.lat ?? 0, 36 + 14.123 / 60, accuracy: 1e-6); XCTAssertEqual(d.first?.lon ?? 0, -(112 + 3.456 / 60), accuracy: 1e-6)
        let e = WebCoords.extract("51°19'36.6\"N 116°11'00.4\"W")
        XCTAssertEqual(e.first?.lat ?? 0, 51 + 19 / 60 + 36.6 / 3600, accuracy: 1e-6)
    }

    func testYearsAndDistancesAreNotPlaces() {
        XCTAssertTrue(WebCoords.extract("Opened in 1912, 2.3 miles, 1,200 ft, 4.5 stars").isEmpty)
        XCTAssertTrue(WebCoords.extract("Elevation 1.234 km, 2.345 km").count <= 1)   // a pair of small numbers is still checked by region
    }

    func testSiteNames() {
        XCTAssertEqual(WebCoords.site("https://www.trailforks.com/trails/x"), "trailforks.com")
        XCTAssertEqual(WebCoords.site("https://parks.canada.ca/x"), "canada.ca")
        XCTAssertEqual(WebCoords.site("https://www.doc.govt.nz/x"), "doc.govt.nz")
        XCTAssertEqual(WebCoords.site("https://www.walkhighlands.co.uk/x"), "walkhighlands.co.uk")
    }

    func testTwoSitesWithin300mAgree() {
        let r = [WebResult(url: "https://www.trailforks.com/a", text: "Trailhead 51.32684, -116.1834"),
                 WebResult(url: "https://hikealberta.ca/b", text: "Park at 51.3266, -116.1834 by the lodge")]
        guard case .agreed(let p, let sites)? = WebCoords.verdict(WebCoords.sightings(r), anchors: []).first else { return XCTFail() }
        XCTAssertEqual(sites, ["hikealberta.ca", "trailforks.com"])
        XCTAssertEqual(p.lat, 51.3267, accuracy: 0.001)
    }

    func testOneSiteAloneIsNotEnoughButOneNearOurListIs() {
        let r = [WebResult(url: "https://parkwolf.app/a", text: "Trailhead coordinates 51.32664, -116.18344")]
        XCTAssertEqual(WebCoords.verdict(WebCoords.sightings(r), anchors: []), [.disagreed(count: 1)])
        let near = LonLat(-116.18761, 51.32253)     // the name list's point for the trail, about 550 m away
        guard case .agreed? = WebCoords.verdict(WebCoords.sightings(r), anchors: [near]).first else { return XCTFail() }
        let far = LonLat(-116.18, 51.43)            // 12 km away
        XCTAssertEqual(WebCoords.verdict(WebCoords.sightings(r), anchors: [far]), [.disagreed(count: 1)])
    }

    func testCopiesOfOneSiteCountOnce() {
        let text = "Moraine Lake shoreline walk. Parking 51.32684, -116.1834. Arrive early."
        let r = [WebResult(url: "https://www.example-a.com/x", text: text), WebResult(url: "https://www.example-a.com/y", text: "51.3266, -116.1834"),
                 WebResult(url: "https://copycat.net/z", text: text)]
        XCTAssertEqual(WebCoords.verdict(WebCoords.sightings(r), anchors: []), [.disagreed(count: 1)])
    }

    func testAllTrailsNeverCounts() {
        let r = [WebResult(url: "https://www.alltrails.com/trail/x", text: "51.32684, -116.1834"),
                 WebResult(url: "https://www.trailforks.com/a", text: "51.3266, -116.1834")]
        XCTAssertEqual(WebCoords.verdict(WebCoords.sightings(r), anchors: []), [.disagreed(count: 1)])
    }

    func testOutsideThePagesRegionIsDropped() {
        let r = [WebResult(url: "https://a.com/x", text: "51.32684, -116.1834"), WebResult(url: "https://b.com/y", text: "51.3266, -116.1834")]
        XCTAssertEqual(WebCoords.verdict(WebCoords.sightings(r), anchors: [], keep: { _ in false }), [.none])
    }

    func testRegions() {
        XCTAssertTrue(PlaceRegion.matches(page: "Alberta", place: "Canada"))
        XCTAssertFalse(PlaceRegion.matches(page: "Alberta", place: "New Zealand"))
        XCTAssertTrue(PlaceRegion.matches(page: "Utah", place: "Utah / Arizona"))
        XCTAssertFalse(PlaceRegion.matches(page: "Utah", place: "Colorado"))
        XCTAssertTrue(PlaceRegion.matches(page: "Scotland", place: "United Kingdom"))
    }

    func testReportSaysWhichSourcesAnswered() {
        XCTAssertEqual(PlaceReport.web([], coords: nil, namesPlaced: nil), "The web wasn't searched.")
        XCTAssertEqual(PlaceReport.web([("Tavily", .noKey), ("Exa", .noKey)], coords: nil, namesPlaced: nil),
                       "The web wasn't searched: no Tavily or Exa key is saved.")
        XCTAssertTrue(PlaceReport.web([("Tavily", .refused(401)), ("Exa", .noKey)], coords: nil, namesPlaced: nil)
            .hasPrefix("The web wasn't searched (Tavily: the key was refused (error 401)"))
        XCTAssertTrue(PlaceReport.web([("Tavily", .late)], coords: nil, namesPlaced: nil).contains("no answer in time"))
        let s = PlaceReport.web([("Tavily", .results(5))], coords: .disagreed(count: 2), namesPlaced: false)
        XCTAssertTrue(s.hasPrefix("The web was searched (Tavily: searched, 5 results)."))
        XCTAssertTrue(s.contains("2 printed points didn't agree"))
        XCTAssertTrue(s.contains("None of the names"))
        XCTAssertTrue(PlaceReport.web([("Tavily", .results(5))], coords: .agreed(LonLat(0, 1), sites: ["a.com", "b.org"]), namesPlaced: nil)
            .contains("a.com and b.org agree"))
    }

    func testNameListPlacesByRegion() throws {
        let j: [String: Any] = ["v": 1, "parks": ["", "Banff National Park"], "towns": ["", "Lake Louise"], "regions": ["Canada", "New Zealand"], "pkinds": [],
            "name": ["Moraine Lake Shoreline", "Moraine Lake Shoreline", "Lake Agnes Trail"],
            "lon": [-11618761, 17000000, -11623000], "lat": [5132253, -4300000, 5141000],
            "bw": [10, 10, 10], "bs": [10, 10, 10], "be": [10, 10, 10], "bn": [10, 10, 10], "len": [1167, 900, 3000],
            "park": [1, 0, 1], "town": [1, 0, 1], "region": [0, 1, 0], "kind": [0, 0, 0], "pkind": [-1, -1, -1], "alt": [[2, "Agnes Lake Path"]]]
        var ix = TrailSearchIndex()
        try ix.add(json: JSONSerialization.data(withJSONObject: j))
        let hits = ix.named("Moraine Lake Shoreline Trail", region: "Alberta")
        XCTAssertEqual(hits.count, 1); XCTAssertEqual(hits.first?.coord.lat ?? 0, 51.32253, accuracy: 1e-5)
        XCTAssertEqual(ix.named("Agnes Lake Path", region: "Alberta").count, 1)     // by its other name
        XCTAssertTrue(ix.named("Banff", region: "Alberta").allSatisfy { $0.placeKind != nil || $0.name.contains("Banff") })
    }

    // made-up answers for the web step (0.7.6)
    func testKeyRefusedOrOutOfSearches() {
        XCTAssertEqual(WebAnswer.from(status: 401, error: false), .refused(401))
        XCTAssertEqual(WebAnswer.from(status: 432, error: false), .refused(432))
        XCTAssertEqual(WebAnswer.from(status: 500, error: false), .failed(500))
        XCTAssertNil(WebAnswer.from(status: 200, error: false))
        XCTAssertTrue(WebAnswer.refused(432).said("Tavily").contains("out of searches"))
        XCTAssertTrue(WebAnswer.refused(401).said("Tavily").contains("the key was refused"))
        let msg = PlaceReport.web([("Tavily", .refused(401)), ("Exa", .noKey)], coords: nil, namesPlaced: nil)
        XCTAssertTrue(msg.hasPrefix("The web wasn't searched"))
        // nothing from the web: the spot stays unconfirmed
        XCTAssertEqual(WebPlacing.decide(agreed: [], namePoints: [], pending: LonLat(-116.18, 51.32)), .unsettled)
    }

    func testNoAnswerInTime() {
        XCTAssertEqual(WebAnswer.from(status: nil, error: true), .late)
        XCTAssertEqual(PlaceReport.web([("Tavily", .late), ("Exa", .late)], coords: nil, namesPlaced: nil),
                       "The web wasn't searched (Tavily: no answer in time; Exa: no answer in time).")
    }

    func testResultsReadButNoNamePlaced() {
        let moraine = LonLat(-116.186, 51.322)
        // the names the results gave aren't found on the map: nothing is confirmed, and the message says so
        XCTAssertEqual(WebPlacing.decide(agreed: [], namePoints: [], pending: moraine), .unsettled)
        let s = PlaceReport.web([("Tavily", .results(5))], coords: WebCoords.Verdict.none, namesPlaced: false)
        XCTAssertTrue(s.hasPrefix("The web was searched (Tavily: searched, 5 results)."))
        XCTAssertTrue(s.contains("No coordinates were printed"))
        XCTAssertTrue(s.contains("None of the names the results gave were found"))
        // a town 11.5 km off (Lake Louise) no longer confirms the spot; a name 1 km off does
        XCTAssertEqual(WebPlacing.decide(agreed: [], namePoints: [LonLat(-116.177, 51.4254)], pending: moraine), .unsettled)
        XCTAssertEqual(WebPlacing.decide(agreed: [], namePoints: [LonLat(-116.18, 51.33)], pending: moraine), .confirmed(moraine))
    }

    func testResultsWithCoordinates() {
        let r = [WebResult(url: "https://www.parkssite.ca/moraine", text: "Trailhead at 51.3217, -116.1860 by the lodge"),
                 WebResult(url: "https://hikeblog.example.com/banff", text: "Start: 51.32190 N, 116.18550 W"),
                 WebResult(url: "https://www.alltrails.com/trail/x", text: "51.5000, -116.0000")]
        let v = WebCoords.verdict(WebCoords.sightings(r), anchors: [])
        guard case .agreed(let p, let sites)? = v.first else { return XCTFail("\(v)") }
        XCTAssertEqual(sites, ["example.com", "parkssite.ca"])
        XCTAssertEqual(WebPlacing.decide(agreed: [(p, sites)], namePoints: [], pending: nil), .byCoords(p, sites: sites))
        // two spots that each agree: hers to choose, never picked for her
        let q = LonLat(-115.9, 51.2)
        XCTAssertEqual(WebPlacing.decide(agreed: [(p, sites), (q, ["a.com", "b.org"])], namePoints: [], pending: nil), .several([p, q]))
        XCTAssertTrue(PlaceReport.web([("Tavily", .results(3))], coords: v.first, namesPlaced: nil).contains("agree"))
    }

    func testATownIsNotATrail() {
        XCTAssertTrue(PlaceKind.isOnlyAPlace(name: "Lake Louise", locality: "Lake Louise", subArea: nil, area: "AB", country: "Canada"))
        XCTAssertTrue(PlaceKind.isOnlyAPlace(name: "Alberta", locality: nil, subArea: nil, area: "Alberta", country: "Canada"))
        XCTAssertFalse(PlaceKind.isOnlyAPlace(name: "Moraine Lake", locality: "Lake Louise", subArea: nil, area: "AB", country: "Canada"))
        XCTAssertEqual(PlaceRegion.country(ofPage: "Alberta"), "Canada")
        XCTAssertNil(PlaceRegion.country(ofPage: "Lombardy"))
    }

    func testACommonNameNeedsTwoSites() {
        // "Lost Lake Trail": the name list has it all over Oregon; one site's point near one of them proves nothing
        let lists = [LonLat(-121.8225, 45.4958), LonLat(-123.5787, 45.8265), LonLat(-124.4296, 43.0233)]
        let one = [WebResult(url: "https://trailsdirectory.com/x", text: "Trailhead coordinates: 43.02328, -124.42958")]
        XCTAssertEqual(WebCoords.verdict(WebCoords.sightings(one), anchors: lists), [.disagreed(count: 1)])
        XCTAssertEqual(WebCoords.verdict(WebCoords.sightings(one), anchors: [lists[2]]).count, 1)
        if case .agreed = WebCoords.verdict(WebCoords.sightings(one), anchors: [lists[2]])[0] {} else { XCTFail() }
    }

    func testLinksAndTypesetPoints() {
        XCTAssertEqual(WebCoords.extract("destination=45.49585%2C-121.82248").count, 1)
        XCTAssertEqual(WebCoords.extract("forecast?lat=40.311932952575&lon=-105.645692702295").first?.lat ?? 0, 40.3119, accuracy: 1e-3)
        XCTAssertEqual(WebCoords.extract("data=!3d37.7349161!4d-119.5665017").first?.lon ?? 0, -119.5665, accuracy: 1e-3)
        let p = WebCoords.extract("Point GPS : 48\u{B0}49\u{2019}29.7\u{2033}N 3\u{B0}28\u{2019}48.7\u{2033}W").first
        XCTAssertEqual(p?.lat ?? 0, 48.8249, accuracy: 1e-3); XCTAssertEqual(p?.lon ?? 0, -3.4802, accuracy: 1e-3)
    }

    func testOurMapAndTheNameListAreOneSource() {
        // both OpenStreetMap: never enough together (the frozen 0.7.6 counted them as two)
        XCTAssertNil(PlaceAgreement.trusted(osm: true, apple: false, web: false, described: false, titleParts: 1))
        XCTAssertEqual(PlaceAgreement.trusted(osm: true, apple: true, web: false, described: false, titleParts: 1),
                       [PlaceAgreement.osm, PlaceAgreement.apple])
        XCTAssertEqual(PlaceAgreement.trusted(osm: true, apple: false, web: false, described: true, titleParts: 1),
                       [PlaceAgreement.osm, PlaceAgreement.description])
        XCTAssertNil(PlaceAgreement.trusted(osm: false, apple: false, web: false, described: true, titleParts: 2))
        // the words say what really agreed
        XCTAssertEqual(PlaceAgreement.said([PlaceAgreement.osm, PlaceAgreement.description]),
                       "OpenStreetMap (your map or the trail-name list) and names in the page's description")
    }

    func testSeveralPlacesAreCardsToPick() {
        let page = AllTrailsPage(name: "Falls Trail", miles: 3.2, gainFeet: 1000, routeType: "Loop", near: nil, region: "pennsylvania",
                                 url: "https://www.alltrails.com/trail/us/pennsylvania/x")
        let c = PlaceChoice.card(page, at: LonLat(-76.29, 41.33), town: "Benton", index: 0, id: "at-x")
        XCTAssertEqual(c.subtitle, "Place not verified"); XCTAssertEqual(c.locality, "Benton"); XCTAssertEqual(c.noRoute, true)
        XCTAssertEqual(c.start.lat, 41.33, accuracy: 1e-9)
        XCTAssertTrue(PlaceChoice.note(page, count: 67).hasPrefix("67 places fit its name; these are the 3"))
        let p = PlaceChoice.picked(c, page: page, of: 67, by: PlaceAgreement.osm, webSaid: "The web wasn't searched.")
        XCTAssertTrue(p.matchNote!.hasPrefix("Place not verified: you picked this place near Benton from 67 places"))
    }

    // descriptions written for these tests, right and misleading
    func testTheDescriptionNeedsTwoSpecificNames() {
        let title = "Moraine Lake Shoreline Trail"
        let near = ["Consolation Lakes Trail", "Rockpile Trail", "Tower of Babel", "Lake Louise", "River Trail", "Summit Trail"]
        let right = "Start at the Rockpile near the lodge, with the Tower of Babel rising above the lake's north shore."
        XCTAssertEqual(DescriptionSupport.names(in: right, near: near, elsewhere: [], title: title), ["Rockpile Trail", "Tower of Babel"])
        XCTAssertTrue(DescriptionSupport.supports(right, near: near, elsewhere: [], title: title))
        // one specific name is not enough
        let one = "A short walk from the Rockpile along the water."
        XCTAssertFalse(DescriptionSupport.supports(one, near: near, elsewhere: [], title: title))
        // generic names never count: "river trail" and "summit" are in the text, and near the spot
        let generic = "Follow the river trail to the summit, then return along the shore."
        XCTAssertTrue(DescriptionSupport.names(in: generic, near: near, elsewhere: [], title: title).isEmpty)
        // whole words only: "Towering" is not "Tower"
        XCTAssertFalse(DescriptionSupport.supports("Towering cliffs of Babel and a rockpile.", near: near, elsewhere: [], title: title))
        // names also found at the other candidate places prove nothing
        XCTAssertFalse(DescriptionSupport.supports(right, near: near, elsewhere: ["Rockpile Trail"], title: title))
    }

    func testACommonNearbyTrailNameDoesNotPlaceAWrongSpot() {
        // misleading: the text mentions Lost Lake and a Lakeshore Trail, common names found near many wrong spots too
        let text = "The hike passes Lost Lake and joins the Lakeshore Trail before the Huckleberry Mountain junction."
        let nearWrong = ["Lost Lake Trail", "Lakeshore Trail", "Old Skyline Trail"]
        XCTAssertFalse(DescriptionSupport.supports(text, near: nearWrong, elsewhere: ["Lost Lake Trail"], title: "Lost Lake Loop"))
        // near the right spot: Huckleberry Mountain Trail and Lakeshore Trail, not at the other places
        let nearRight = ["Huckleberry Mountain Trail", "Lakeshore Trail", "Lost Lake Trail"]
        XCTAssertEqual(DescriptionSupport.names(in: text, near: nearRight, elsewhere: ["Old Skyline Trail"], title: "Lost Lake Loop"),
                       ["Huckleberry Mountain Trail"])
        XCTAssertFalse(DescriptionSupport.supports(text, near: nearRight, elsewhere: ["Old Skyline Trail"], title: "Lost Lake Loop"))
    }

    func testAPickedPlaceSaysSo() {
        let page = AllTrailsPage(name: "Mist Trail", miles: 5.4, gainFeet: 2000, routeType: "Out & back", near: nil, region: "california",
                                 url: "https://www.alltrails.com/trail/us/california/x")
        XCTAssertEqual(PlaceChoice.pickedNote(town: "Yosemite Valley", of: 5, page: page, by: PlaceAgreement.osm),
                       "You picked this place near Yosemite Valley from 5 places that fit Mist Trail, found by OpenStreetMap (your map or the trail-name list).")
    }

    // a brochure printing several places (visitor centre, campground, trailhead, gondola), copied by two sites; the
    // coordinates here are made up for the test, about where such places would be
    func testABrochureOfSeveralPlacesDoesNotHideTheSpotMoreSitesPrint() {
        let vc = LonLat(-116.1772, 51.4253), camp = LonLat(-116.1780, 51.4170), trailhead = LonLat(-116.2143, 51.4165), gondola = LonLat(-116.1630, 51.4415)
        var s: [WebCoords.Sighting] = []
        for h in ["brochure-one.example", "brochure-two.example"] { for p in [vc, camp, trailhead, gondola] { s.append(.init(host: h, point: p)) } }
        // two more sites print the trailhead alone
        let more = s + [.init(host: "hikes.example", point: LonLat(-116.2140, 51.4166)), .init(host: "parks.example", point: LonLat(-116.2146, 51.4163))]
        guard case .agreed(let p, let sites) = WebCoords.verdict(more, anchors: [])[0] else { return XCTFail("no agreement") }
        XCTAssertLessThan(Geo.distance(p, trailhead), 300)
        XCTAssertEqual(sites.count, 4)
        // only the brochure's two copies: the spot nearest the title's names on the map wins, not the first one printed
        guard case .agreed(let q, _) = WebCoords.verdict(s, anchors: [LonLat(-116.2120, 51.4170)])[0] else { return XCTFail("no agreement") }
        XCTAssertLessThan(Geo.distance(q, trailhead), 300)
        // a page that prints one place alone beats a page that prints it among others, at equal support
        let alone = [WebCoords.Sighting(host: "a.example", point: trailhead), .init(host: "b.example", point: LonLat(-116.2141, 51.4166))]
        guard case .agreed(let r, _) = WebCoords.verdict(s.filter { $0.point != trailhead } + alone, anchors: [])[0] else { return XCTFail("no agreement") }
        XCTAssertLessThan(Geo.distance(r, trailhead), 300)
    }

    // page text written for this test, in the layout of a trail page's header
    func testTheParkUnderTheName() {
        let text = "Lake Louise Lakeshore\nEasy • 4.6 (1,234) • Banff National Park\nPhotos (500)\nGet to know this 4.5-km out-and-back trail."
        XCTAssertEqual(ParkName.read(text, after: "Lake Louise Lakeshore"), "Banff National Park")
        // the page's path above the name (written for this test, in that layout)
        let crumbs = "Search\nCanada\n/\nAlberta\n/\nBanff National Park\n/\nLake Louise Lakeshore\nLake Louise Lakeshore\nEasy • 4.8"
        XCTAssertEqual(ParkName.read(crumbs, after: "Lake Louise Lakeshore"), "Banff National Park")
        XCTAssertEqual(ParkName.read("Sentier des Douaniers\nModerate • Parc naturel régional d'Armorique\n", after: "Sentier des Douaniers"),
                       "Parc naturel régional d'Armorique")
        // no park printed: nothing, and the trail's own name is never taken for a park
        XCTAssertNil(ParkName.read("Falls Trail\nHard • 4.8 (900)\nLength 3.2 mi", after: "Falls Trail"))
        XCTAssertNil(ParkName.read("Central Park Loop\nEasy\nCentral Park\n", after: "Central Park Loop"))
        // a reviewer's words further down never count
        XCTAssertNil(ParkName.read("Cascade Falls\nEasy\n4.5 mi\nLength\nElevation\nRoute\nReviews: better than Zion National Park", after: "Cascade Falls"))
    }

    func testCandidatesOutsideTheParkNeverDecide() {
        let banff = ParkArea(name: "Banff National Park", bbox: [-116.6, 50.7, -115.5, 52.2], by: "test")
        let lakeLouise = LonLat(-116.2143, 51.4165), foothills = LonLat(-114.2, 50.6), justOutside = LonLat(-115.46, 51.0)
        XCTAssertEqual(banff.keep([foothills, lakeLouise]), [lakeLouise])
        XCTAssertTrue(banff.contains(justOutside))          // a trailhead just outside: within the margin
        XCTAssertEqual(banff.keep([foothills]), [foothills]) // nothing inside: as before
    }

    // page texts written for these tests
    func testPrintedCoordinatesAreSureOnlyAtTheStart() {
        let start = WebCoords.extractNear("Trailhead parking: 28.2466, 83.8050. Follow the stone steps up.")
        XCTAssertEqual(start.count, 1); XCTAssertTrue(start[0].1)
        let top = WebCoords.extractNear("The viewpoint at the top of the hill sits at 28.4002, 83.6893, with views of the range.")
        XCTAssertEqual(top.count, 1); XCTAssertFalse(top[0].1)
        let other = WebCoords.extractNear("Parkplatz Seceda: 46.5744, 11.7233") + WebCoords.extractNear("登山口 35.3950, 138.7320")
        XCTAssertTrue(other.allSatisfy(\.1))
        // a map card's accessibility note is no start, and a point labeled as the summit stays the summit even with
        // "Start" further off (texts written for this test)
        XCTAssertFalse(WebCoords.extractNear("Services: No wheelchair-accessible car park Coordinates: 28.4003169, 83.6891699")[0].1)
        XCTAssertFalse(WebCoords.extractNear("Summit -41.68456°, 145.95128° GDA2020 ... Start at the Ronny Creek car park")[0].1)
        XCTAssertTrue(WebCoords.extractNear("Start at the Ronny Creek car park: -41.6357, 145.9496. The summit is 6 km on.")[0].1)
        // two sites print the summit, one of them also prints the car park near it: only that point is tied to the start
        let s = [WebCoords.Sighting(host: "a.example", point: LonLat(83.6893, 28.4002)), .init(host: "b.example", point: LonLat(83.6895, 28.4001)),
                 .init(host: "b.example", point: LonLat(83.8050, 28.2466), atStart: true)]
        XCTAssertFalse(WebCoords.tiedToStart(LonLat(83.6894, 28.4001), s))
        XCTAssertTrue(WebCoords.tiedToStart(LonLat(83.8051, 28.2467), s))
        func page(_ mi: Double, _ t: String) -> AllTrailsPage {
            AllTrailsPage(name: "Poon Hill Trek: Tadapani - Ghandruk", miles: mi, gainFeet: 1000, routeType: t, near: nil, region: "gandaki", url: "x")
        }
        XCTAssertFalse(WebCoords.isShort(page(4.0, "Point to point")))   // a 6.4 km stage: start and end are apart
        XCTAssertTrue(WebCoords.isShort(page(2.0, "Out & back")))         // 1.6 km one way: one place
    }
}

