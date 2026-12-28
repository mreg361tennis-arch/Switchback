import Foundation

/// 0.7.5: one walking network made from several map squares, for a trip that crosses from one into another.
/// Each square's network carries its neighbours' trails a few kilometres past its edge, so near an edge two squares
/// hold the same stretches. Each stretch is kept from the square it lies in (the middle of its two ends), so nothing
/// is walked or counted twice, and the squares meet only at a junction both hold at the same point (within
/// `mergeM`), never across a gap.
public enum JoinedNetwork {
    public struct Part: Sendable {
        public var network: TrailNetwork
        public var bbox: [Double]          // [minLon, minLat, maxLon, maxLat]
        public init(network: TrailNetwork, bbox: [Double]) { self.network = network; self.bbox = bbox }
    }

    public static let mergeM = 3.0

    public static func join(_ parts: [Part], mergeM: Double = JoinedNetwork.mergeM) -> TrailNetwork {
        if parts.count == 1 { return parts[0].network }
        var nodes: [LonLat] = [], nodePart: [Int] = []
        var grid: [Int64: [Int]] = [:]
        let cell = 0.0001     // about 10 m
        func key(_ x: Int64, _ y: Int64) -> Int64 { x &* 4_000_003 &+ y }
        func cellOf(_ p: LonLat) -> (Int64, Int64) { (Int64((p.lon / cell).rounded(.down)), Int64((p.lat / cell).rounded(.down))) }
        func node(_ p: LonLat, part: Int) -> Int {
            let (cx, cy) = cellOf(p)
            var best: (d: Double, n: Int)?
            for i in -1...1 { for j in -1...1 {
                for n in grid[key(cx + Int64(i), cy + Int64(j))] ?? [] where nodePart[n] != part {
                    let d = Geo.distance(p, nodes[n])
                    if d <= mergeM, best == nil || d < best!.d || (d == best!.d && n < best!.n) { best = (d, n) }
                }
            } }
            if let b = best { return b.n }
            nodes.append(p); nodePart.append(part)
            grid[key(cx, cy), default: []].append(nodes.count - 1)
            return nodes.count - 1
        }
        func inside(_ p: LonLat, _ b: [Double]) -> Bool {
            b.count == 4 && p.lon >= b[0] && p.lon < b[2] && p.lat >= b[1] && p.lat < b[3]
        }
        var connectors: [[LonLat]] = [], names: [String] = [], eles: [[Double]] = []
        var edges: [NetEdge] = [], starts: [NetStart] = []
        for (pi, part) in parts.enumerated() {
            let net = part.network
            let cOff = connectors.count
            connectors += net.connectors
            names += (0..<net.connectors.count).map { i in net.connectorNames.flatMap { i < $0.count ? $0[i] : nil } ?? "" }
            eles += (0..<net.connectors.count).map { i in net.connectorEles.flatMap { i < $0.count ? $0[i] : nil } ?? [] }
            var map: [Int: Int] = [:]
            func mapped(_ n: Int) -> Int {
                if let m = map[n] { return m }
                let m = node(net.nodes[n], part: pi); map[n] = m; return m
            }
            for e in net.edges where e.n0 < net.nodes.count && e.n1 < net.nodes.count {
                let a = net.nodes[e.n0], b = net.nodes[e.n1]
                let mid = LonLat((a.lon + b.lon) / 2, (a.lat + b.lat) / 2)
                guard inside(mid, part.bbox) else { continue }
                var ne = e
                if e.line.hasPrefix("c"), let i = Int(e.line.dropFirst()) { ne.line = "c\(i + cOff)" }
                ne.n0 = mapped(e.n0); ne.n1 = mapped(e.n1)
                edges.append(ne)
            }
            for s in net.starts ?? [] where s.node < net.nodes.count && inside(net.nodes[s.node], part.bbox) {
                starts.append(NetStart(node: mapped(s.node), kind: s.kind, name: s.name))
            }
        }
        var out = TrailNetwork(nodes: nodes, connectors: connectors, edges: edges, connectorNames: names, connectorEles: eles)
        out.starts = starts
        return out
    }
}
