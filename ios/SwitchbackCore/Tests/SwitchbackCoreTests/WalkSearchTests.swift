import XCTest
@testable import SwitchbackCore

final class WalkSearchTests: XCTestCase {
    /// A square of four named trails A, B, C, D (1 km each) with a 300 m shortcut from the start corner to the
    /// opposite one. A 4 km loop page naming all four must go round the whole square and come back to the start.
    func testLoopPassesEveryNamedTrail() {
        // nodes 0-1-2-3-0 square, shortcut 0-2
        let adj: [[(node: Int, edge: Int)]] = [[(1, 0), (3, 3), (2, 4)], [(0, 0), (2, 1)], [(1, 1), (3, 2), (0, 4)], [(2, 2), (0, 3)]]
        let g = WalkSearch.Input(adj: adj, length: [1000, 1000, 1000, 1000, 300], edgeMask: [1, 2, 4, 8, 0],
                                 edgeNamed: [true, true, true, true, false], nodeMask: [0, 0, 0, 0], blocked: [], ends: [])
        let walks = WalkSearch.run(g, start: 0, length: 4000, oneWay: false)
        XCTAssertFalse(walks.isEmpty)
        XCTAssertEqual(Set(walks[0]), [0, 1, 2, 3])
    }

    func testOneWayEndsAtAnEnd() {
        let adj: [[(node: Int, edge: Int)]] = [[(1, 0)], [(0, 0), (2, 1)], [(1, 1)]]
        let g = WalkSearch.Input(adj: adj, length: [800, 900], edgeMask: [1, 2], edgeNamed: [true, true], nodeMask: [0, 0, 0],
                                 blocked: [], ends: [2])
        let walks = WalkSearch.run(g, start: 0, length: 1700, oneWay: true)
        XCTAssertEqual(walks.first, [0, 1])
    }
}
