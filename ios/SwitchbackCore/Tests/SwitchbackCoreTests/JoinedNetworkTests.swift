import XCTest
@testable import SwitchbackCore

/// 0.7.5: Directions across map squares. Two squares side by side at lon -112; each carries the other's trail a few
/// km past the edge (as the data does), so the stretch near the edge is held twice.
final class JoinedNetworkTests: XCTestCase {
    let y = 34.5
    func P(_ lon: Double) -> LonLat { LonLat(lon, y) }
    func line(_ a: Double, _ b: Double) -> [LonLat] { stride(from: a, through: b, by: 0.005).map(P) + [P(b)] }
    func len(_ c: [LonLat]) -> Double { Geo.length(c) }

    /// West square: its own trail from -112.10 to -112.00, and the east square's trail as a link to -111.95.
    /// East square: the west square's trail as a link from -112.05, and its own from -112.00 to -111.90.
    func squares(gapM: Double = 0) -> [JoinedNetwork.Part] {
        let shift = gapM / (111_320 * cos(y * .pi / 180))
        let wOwn = line(-112.10, -112.00), wLink = line(-112.00, -111.95)
        let west = TrailNetwork(nodes: [P(-112.10), P(-112.00), P(-111.95)], connectors: [wOwn, wLink], edges: [
            NetEdge(line: "c0", a0: 0, a1: len(wOwn), n0: 0, n1: 1, length: len(wOwn)),
            NetEdge(line: "c1", a0: 0, a1: len(wLink), n0: 1, n1: 2, length: len(wLink))], connectorNames: ["West Trail", "East Trail"])
        let eLink = line(-112.05, -112.00).map { LonLat($0.lon + shift, $0.lat) }, eOwn = line(-112.00, -111.90).map { LonLat($0.lon + shift, $0.lat) }
        let east = TrailNetwork(nodes: [P(-112.05 + shift), P(-112.00 + shift), P(-111.90 + shift)], connectors: [eLink, eOwn], edges: [
            NetEdge(line: "c0", a0: 0, a1: len(eLink), n0: 0, n1: 1, length: len(eLink)),
            NetEdge(line: "c1", a0: 0, a1: len(eOwn), n0: 1, n1: 2, length: len(eOwn))], connectorNames: ["West Trail", "East Trail"])
        return [JoinedNetwork.Part(network: west, bbox: [-113, 34, -112, 35]), JoinedNetwork.Part(network: east, bbox: [-112, 34, -111, 35])]
    }

    func testATripAcrossTwoSquaresIsOneWalkCountedOnce() throws {
        let net = JoinedNetwork.join(squares())
        let b = RouteBuilder(network: net, trails: [])
        let a = try XCTUnwrap(b.snap(P(-112.09), within: 50)), z = try XCTUnwrap(b.snap(P(-111.91), within: 50))
        let path = try XCTUnwrap(b.path(from: a, to: z))
        let walked = path.reduce(0) { $0 + $1.length }
        XCTAssertEqual(walked, Geo.distance(P(-112.09), P(-111.91)), accuracy: 30)
        // each stretch once: the copies near the edge were left with the square they lie outside
        XCTAssertEqual(net.edges.count, 2)
    }

    func testSquaresNeverJoinAcrossAGap() {
        let net = JoinedNetwork.join(squares(gapM: 20))
        let b = RouteBuilder(network: net, trails: [])
        guard let a = b.snap(P(-112.09), within: 50), let z = b.snap(P(-111.91), within: 60) else { return }
        XCTAssertNil(b.path(from: a, to: z))
    }

    func testThreeSquaresInARow() throws {
        let two = squares()
        // a third square east of the second, joined to it at -111.00
        let mid = line(-112.00, -111.00), far = line(-111.00, -110.50)
        let east = TrailNetwork(nodes: [P(-112.00), P(-111.00)], connectors: [mid], edges: [
            NetEdge(line: "c0", a0: 0, a1: len(mid), n0: 0, n1: 1, length: len(mid))], connectorNames: ["East Trail"])
        let third = TrailNetwork(nodes: [P(-111.00), P(-110.50)], connectors: [far], edges: [
            NetEdge(line: "c0", a0: 0, a1: len(far), n0: 0, n1: 1, length: len(far))], connectorNames: ["Far Trail"])
        let net = JoinedNetwork.join([two[0], JoinedNetwork.Part(network: east, bbox: [-112, 34, -111, 35]),
                                      JoinedNetwork.Part(network: third, bbox: [-111, 34, -110, 35])])
        let b = RouteBuilder(network: net, trails: [])
        let a = try XCTUnwrap(b.snap(P(-112.09), within: 50)), z = try XCTUnwrap(b.snap(P(-110.6), within: 50))
        let path = try XCTUnwrap(b.path(from: a, to: z))
        XCTAssertEqual(path.reduce(0) { $0 + $1.length }, Geo.distance(P(-112.09), P(-110.6)), accuracy: 60)
    }
}
