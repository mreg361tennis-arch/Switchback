import XCTest
@testable import SwitchbackCore

/// A square of two trails with a spur:
///   Ridge Trail (0,0) east to (1000,0), north to (1000,1000), climbing 1000 -> 1200 m
///   Canyon Trail (1000,1000) west to (0,1000), south to (0,0), flat then down to 1000 m
///   Lookout Trail branches east from Ridge at (1000,500) to (1500,500)
final class NetworkTests: XCTestCase {
    let lat0 = 34.9
    func P(_ x: Double, _ y: Double) -> LonLat { Geo.offset(LonLat(-111.76, lat0), east: x, north: y) }

    func trail(_ id: String, _ name: String, _ pts: [LonLat], ele: (Double) -> Double) -> Trail {
        let len = Geo.length(pts)
        let prof = stride(from: 0.0, through: len, by: 10).map { ProfilePoint(distance: $0, elevation: ele($0)) }
        return Trail(id: id, name: name, subtitle: nil, source: "osm", parkId: nil, parkName: nil, areas: [], locality: nil,
                     start: pts[0], routeKind: "osm", lengthM: len, oneWayM: len, gainM: 0, lossM: 0, difficulty: .easy,
                     minutes: 10, routeType: .outAndBack, maxEleM: 0, minEleM: 0, startEleM: 0, coords: pts, display: [pts],
                     profile: prof, bbox: [0, 0, 0, 0], downloadBytes: nil, city: "Sedona", state: "AZ")
    }

    lazy var ridge = trail("ridge", "Ridge Trail", [P(0, 0), P(1000, 0), P(1000, 1000)]) { 1000 + $0 * 0.1 }
    lazy var canyon = trail("canyon", "Canyon Trail", [P(1000, 1000), P(0, 1000), P(0, 0)]) { $0 < 500 ? 1200 : 1200 - ($0 - 500) * 200 / 1500 }
    lazy var lookout = trail("lookout", "Lookout Trail", [P(1000, 500), P(1500, 500)]) { 1150 + $0 * 0.02 }

    lazy var builder: RouteBuilder = {
        let rl = Geo.length(ridge.coords), cl = Geo.length(canyon.coords), ll = Geo.length(lookout.coords)
        let net = TrailNetwork(nodes: [P(0, 0), P(1000, 500), P(1000, 1000), P(1500, 500)], connectors: [], edges: [
            NetEdge(line: "ridge", a0: 0, a1: 1500, n0: 0, n1: 1, length: 1500),
            NetEdge(line: "ridge", a0: 1500, a1: rl, n0: 1, n1: 2, length: rl - 1500),
            NetEdge(line: "canyon", a0: 0, a1: cl, n0: 2, n1: 0, length: cl),
            NetEdge(line: "lookout", a0: 0, a1: ll, n0: 1, n1: 3, length: ll),
        ])
        return RouteBuilder(network: net, trails: [ridge, canyon, lookout])
    }()

    var loopPieces: [RoutePiece] { builder.pieces(alongTrail: "ridge") + builder.pieces(alongTrail: "canyon") }

    func testShortestPathFollowsTrails() throws {
        let a = try XCTUnwrap(builder.snap(P(500, 8)))
        let b = try XCTUnwrap(builder.snap(P(-6, 700)))
        let p = try XCTUnwrap(builder.path(from: a, to: b))
        XCTAssertEqual(p.reduce(0) { $0 + $1.length }, 1200, accuracy: 3)
        XCTAssertEqual(p.map(\.line), ["ridge", "canyon"])
        XCTAssertFalse(p[0].forward)   // back west along Ridge
        XCTAssertFalse(p[1].forward)   // up Canyon from its far end
        let c = builder.coords(p)
        XCTAssertEqual(Geo.distance(c.first!, P(500, 0)), 0, accuracy: 2)
        XCTAssertEqual(Geo.distance(c.last!, P(0, 700)), 0, accuracy: 2)
    }

    func testTurnsMirrorWhenTheLoopIsWalkedTheOtherWay() {
        let fwd = builder.junctions(loopPieces)
        // straight past Lookout Trail, then left onto Canyon Trail
        XCTAssertEqual(fwd.count, 2)
        XCTAssertEqual(fwd[0].along, 1500, accuracy: 2)
        XCTAssertLessThan(abs(fwd[0].turn), 20)
        XCTAssertEqual(fwd[0].names, "Lookout Trail")
        XCTAssertEqual(fwd[1].onto, "Canyon Trail")
        XCTAssertEqual(fwd[1].turn, -90, accuracy: 5)

        let back = builder.loopPiecesReversed(loopPieces)
        let rev = builder.junctions(back)
        XCTAssertEqual(rev.count, 2)
        XCTAssertEqual(rev[0].onto, "Ridge Trail")
        XCTAssertEqual(rev[0].turn, 90, accuracy: 5)          // the left becomes a right
        XCTAssertEqual(rev[0].along, 2000, accuracy: 2)
        XCTAssertEqual(rev[1].names, "Lookout Trail")
        XCTAssertEqual(rev[1].along, 2500, accuracy: 2)

        let cues = TurnCues.build(for: builder.makeTrail(loopPieces, name: "x", id: "x")!)
        XCTAssertEqual(cues[1].instruction, "Turn left on Canyon Trail")
        let rcues = TurnCues.build(for: builder.makeTrail(back, name: "x", id: "x")!)
        XCTAssertEqual(rcues[0].instruction, "Turn right on Ridge Trail")
    }

    func testClimbAndDescentSwapWithDirection() throws {
        let up = try XCTUnwrap(builder.makeTrail(builder.pieces(alongTrail: "ridge"), name: "up", id: "u"))
        XCTAssertEqual(up.gainM, 200, accuracy: 6)
        XCTAssertEqual(up.lossM, 0, accuracy: 6)
        let down = try XCTUnwrap(builder.makeTrail(builder.loopPiecesReversed(builder.pieces(alongTrail: "ridge")), name: "d", id: "d"))
        XCTAssertEqual(down.gainM, 0, accuracy: 6)
        XCTAssertEqual(down.lossM, 200, accuracy: 6)
        XCTAssertEqual(down.lengthM, up.lengthM, accuracy: 1)
    }

    func testOutAndBackOnASpurGetsATurnaroundAndReverseCues() throws {
        let out = Array(builder.pieces(alongTrail: "ridge").prefix(1)) + builder.pieces(alongTrail: "lookout")
        let route = out + builder.loopPiecesReversed(out)
        XCTAssertTrue(builder.isOutAndBack(route))
        XCTAssertEqual(builder.suggestedName(route), "Ridge to Lookout Out and Back")
        let js = builder.junctions(route)
        XCTAssertEqual(js.count, 3)
        XCTAssertEqual(js[0].onto, "Lookout Trail")
        XCTAssertEqual(js[0].turn, 90, accuracy: 5)            // right onto Lookout going out
        XCTAssertTrue(js[1].uTurn)
        XCTAssertEqual(js[1].along, 2000, accuracy: 2)
        XCTAssertEqual(js[2].onto, "Ridge Trail")
        XCTAssertEqual(js[2].turn, -90, accuracy: 5)           // left back onto Ridge coming back
        let cues = TurnCues.build(for: try XCTUnwrap(builder.makeTrail(route, name: "x", id: "x")))
        XCTAssertEqual(cues[1].kind, .turnAround)
    }

    func testLoopNameAndWaysBack() throws {
        XCTAssertEqual(builder.suggestedName(loopPieces), "Ridge to Canyon Loop")
        let ridgeOnly = builder.pieces(alongTrail: "ridge")
        let ways = builder.waysBack(ridgeOnly)
        XCTAssertEqual(ways.first?.label, "Same way back")
        let other = try XCTUnwrap(ways.first { $0.label == "Different way back" })
        XCTAssertEqual(other.names, ["Canyon Trail"])
        XCTAssertEqual(other.length, 2000, accuracy: 3)
    }

    func testExtendListsConnectingTrails() {
        let first = Array(builder.pieces(alongTrail: "ridge").prefix(1))
        let end = builder.endNode(of: first)
        XCTAssertEqual(end, 1)
        let cons = builder.connections(at: 1, excluding: first.last?.edge)
        XCTAssertEqual(Set(cons.map(\.name)), ["Lookout Trail", "Ridge Trail"])
        let look = cons.first { $0.name == "Lookout Trail" }!
        let added = builder.extend(from: 1, along: look.edge)
        XCTAssertEqual(added.map(\.line), ["lookout"])
        XCTAssertEqual(builder.endNode(of: first + added), 3)
    }

    func testDrawingIgnoresWobbleButKeepsARealTurnBack() {
        var d = RouteDraft()
        XCTAssertEqual(d.add(P(200, 5), using: builder), .started)
        XCTAssertEqual(d.add(P(600, -5), using: builder), .added(retraced: false))
        XCTAssertEqual(d.add(P(585, 3), using: builder), .ignoredWobble)       // 15 m back: a shaky finger
        XCTAssertEqual(d.add(P(300, 0), using: builder), .added(retraced: true)) // 300 m back: a real down-and-back
        XCTAssertEqual(d.length, 700, accuracy: 3)
        d.undo()
        XCTAssertEqual(d.length, 400, accuracy: 3)
        XCTAssertEqual(d.add(P(-200, 500), using: builder), .notNearTrail)
    }

    func testComboWalkedTheOtherWayUsesItsOwnTurns() throws {
        var t = try XCTUnwrap(builder.makeTrail(loopPieces, name: "Ridge to Canyon Loop", id: "loop-1"))
        t.routeKind = "combo"
        t.combo = Combo(parts: ["Ridge Trail", "Canyon Trail"], stemM: 0,
                        reverseJunctions: builder.junctions(builder.loopPiecesReversed(loopPieces)))
        let r = t.reversed()
        XCTAssertEqual(r.id, "loop-1" + Trail.reverseSuffix)
        XCTAssertTrue(r.isReversed)
        XCTAssertEqual(r.reversed().id, "loop-1")
        XCTAssertEqual(r.gainM, t.lossM, accuracy: 0.01)
        XCTAssertEqual(r.junctions?.first?.onto, "Ridge Trail")
        XCTAssertEqual(r.combo?.parts, ["Canyon Trail", "Ridge Trail"])
        XCTAssertEqual(Geo.distance(r.coords.first!, t.coords.last!), 0, accuracy: 0.1)
        XCTAssertEqual(r.profile.first?.elevation ?? 0, t.profile.last?.elevation ?? 0, accuracy: 0.1)
    }

    func testExtendCanLeaveTheTrailAtAJunctionPartWay() throws {
        // Ridge Trail passes the Lookout junction at 1500 m; leaving there drops the rest of Ridge
        let ridgePieces = builder.pieces(alongTrail: "ridge")
        let js = builder.junctionsAlong(ridgePieces)
        let j = try XCTUnwrap(js.first)
        XCTAssertEqual(j.names, ["Lookout Trail"])
        XCTAssertEqual(j.along, 1500, accuracy: 1)
        var d = RouteDraft()
        d.start(at: NetPoint(edge: ridgePieces[0].edge, along: ridgePieces[0].from, point: P(0, 0)))
        d.append(ridgePieces, endingAt: NetPoint(edge: ridgePieces.last!.edge, along: ridgePieces.last!.to, point: P(1000, 1000)))
        let pt = try XCTUnwrap(builder.nodePoint(j.node))
        d.cut(keeping: j.pieceCount, endingAt: pt)
        XCTAssertEqual(d.length, 1500, accuracy: 1)
        XCTAssertEqual(d.taps.count, 2)
        let end = try XCTUnwrap(builder.endNode(of: d.pieces))
        XCTAssertEqual(builder.connections(at: end, excluding: d.pieces.last?.edge).map(\.name), ["Lookout Trail", "Ridge Trail"])
    }

    func testJunctionDecodesOldAndNewShapes() throws {
        let old = try JSONDecoder().decode(Junction.self, from: Data("[12.5, -40, \"Tea Cup Trail\"]".utf8))
        XCTAssertNil(old.onto)
        let new = try JSONDecoder().decode(Junction.self, from: Data("[12.5, -40, \"Tea Cup Trail\", \"Tea Cup Trail\"]".utf8))
        XCTAssertEqual(new.onto, "Tea Cup Trail")
        let u = Junction(along: 5, turn: 180, names: "", onto: "X", uTurn: true)
        let back = try JSONDecoder().decode(Junction.self, from: JSONEncoder().encode(u))
        XCTAssertTrue(back.uTurn)
    }
}

extension RouteBuilder {
    func loopPiecesReversed(_ p: [RoutePiece]) -> [RoutePiece] { p.reversed().map(\.reversed) }
}
