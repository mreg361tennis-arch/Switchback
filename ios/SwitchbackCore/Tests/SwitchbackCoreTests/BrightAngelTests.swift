import XCTest
@testable import SwitchbackCore

/// Grand Canyon's South Rim, a cut of our own map data (OpenStreetMap trails, 0.7.5 network measured on the full line and
/// the slope). A title that names its start and its turnaround: the walk from that trailhead to that place is the one
/// offered, not a copy from a car park farther back, and not a shorter walk that turns around before the place. On our map
/// Havasupai Gardens is 4.8 mi from the trailhead (the page says 9.0 mi there and back), so the card gives both figures.
final class BrightAngelTests: XCTestCase {
    struct Fixture: Decodable { var network: TrailNetwork; var trails: [Trail]; var places: [Place] }

    func build(_ name: String, miles: Double, feet: Double, type: String) throws -> [HikeBuilder.Built] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "bright-angel", withExtension: "json", subdirectory: "Fixtures"))
        let f = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        let b = RouteBuilder(network: f.network, trails: f.trails, places: f.places)
        let page = AllTrailsPage(name: name, miles: miles, gainFeet: feet, routeType: type, near: "Grand Canyon Village", region: "Arizona", url: "x")
        return HikeBuilder.build(page, at: LonLat(-112.1436, 36.0573), places: f.places, builder: b, id: "ba", timeLimit: 10)
    }

    func testNamedTrailheadAndTheClosestLengthWin() throws {
        let r = try build("Bright Angel Trail to Havasupai Gardens", miles: 9.0, feet: 3018, type: "Out & back")
        let fit = try XCTUnwrap(r.first(where: \.fits), "\(r.map { ($0.trail.start, $0.fits, $0.score, $0.trail.lengthM / 1609.344) })")
        XCTAssertEqual(fit.trail.lengthM / 1609.344, 9.6, accuracy: 0.2, "\(r.map { ($0.trail.start, $0.fits, $0.score, $0.trail.lengthM / 1609.344) })")
        XCTAssertLessThan(Geo.distance(fit.trail.start, LonLat(-112.143631, 36.057282)), 150)
        XCTAssertLessThan(Geo.distance(try XCTUnwrap(fit.trail.coords.last), LonLat(-112.126628, 36.078939)), 400)
        XCTAssertTrue((fit.trail.matchNote ?? "").contains("AllTrails 9.0 mi"), fit.trail.matchNote ?? "")
    }
}
