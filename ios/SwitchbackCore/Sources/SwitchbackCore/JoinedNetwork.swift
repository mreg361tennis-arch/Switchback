import Foundation

/// 0.7.5: one walking network made from several map squares, for a trip that crosses from one into another.
/// Each square's network carries its neighbours' trails a few kilometres past its edge, so near an edge two squares
/// hold the same stretches, and a square's copy of a neighbour's trail can stop a few metres short of a junction.
/// The rules, so nothing is walked or counted twice and squares meet only where trails really meet:
/// - a square's own trails are kept wherever they run;
/// - a copy of a trail another square owns (a named link) is left out where that square's own line runs (10 m);
/// - any other stretch is kept from the square it lies in (the middle of its ends), and from another square only
///   where the square it lies in has nothing there;
/// - squares meet at junctions within `mergeM` of each other (the build's own junction size), never across a gap;
/// - a loose end within `mergeM` of a junction joins it, as the build joins a trail ending that close.
public enum JoinedNetwork {
    public struct Part: Sendable {
        public var network: TrailNetwork
        public var bbox: [Double]                 // [minLon, minLat, maxLon, maxLat]
        public var trailLines: [String: [LonLat]] // the square's own trails by id, as drawn
        public init(network: TrailNetwork, bbox: [Double], trailLines: [String: [LonLat]] = [:]) {
            self.network = network; self.bbox = bbox; self.trailLines = trailLines
        }
    }

    public static let mergeM = 12.0
    static let nearM = 10.0, heldShare = 0.9

    static func connectorIndex(_ line: String) -> Int? {
        guard line.hasPrefix("c"), line.count > 1, line.dropFirst().allSatisfy(\.isNumber) else { return nil }
        return Int(line.dropFirst())
    }

    /// Points along a stretch every `step` metres.
    static func samples(_ pl: Polyline, _ a0: Double, _ a1: Double, step: Double) -> [LonLat] {
        let lo = min(a0, a1), hi = max(a0, a1)
        var out: [LonLat] = [], t = lo
        while t <= hi { out.append(pl.point(at: t)); t += step }
        if out.isEmpty { out.append(pl.point(at: (lo + hi) / 2)) }
        return out
    }

    /// A grid of points, about 20 m to a cell, to ask "is anything within 10 m of here?".
    struct PointGrid {
        var cells: [Int64: [LonLat]] = [:]
        static let cell = 0.0002
        static func key(_ x: Int64, _ y: Int64) -> Int64 { x &* 4_000_003 &+ y }
        static func cellOf(_ p: LonLat) -> (Int64, Int64) { (Int64((p.lon / cell).rounded(.down)), Int64((p.lat / cell).rounded(.down))) }
        mutating func add(_ p: LonLat) { let (x, y) = Self.cellOf(p); cells[Self.key(x, y), default: []].append(p) }
        func near(_ p: LonLat, _ r: Double) -> Bool {
            let (x, y) = Self.cellOf(p)
            for i in -1...1 { for j in -1...1 {
                for q in cells[Self.key(x + Int64(i), y + Int64(j))] ?? [] where Geo.distance(p, q) <= r { return true }
            } }
            return false
        }
    }

    public static func join(_ parts: [Part], mergeM: Double = JoinedNetwork.mergeM) -> TrailNetwork {
        if parts.count == 1 { return parts[0].network }
        func inside(_ p: LonLat, _ b: [Double]) -> Bool {
            b.count == 4 && p.lon >= b[0] && p.lon < b[2] && p.lat >= b[1] && p.lat < b[3]
        }
        // each square's lines, its own trails, and what it holds (its trails wherever they run, the rest inside it)
        var polys: [[String: Polyline]] = [], trailGrids: [PointGrid] = [], heldGrids: [PointGrid] = []
        for part in parts {
            let net = part.network
            var pl: [String: Polyline] = [:]
            for (id, c) in part.trailLines where c.count > 1 { pl[id] = Polyline(c) }
            for (i, c) in net.connectors.enumerated() where c.count > 1 { pl["c\(i)"] = Polyline(c) }
            var tg = PointGrid(), hg = PointGrid()
            for e in net.edges where e.n0 < net.nodes.count && e.n1 < net.nodes.count {
                guard let line = pl[e.line] else { continue }
                let isTrail = connectorIndex(e.line).map { $0 >= net.connectors.count || part.trailLines[e.line] != nil } ?? true
                let a = net.nodes[e.n0], b = net.nodes[e.n1]
                let mid = LonLat((a.lon + b.lon) / 2, (a.lat + b.lat) / 2)
                guard isTrail || inside(mid, part.bbox) else { continue }
                for p in samples(line, e.a0, e.a1, step: 5) {
                    if isTrail { tg.add(p) }
                    hg.add(p)
                }
            }
            polys.append(pl); trailGrids.append(tg); heldGrids.append(hg)
        }
        func held(_ pts: [LonLat], by grids: [PointGrid]) -> Bool {
            let n = pts.filter { p in grids.contains { $0.near(p, nearM) } }.count
            return Double(n) >= heldShare * Double(pts.count)
        }
        // nodes: the same junction in two squares (within mergeM) is one
        var nodes: [LonLat] = [], nodePart: [Int] = []
        var grid: [Int64: [Int]] = [:]
        let cell = 0.0001
        func gkey(_ x: Int64, _ y: Int64) -> Int64 { x &* 4_000_003 &+ y }
        func cellOf(_ p: LonLat) -> (Int64, Int64) { (Int64((p.lon / cell).rounded(.down)), Int64((p.lat / cell).rounded(.down))) }
        func node(_ p: LonLat, part: Int) -> Int {
            let (cx, cy) = cellOf(p)
            var best: (d: Double, n: Int)?
            for i in -1...1 { for j in -1...1 {
                for n in grid[gkey(cx + Int64(i), cy + Int64(j))] ?? [] where nodePart[n] != part {
                    let d = Geo.distance(p, nodes[n])
                    if d <= mergeM, best == nil || d < best!.d || (d == best!.d && n < best!.n) { best = (d, n) }
                }
            } }
            if let b = best { return b.n }
            nodes.append(p); nodePart.append(part)
            grid[gkey(cx, cy), default: []].append(nodes.count - 1)
            return nodes.count - 1
        }
        var connectors: [[LonLat]] = [], names: [String] = [], eles: [[Double]] = []
        var edges: [NetEdge] = [], starts: [NetStart] = []
        for (pi, part) in parts.enumerated() {
            let net = part.network
            let cOff = connectors.count
            connectors += net.connectors
            names += (0..<net.connectors.count).map { i in net.connectorNames.flatMap { i < $0.count ? $0[i] : nil } ?? "" }
            eles += (0..<net.connectors.count).map { i in net.connectorEles.flatMap { i < $0.count ? $0[i] : nil } ?? [] }
            let otherTrails = trailGrids.indices.filter { $0 != pi }.map { trailGrids[$0] }
            var map: [Int: Int] = [:]
            func mapped(_ n: Int) -> Int {
                if let m = map[n] { return m }
                let m = node(net.nodes[n], part: pi); map[n] = m; return m
            }
            for e in net.edges where e.n0 < net.nodes.count && e.n1 < net.nodes.count {
                var ne = e
                if let i = connectorIndex(e.line), i < net.connectors.count, part.trailLines[e.line] == nil {
                    let a = net.nodes[e.n0], b = net.nodes[e.n1]
                    let mid = LonLat((a.lon + b.lon) / 2, (a.lat + b.lat) / 2)
                    let pts = polys[pi][e.line].map { samples($0, e.a0, e.a1, step: 10) } ?? [mid]
                    let nm = i < (net.connectorNames?.count ?? 0) ? net.connectorNames![i] : ""
                    // a copy of a trail another square owns, where that square's own line runs
                    if !nm.isEmpty, nm != "road", held(pts, by: otherTrails) { continue }
                    if !inside(mid, part.bbox),
                       let q = parts.indices.first(where: { $0 != pi && inside(mid, parts[$0].bbox) }),
                       held(pts, by: [heldGrids[q]]) { continue }
                    ne.line = "c\(i + cOff)"
                }
                ne.n0 = mapped(e.n0); ne.n1 = mapped(e.n1)
                edges.append(ne)
            }
            for s in net.starts ?? [] where s.node < net.nodes.count && inside(net.nodes[s.node], part.bbox) {
                starts.append(NetStart(node: mapped(s.node), kind: s.kind, name: s.name))
            }
        }
        // a loose end within mergeM of a junction joins it
        var deg = [Int](repeating: 0, count: nodes.count)
        for e in edges { deg[e.n0] += 1; deg[e.n1] += 1 }
        var used: [Int64: [Int]] = [:]
        for n in nodes.indices where deg[n] > 0 { let (x, y) = cellOf(nodes[n]); used[gkey(x, y), default: []].append(n) }
        var to: [Int: Int] = [:]
        for n in nodes.indices where deg[n] == 1 {
            let (cx, cy) = cellOf(nodes[n])
            var best: (d: Double, n: Int)?
            for i in -1...1 { for j in -1...1 {
                for o in used[gkey(cx + Int64(i), cy + Int64(j))] ?? [] where o != n && deg[o] >= 2 {
                    let d = Geo.distance(nodes[n], nodes[o])
                    if d <= mergeM, best == nil || d < best!.d || (d == best!.d && o < best!.n) { best = (d, o) }
                }
            } }
            if let b = best { to[n] = b.n }
        }
        if !to.isEmpty {
            edges = edges.compactMap { e in
                var x = e; x.n0 = to[e.n0] ?? e.n0; x.n1 = to[e.n1] ?? e.n1
                return x.n0 == x.n1 ? nil : x
            }
            starts = starts.map { NetStart(node: to[$0.node] ?? $0.node, kind: $0.kind, name: $0.name) }
        }
        var out = TrailNetwork(nodes: nodes, connectors: connectors, edges: edges, connectorNames: names, connectorEles: eles)
        out.starts = starts
        return out
    }
}
