import XCTest
@testable import SwitchbackCore

/// Spur Cross Ranch (Cave Creek, AZ): a piece of our own map data (OpenStreetMap trails, the 0.7.5 network with trail
/// pieces and road links). AllTrails' "Spur Cross, Metate, Boca Grande, and Dragonfly Loop" is a closed 4.9 mi walk using
/// all four trails, nothing walked twice. The app's own search has to build it.
final class SpurCrossTests: XCTestCase {
    struct Fixture: Decodable { var network: TrailNetwork; var trails: [Trail]; var places: [Place] }

    func fixture() throws -> Fixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "spur-cross", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    func build(_ name: String, miles: Double, feet: Double, web: LookupNames? = nil) throws -> [HikeBuilder.Built] {
        let f = try fixture()
        let b = RouteBuilder(network: f.network, trails: f.trails, places: f.places)
        let page = AllTrailsPage(name: name, miles: miles, gainFeet: feet, routeType: "Loop", near: "Cave Creek", region: "Arizona", url: "x")
        return HikeBuilder.build(page, at: LonLat(-111.9520, 33.8862), places: f.places, builder: b, id: "spur", timeLimit: 10, web: web)
    }

    func testFourTrailLoopIsBuilt() throws {
        let r = try build("Spur Cross, Metate, Boca Grande, and Dragonfly Loop", miles: 4.9, feet: 433)
        let fit = try XCTUnwrap(r.first(where: \.fits), "\(r.map { ($0.trail.lengthM / 1609.344, $0.coverage, $0.trail.matchNote ?? "") })")
        XCTAssertEqual(fit.trail.lengthM / 1609.344, 4.9, accuracy: 0.35)
        XCTAssertTrue(ProbableRoute.closes(fit.trail.coords))
        let note = fit.trail.matchNote ?? ""
        for n in ["Spur Cross", "Metate", "Boca Grande", "Dragonfly"] { XCTAssertTrue(note.contains(n), "\(n) missing: \(note)") }
        XCTAssertFalse(note.contains("Matched"))
    }

    func testThreeTrailLoopIsBuilt() throws {
        let r = try build("Spur Cross, Dragonfly, and Boca Grande Loop", miles: 3.8, feet: 380)
        // no start is named: the one loop is a best guess (0.7.5), still built and drawn as one
        let fit = try XCTUnwrap(HikeBuilder.bestGuess(r, near: LonLat(-111.9520, 33.8862), pageGainFeet: 380), "\(r.map { ($0.trail.start, $0.fits, $0.score, $0.trail.lengthM / 1609.344) })")
        XCTAssertEqual(fit.trail.lengthM / 1609.344, 3.8, accuracy: 0.3)
        XCTAssertTrue(ProbableRoute.closes(fit.trail.coords))
    }

    /// The web's text names the trailhead: the walk from that trailhead comes first, and it is the one fit offered.
    func testWebTrailheadComesFirst() throws {
        let web = LookupNames(town: "Cave Creek", trailhead: "Spur Cross Trailhead", trails: ["Spur Cross Trail", "Metate Trail", "Boca Grande Trail", "Dragonfly Trail"])
        let r = try build("Spur Cross, Metate, Boca Grande, and Dragonfly Loop", miles: 4.9, feet: 433, web: web)
        let fits = r.filter(\.fits)
        XCTAssertFalse(fits.isEmpty)
        // the walk starts at the lot the web names; its line may begin where the lot's road meets the trail
        XCTAssertTrue((fits[0].trail.matchNote ?? "").contains("from Spur Cross Trail Trailhead"), "\(r.map { ($0.fits, $0.score, $0.trail.lengthM / 1609.344, String(($0.trail.matchNote ?? "").prefix(110))) })")
        XCTAssertLessThan(Geo.distance(fits[0].trail.start, LonLat(-111.952015, 33.886241)), 400, "\(r.map { ($0.trail.start, $0.fits, $0.score, $0.trail.lengthM / 1609.344, String(($0.trail.matchNote ?? "").prefix(160))) })")
    }
}
