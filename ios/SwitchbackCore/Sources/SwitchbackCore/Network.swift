import Foundation

// MARK: - Shipped trail network

/// One stretch of a trail (or an unnamed link path) between two junctions.
/// `line` is a trail id, or "c3" for the fourth unnamed link path; a0/a1 are metres along that line.
public struct NetEdge: Codable, Hashable, Sendable {
    public var line: String
    public var a0: Double
    public var a1: Double
    public var n0: Int
    public var n1: Int
    public var length: Double

    public init(line: String, a0: Double, a1: Double, n0: Int, n1: Int, length: Double) {
        self.line = line; self.a0 = a0; self.a1 = a1; self.n0 = n0; self.n1 = n1; self.length = length
    }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        line = try c.decode(String.self)
        a0 = try c.decode(Double.self)
        a1 = try c.decode(Double.self)
        n0 = try c.decode(Int.self)
        n1 = try c.decode(Int.self)
        length = try c.decode(Double.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(line); try c.encode(a0); try c.encode(a1); try c.encode(n0); try c.encode(n1); try c.encode(length)
    }
}

/// An inferred start, stored as [node, "parking" or "road", name].
public struct NetStart: Codable, Sendable, Hashable {
    public var node: Int
    public var kind: String
    public var name: String
    public init(node: Int, kind: String, name: String) { self.node = node; self.kind = kind; self.name = name }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        node = try c.decode(Int.self); kind = try c.decode(String.self); name = (try? c.decode(String.self)) ?? ""
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(node); try c.encode(kind); try c.encode(name)
    }
}

public struct TrailNetwork: Codable, Sendable {
    public var nodes: [LonLat]
    public var connectors: [[LonLat]]
    public var edges: [NetEdge]
    /// For each connector: "" for an unnamed path, a trail's name for a drawn piece of that trail that its walking
    /// line leaves out, "road" for a short road link from a trailhead. Older data has none.
    public var connectorNames: [String]?
    /// Heights (m) at each point of a connector, where the data gives them (pieces and road links).
    public var connectorEles: [[Double]]?
    /// Places a walk can start that no trailhead marks (0.7.5): public car parks by a trail and trail ends at a public
    /// road, found in the data build. Older data has none.
    public var starts: [NetStart]?
    enum CodingKeys: String, CodingKey {
        case nodes, connectors, edges, starts
        case connectorNames = "connector_names", connectorEles = "connector_eles"
    }
    public init(nodes: [LonLat], connectors: [[LonLat]], edges: [NetEdge], connectorNames: [String]? = nil, connectorEles: [[Double]]? = nil) {
        self.nodes = nodes; self.connectors = connectors; self.edges = edges
        self.connectorNames = connectorNames; self.connectorEles = connectorEles
    }
}

/// A loop made from several trails in the data build.
public struct Combo: Codable, Hashable, Sendable {
    public var parts: [String]
    public var stemM: Double
    public var reverseJunctions: [Junction]?
    /// The network stretches walked, in order: [edge index, 1 forward / 0 backward].
    public var edges: [[Int]]?
    /// The same loop as found from other starts, folded into this one: "Cibola Pass to Soldier Pass to Brins Mesa Loop, 4.7 mi".
    public var otherStarts: [String]? = nil
    enum CodingKeys: String, CodingKey { case parts, edges, stemM = "stem_m", reverseJunctions = "reverse_junctions", otherStarts = "other_starts" }
    public init(parts: [String], stemM: Double, reverseJunctions: [Junction]?, edges: [[Int]]? = nil) {
        self.parts = parts; self.stemM = stemM; self.reverseJunctions = reverseJunctions; self.edges = edges
    }
}

// MARK: - Stats (same rules as the data build)

public enum TrailStats {
    /// Total climb and descent, ignoring wiggles smaller than `threshold` metres.
    public static func gainLoss(_ e: [Double], threshold: Double = 4) -> (gain: Double, loss: Double) {
        guard var ref = e.first else { return (0, 0) }
        var g = 0.0, l = 0.0
        for v in e.dropFirst() {
            let d = v - ref
            if d >= threshold { g += d; ref = v } else if d <= -threshold { l -= d; ref = v }
        }
        return (g, l)
    }

    /// Shenandoah rating: easy under 50, moderate to 100, hard above; one step harder for a
    /// 150 m stretch at 15% (easy) or 25% (moderate).
    public static func difficulty(gainM: Double, lengthM: Double, dists: [Double], eles: [Double]) -> Difficulty {
        let r = (max(0, gainM * 3.28084) * 2 * max(0, lengthM / 1609.344)).squareRoot()
        var level: Difficulty = r < 50 ? .easy : (r <= 100 ? .moderate : .hard)
        let steep = maxSustainedGrade(dists, eles)
        if steep >= 0.15 && level == .easy { level = .moderate } else if steep >= 0.25 && level == .moderate { level = .hard }
        return level
    }

    public static func maxSustainedGrade(_ d: [Double], _ e: [Double], window: Double = 150) -> Double {
        var best = 0.0, j = 0
        for i in 0..<d.count {
            while j < d.count - 1 && d[j] - d[i] < window { j += 1 }
            let span = d[j] - d[i]
            if span >= window * 0.9 { best = max(best, abs(e[j] - e[i]) / span) }
        }
        return best
    }

    /// Tobler's hiking function, 6 km/h x exp(-3.5 |slope + 0.05|), over the profile.
    public static func toblerMinutes(_ d: [Double], _ e: [Double]) -> Double {
        var t = 0.0
        for i in 1..<max(1, d.count) {
            let dx = abs(d[i] - d[i - 1])
            guard dx > 0 else { continue }
            let kmh = 6.0 * exp(-3.5 * abs((e[i] - e[i - 1]) / dx + 0.05))
            t += dx / 1000 / kmh * 60
        }
        return t
    }
}

// MARK: - Walking a trail the other way

extension Trail {
    /// The same loop walked the other way: line, chart and turns reversed, climb and descent swapped.
    public func reversed() -> Trail {
        var t = self
        let L = profile.last?.distance ?? lengthM
        t.id = id.hasSuffix(Trail.reverseSuffix) ? String(id.dropLast(Trail.reverseSuffix.count)) : id + Trail.reverseSuffix
        t.coords = coords.reversed()
        t.display = display.reversed().map { $0.reversed() }
        t.start = t.coords.first ?? start
        t.profile = profile.reversed().map { ProfilePoint(distance: L - $0.distance, elevation: $0.elevation) }
        t.startEleM = t.profile.first?.elevation ?? startEleM
        if routeType == .loop { (t.gainM, t.lossM) = (lossM, gainM) }
        if let c = combo, let back = c.reverseJunctions {
            t.junctions = back
            t.combo = Combo(parts: c.parts.reversed(), stemM: c.stemM, reverseJunctions: junctions,
                            edges: c.edges.map { es in es.reversed().map { [$0[0], $0.count > 1 && $0[1] == 1 ? 0 : 1] } })
        } else {
            let len = oneWayM
            t.junctions = junctions?.reversed().map { Junction(along: len - $0.along, turn: -$0.turn, names: $0.names) }
        }
        t.pieces = pieces?.reversed().map(\.reversed)
        t.minutes = HikingPace.minutes(lengthM: t.lengthM, gainM: t.gainM)
        return t
    }

    /// "Loop", "Out & back" or "Point to point" (drawn routes).
    /// One distance rule everywhere: the headline is the whole walk back to the start (round trip for out
    /// and back, the full lap for a loop); a walk that ends somewhere else says "one way".
    public var lengthText: String { Units.miles(lengthM) + (isPointToPoint ? " one way" : "") }
    /// Out and back: "2.3 mi each way", shown under or beside the headline.
    public var eachWayText: String? { routeType == .outAndBack ? "\(Units.miles(oneWayM)) each way" : nil }
    /// The kind of route, with each way for out and back: "Out & back, 2.3 mi each way".
    public var routeDetail: String { eachWayText.map { "\(routeLabel), \($0)" } ?? routeLabel }
    public var isPointToPoint: Bool { routeLabel == "Point to point" }

    public var routeLabel: String {
        if routeType == .outAndBack { return RouteType.outAndBack.label }
        guard isCustom || isImported else { return routeType.label }
        if name.hasSuffix("Out and Back") { return "Out & back" }
        guard let a = coords.first, let b = coords.last else { return "Loop" }
        return Geo.distance(a, b) <= max(60, 0.02 * lengthM) ? "Loop" : "Point to point"
    }

    public static let reverseSuffix = "~rev"
    public var isReversed: Bool { id.hasSuffix(Trail.reverseSuffix) }
    public var isCombo: Bool { routeKind == "combo" }
    /// A suggested out-and-back to a landmark; shown in Directions and map taps, not in Explore's list.
    public var isVia: Bool { routeKind == "via" }
    public var isCustom: Bool { routeKind == "custom" }
    /// A route opened from a .gpx file (an AllTrails export, or any other app's).
    public var isImported: Bool { routeKind == "import" }
    public var isFromAllTrails: Bool { isImported && source == "alltrails" }
}

// MARK: - Routing on the network

/// A stretch walked along one line of the network, from one along-distance to another
/// (to < from means walking it backwards).
public struct RoutePiece: Codable, Hashable, Sendable {
    public var line: String
    public var from: Double
    public var to: Double
    public var edge: Int
    public var length: Double { abs(to - from) }
    public var forward: Bool { to >= from }
    public var reversed: RoutePiece { RoutePiece(line: line, from: to, to: from, edge: edge) }
}

/// A point on the network: somewhere along one stretch.
public struct NetPoint: Hashable, Sendable {
    public var edge: Int
    public var along: Double     // along the stretch's line
    public var point: LonLat
    public init(edge: Int, along: Double, point: LonLat) { self.edge = edge; self.along = along; self.point = point }
}

public struct WayBack: Sendable, Identifiable {
    public var id: String
    public var label: String       // "Same way back", "Different way back"
    public var pieces: [RoutePiece]
    public var length: Double
    public var names: [String]
}

public struct Connection: Sendable, Identifiable, Hashable {
    public var id: String { "\(edge)-\(forward)" }
    public var name: String
    public var edge: Int
    public var forward: Bool       // leaves the end node toward n1
    public var length: Double      // to the far end of that trail
}

/// A place along a route where other trails join: where Extend this hike can leave the route.
public struct RouteJunction: Sendable, Identifiable, Hashable {
    public var node: Int
    public var pieceCount: Int      // pieces of the route up to and including this junction
    public var along: Double        // metres from the route's start
    public var names: [String]      // the other trails that meet here
    public var point: LonLat
    public var id: Int { node * 10_000 + pieceCount }
}

public final class RouteBuilder: @unchecked Sendable {
    public let network: TrailNetwork
    let lines: [String: Polyline]
    let names: [String: String]
    let profiles: [String: (d: [Double], e: [Double], scale: Double)]
    let trailInfo: [String: Trail]
    let adj: [[(node: Int, edge: Int)]]
    let edgesByLine: [String: [Int]]
    let boxes: [(line: String, minLon: Double, minLat: Double, maxLon: Double, maxLat: Double)]
    /// The area's hiking route relations, for building a hike to a page's name.
    public let routes: [OsmRoute]

    /// With `places`, each trail is also cut at the named places beside it (Cedar Ridge mid-way down South Kaibab),
    /// so a hike can turn around there; for building hikes only, since edge numbers then differ from the data's.
    public init(network: TrailNetwork, trails: [Trail], routes: [OsmRoute] = [], places: [Place] = []) {
        self.routes = routes
        var lines: [String: Polyline] = [:], names: [String: String] = [:], info: [String: Trail] = [:]
        var profiles: [String: (d: [Double], e: [Double], scale: Double)] = [:]
        for t in trails where !t.isCombo && !t.isCustom && !t.isVia {
            let pl = Polyline(t.coords)
            lines[t.id] = pl; names[t.id] = t.name; info[t.id] = t
            let pd = t.profile.map(\.distance), pe = t.profile.map(\.elevation)
            let plen = t.routeType == .outAndBack ? t.oneWayM : t.lengthM
            if pd.count > 1, pl.length > 0 { profiles[t.id] = (pd, pe, (pd.last ?? plen) / pl.length) }
        }
        for (i, c) in network.connectors.enumerated() {
            let pl = Polyline(c)
            lines["c\(i)"] = pl
            // a drawn piece of a trail keeps the trail's name, so a hike can count it; a road link reads "road"
            names["c\(i)"] = network.connectorNames.flatMap { i < $0.count ? $0[i] : nil } ?? ""
            if let es = network.connectorEles, i < es.count, es[i].count == c.count, c.count > 1, pl.length > 0 {
                var d = [0.0]
                for j in 1..<c.count { d.append(d[j - 1] + Geo.distance(c[j - 1], c[j])) }
                profiles["c\(i)"] = (d, es[i], (d.last ?? pl.length) / pl.length)
            }
        }
        let network = places.isEmpty ? network : RouteBuilder.split(network, lines: lines, at: places)
        self.network = network
        self.lines = lines; self.names = names; self.profiles = profiles; self.trailInfo = info
        var adj = Array(repeating: [(node: Int, edge: Int)](), count: network.nodes.count)
        var byLine: [String: [Int]] = [:]
        for (k, e) in network.edges.enumerated() where e.n0 < adj.count && e.n1 < adj.count {
            adj[e.n0].append((e.n1, k)); adj[e.n1].append((e.n0, k))
            byLine[e.line, default: []].append(k)
        }
        self.adj = adj
        self.edgesByLine = byLine.mapValues { $0.sorted { network.edges[$0].a0 < network.edges[$1].a0 } }
        var boxes: [(line: String, minLon: Double, minLat: Double, maxLon: Double, maxLat: Double)] = []
        for (id, pl) in lines {
            boxes.append((line: id, minLon: pl.points.map(\.lon).min() ?? 0, minLat: pl.points.map(\.lat).min() ?? 0,
                          maxLon: pl.points.map(\.lon).max() ?? 0, maxLat: pl.points.map(\.lat).max() ?? 0))
        }
        self.boxes = boxes
    }

    static func split(_ network: TrailNetwork, lines: [String: Polyline], at places: [Place]) -> TrailNetwork {
        var net = network
        var byLine: [String: [Int]] = [:]
        for (k, e) in net.edges.enumerated() { byLine[e.line, default: []].append(k) }
        let boxes = lines.compactMap { id, pl -> (String, Polyline, Double, Double, Double, Double)? in
            guard byLine[id] != nil, !pl.points.isEmpty else { return nil }
            return (id, pl, pl.points.map(\.lon).min()!, pl.points.map(\.lat).min()!, pl.points.map(\.lon).max()!, pl.points.map(\.lat).max()!)
        }
        var cuts: [Int: [(along: Double, at: LonLat)]] = [:]
        for p in places where !["trailhead", "canyon", "creek", "tank", "lake", "saved", "me"].contains(p.kind) {
            let d = 0.002
            for (id, pl, x0, y0, x1, y1) in boxes where p.coord.lon >= x0 - d && p.coord.lon <= x1 + d && p.coord.lat >= y0 - d && p.coord.lat <= y1 + d {
                let pr = pl.project(p.coord)
                guard pr.distanceFromLine <= 150 else { continue }
                for k in byLine[id]! {
                    let e = net.edges[k]
                    if min(e.a0, e.a1) + 100 < pr.along, pr.along < max(e.a0, e.a1) - 100 { cuts[k, default: []].append((pr.along, pr.point)) }
                }
            }
        }
        for (k, cs) in cuts {
            let e = net.edges[k], span = abs(e.a1 - e.a0)
            guard span > 0 else { continue }
            var pa = e.a0, pn = e.n0, pieces: [NetEdge] = []
            for c in cs.sorted(by: { e.a1 >= e.a0 ? $0.along < $1.along : $0.along > $1.along }) where abs(c.along - pa) >= 30 && abs(e.a1 - c.along) >= 30 {
                net.nodes.append(c.at)
                let m = net.nodes.count - 1
                pieces.append(NetEdge(line: e.line, a0: pa, a1: c.along, n0: pn, n1: m, length: abs(c.along - pa) * e.length / span))
                pa = c.along; pn = m
            }
            guard !pieces.isEmpty else { continue }
            pieces.append(NetEdge(line: e.line, a0: pa, a1: e.a1, n0: pn, n1: e.n1, length: abs(e.a1 - pa) * e.length / span))
            net.edges[k] = pieces[0]
            net.edges.append(contentsOf: pieces.dropFirst())
        }
        return net
    }

    /// Pieces made on a builder whose network was cut at places, numbered by this builder's edges instead.
    public func renumber(_ pieces: [RoutePiece]) -> [RoutePiece] {
        pieces.map { p in
            var q = p
            let mid = (p.from + p.to) / 2
            if let k = edgesByLine[p.line]?.first(where: { network.edges[$0].a0 <= mid + 0.01 && mid <= network.edges[$0].a1 + 0.01 }) { q.edge = k }
            return q
        }
    }

    public func name(of line: String) -> String { names[line] ?? "" }
    public func trail(_ id: String) -> Trail? { trailInfo[id] }

    // MARK: snapping

    /// The nearest point on any trail or link path within `within` metres.
    public func snap(_ p: LonLat, within: Double = 80) -> NetPoint? {
        let dLat = within / 111_000, dLon = within / (111_000 * cos(p.lat * .pi / 180))
        var best: (d: Double, line: String, along: Double, pt: LonLat)?
        for b in boxes where p.lon >= b.minLon - dLon && p.lon <= b.maxLon + dLon && p.lat >= b.minLat - dLat && p.lat <= b.maxLat + dLat {
            guard let pl = lines[b.line], edgesByLine[b.line] != nil else { continue }
            let pr = pl.project(p)
            // named trails win a near tie with an unnamed link path
            let d = pr.distanceFromLine + (name(of: b.line).isEmpty ? 5 : 0)
            if d <= within, d < (best?.d ?? .infinity) { best = (d: d, line: b.line, along: pr.along, pt: pr.point) }
        }
        guard let b = best, let ks = edgesByLine[b.line] else { return nil }
        let k = ks.first { network.edges[$0].a0 <= b.along + 0.01 && b.along <= network.edges[$0].a1 + 0.01 } ?? ks[0]
        let e = network.edges[k]
        return NetPoint(edge: k, along: min(max(b.along, e.a0), e.a1), point: b.pt)
    }

    public func nodePoint(_ n: Int) -> NetPoint? {
        guard let k = adj[n].first?.edge else { return nil }
        let e = network.edges[k]
        return NetPoint(edge: k, along: e.n0 == n ? e.a0 : e.a1, point: network.nodes[n])
    }

    /// The node a point sits on, if it is at either end of its stretch.
    public func node(at p: NetPoint, slack: Double = 3) -> Int? {
        let e = network.edges[p.edge]
        if abs(p.along - e.a0) <= slack { return e.n0 }
        if abs(p.along - e.a1) <= slack { return e.n1 }
        return nil
    }

    // MARK: shortest paths

    func fromNode(_ p: RoutePiece) -> Int {
        let e = network.edges[p.edge]
        return abs(p.from - e.a0) <= abs(p.from - e.a1) ? e.n0 : e.n1
    }

    func piece(_ k: Int, from n: Int) -> RoutePiece {
        let e = network.edges[k]
        return e.n0 == n ? RoutePiece(line: e.line, from: e.a0, to: e.a1, edge: k) : RoutePiece(line: e.line, from: e.a1, to: e.a0, edge: k)
    }

    /// Dijkstra from several start nodes (each with a cost already spent). `extra` scales an edge's cost.
    func dijkstra(_ starts: [(node: Int, cost: Double)], maxM: Double = 40_000,
                          extra: ((Int) -> Double)? = nil) -> (dist: [Int: Double], prev: [Int: (node: Int, edge: Int)]) {
        var dist: [Int: Double] = [:], prev: [Int: (node: Int, edge: Int)] = [:]
        var heap = MinHeap()
        for s in starts where s.cost < (dist[s.node] ?? .infinity) { dist[s.node] = s.cost; heap.push(s.cost, s.node) }
        while let (d, n) = heap.pop() {
            if d > (dist[n] ?? .infinity) || d > maxM { continue }
            for (m, k) in adj[n] {
                let nd = d + network.edges[k].length * (extra?(k) ?? 1)
                if nd < (dist[m] ?? .infinity) { dist[m] = nd; prev[m] = (n, k); heap.push(nd, m) }
            }
        }
        return (dist, prev)
    }

    func chain(to n: Int, prev: [Int: (node: Int, edge: Int)]) -> [RoutePiece] {
        var out: [RoutePiece] = [], cur = n, guardCount = 0
        while let p = prev[cur], guardCount < 100_000 {
            out.append(piece(p.edge, from: p.node)); cur = p.node; guardCount += 1
        }
        return out.reversed()
    }

    /// The shortest walk along trails from one point to another.
    public func path(from a: NetPoint, to b: NetPoint, extra: ((Int) -> Double)? = nil) -> [RoutePiece]? {
        let ea = network.edges[a.edge], eb = network.edges[b.edge]
        if a.edge == b.edge {
            return abs(a.along - b.along) < 0.5 ? [] : [RoutePiece(line: ea.line, from: a.along, to: b.along, edge: a.edge)]
        }
        let r = dijkstra([(ea.n0, a.along - ea.a0), (ea.n1, ea.a1 - a.along)], extra: extra)
        let viaN0 = (r.dist[eb.n0] ?? .infinity) + (b.along - eb.a0)
        let viaN1 = (r.dist[eb.n1] ?? .infinity) + (eb.a1 - b.along)
        guard min(viaN0, viaN1).isFinite else { return nil }
        let endNode = viaN0 <= viaN1 ? eb.n0 : eb.n1
        var pieces = chain(to: endNode, prev: r.prev)
        let firstNode = pieces.isEmpty ? endNode : fromNode(pieces[0])
        let lead = firstNode == ea.n0 ? RoutePiece(line: ea.line, from: a.along, to: ea.a0, edge: a.edge)
                                      : RoutePiece(line: ea.line, from: a.along, to: ea.a1, edge: a.edge)
        let tail = endNode == eb.n0 ? RoutePiece(line: eb.line, from: eb.a0, to: b.along, edge: b.edge)
                                    : RoutePiece(line: eb.line, from: eb.a1, to: b.along, edge: b.edge)
        pieces.insert(lead, at: 0)
        pieces.append(tail)
        return pieces.filter { $0.length >= 0.5 }
    }

    // MARK: building on a route

    /// The stretches a trail, loop or saved route follows, in walking order
    /// (out-and-back trails: the way out).
    public func pieces(for t: Trail) -> [RoutePiece] {
        if let p = t.pieces { return p }
        if let es = t.combo?.edges {
            return es.compactMap { x -> RoutePiece? in
                guard let k = x.first, k >= 0, k < network.edges.count else { return nil }
                let e = network.edges[k]
                return x.count > 1 && x[1] == 0 ? RoutePiece(line: e.line, from: e.a1, to: e.a0, edge: k)
                                               : RoutePiece(line: e.line, from: e.a0, to: e.a1, edge: k)
            }
        }
        let base = t.isReversed ? String(t.id.dropLast(Trail.reverseSuffix.count)) : t.id
        let own = pieces(alongTrail: base)
        return t.isReversed ? own.reversed().map(\.reversed) : own
    }

    /// The trail's own line, cut at its junctions, as route pieces from its start
    /// (out-and-back trails: just the way out).
    public func pieces(alongTrail id: String) -> [RoutePiece] {
        (edgesByLine[id] ?? []).map { k in let e = network.edges[k]; return RoutePiece(line: e.line, from: e.a0, to: e.a1, edge: k) }
    }

    /// The node at the end of a route, if it ends at a junction or trail end.
    public func endNode(of pieces: [RoutePiece]) -> Int? {
        guard let last = pieces.last else { return nil }
        let e = network.edges[last.edge]
        if abs(last.to - e.a1) < 1 { return e.n1 }
        if abs(last.to - e.a0) < 1 { return e.n0 }
        return nil
    }

    public func startNode(of pieces: [RoutePiece]) -> Int? {
        guard let first = pieces.first else { return nil }
        let e = network.edges[first.edge]
        if abs(first.from - e.a0) < 1 { return e.n0 }
        if abs(first.from - e.a1) < 1 { return e.n1 }
        return nil
    }

    /// Junctions along the route (not its end) where another trail or path joins, from piece `from` on.
    public func junctionsAlong(_ pieces: [RoutePiece], from start: Int = 0) -> [RouteJunction] {
        var out: [RouteJunction] = []
        var along = 0.0
        for i in pieces.indices {
            along += pieces[i].length
            guard i >= start, i < pieces.count - 1, let n = endNode(of: [pieces[i]]) else { continue }
            let onRoute: Set<Int> = [pieces[i].edge, pieces[i + 1].edge]
            let others = adj[n].filter { !onRoute.contains($0.edge) }
            guard !others.isEmpty else { continue }
            var names: [String] = []
            for o in others {
                var nm = name(of: network.edges[o.edge].line)
                if nm.isEmpty, let c = connections(at: n, excluding: pieces[i].edge).first(where: { $0.edge == o.edge }) { nm = c.name }
                if !nm.isEmpty, nm != name(of: pieces[i].line), !names.contains(nm) { names.append(nm) }
            }
            guard !names.isEmpty else { continue }   // only an unnamed path that leads nowhere named
            out.append(RouteJunction(node: n, pieceCount: i + 1, along: along, names: names, point: network.nodes[n]))
        }
        return out
    }

    /// Named trails that leave the end of the route, each followed to its far end (or to where it
    /// meets the trail again). Unnamed link paths are followed to the named trail they lead to.
    public func connections(at node: Int, excluding lastEdge: Int?) -> [Connection] {
        var out: [Connection] = [], seen = Set<String>()
        for (m, k) in adj[node] where k != lastEdge {
            var e = network.edges[k]
            var forward = e.n0 == node
            var edgeK = k
            var hops = 0
            var linkLen = 0.0
            // follow unnamed links to the trail they join
            var cur = m
            while name(of: e.line).isEmpty, hops < 6 {
                linkLen += e.length
                guard let next = adj[cur].first(where: { $0.edge != edgeK }) else { break }
                edgeK = next.edge; e = network.edges[edgeK]; forward = e.n0 == cur; cur = next.node; hops += 1
            }
            let nm = name(of: e.line)
            guard !nm.isEmpty else { continue }
            let rest = continuation(from: edgeK, forward: forward).reduce(0) { $0 + $1.length }
            let key = "\(nm)-\(forward)-\(e.line)"
            if seen.insert(key).inserted {
                out.append(Connection(name: nm, edge: k, forward: network.edges[k].n0 == node, length: linkLen + rest))
            }
        }
        return out.sorted { $0.name < $1.name }
    }

    /// Pieces from leaving `node` along edge `k` to the far end of that trail (link paths included up front).
    public func extend(from node: Int, along k: Int) -> [RoutePiece] {
        var out: [RoutePiece] = []
        var cur = node, edgeK = k, hops = 0
        while name(of: network.edges[edgeK].line).isEmpty, hops < 6 {
            let p = piece(edgeK, from: cur)
            out.append(p)
            cur = network.edges[edgeK].n0 == cur ? network.edges[edgeK].n1 : network.edges[edgeK].n0
            guard let next = adj[cur].first(where: { $0.edge != edgeK }) else { return out }
            edgeK = next.edge; hops += 1
        }
        let e = network.edges[edgeK]
        out += continuation(from: edgeK, forward: e.n0 == cur)
        return out
    }

    /// The stretch `k` and the rest of its line in that direction.
    private func continuation(from k: Int, forward: Bool) -> [RoutePiece] {
        let e = network.edges[k]
        guard let ks = edgesByLine[e.line], let i = ks.firstIndex(of: k) else { return [] }
        let run = forward ? Array(ks[i...]) : Array(ks[...i].reversed())
        return run.map { kk in
            let x = network.edges[kk]
            return forward ? RoutePiece(line: x.line, from: x.a0, to: x.a1, edge: kk) : RoutePiece(line: x.line, from: x.a1, to: x.a0, edge: kk)
        }
    }

    /// Ways back to the start: the same way, and the shortest way that avoids what was walked if it
    /// is meaningfully different.
    public func waysBack(_ pieces: [RoutePiece]) -> [WayBack] {
        guard let end = endNode(of: pieces), let first = pieces.first else { return [] }
        let start = NetPoint(edge: first.edge, along: first.from, point: LonLat(0, 0))
        let endPt = NetPoint(edge: pieces.last!.edge, along: pieces.last!.to, point: LonLat(0, 0))
        let same = pieces.reversed().map(\.reversed)
        let walked = Set(pieces.map(\.edge))
        var out = [WayBack(id: "same", label: "Same way back", pieces: same, length: same.reduce(0) { $0 + $1.length }, names: namesInOrder(same))]
        for factor in [1.0, 4.0] {
            guard let p = path(from: endPt, to: start, extra: { walked.contains($0) ? factor : 1 }) else { continue }
            let len = p.reduce(0) { $0 + $1.length }
            let overlap = p.filter { walked.contains($0.edge) }.reduce(0) { $0 + $1.length }
            if overlap > 0.6 * len { continue }
            if out.contains(where: { Set($0.pieces.map(\.edge)) == Set(p.map(\.edge)) }) { continue }
            out.append(WayBack(id: "back-\(out.count)", label: out.count == 1 ? "Different way back" : "Another way back", pieces: p, length: len, names: namesInOrder(p)))
        }
        _ = end
        return out
    }

    public func namesInOrder(_ pieces: [RoutePiece]) -> [String] {
        var out: [String] = []
        for p in pieces { let n = name(of: p.line); if !n.isEmpty && out.last != n && !out.contains(n) { out.append(n) } }
        return out
    }

    // MARK: geometry, profile, turns

    public func coords(_ pieces: [RoutePiece]) -> [LonLat] {
        var out: [LonLat] = []
        for p in pieces {
            guard let pl = lines[p.line] else { continue }
            let seg = pl.slice(from: p.from, to: p.to)
            out += out.isEmpty ? seg : Array(seg.dropFirst())
        }
        return out
    }

    /// Distance and elevation every ~10 m along the route. Link paths without a profile get
    /// elevations drawn straight between the trails on either side.
    public func profile(_ pieces: [RoutePiece]) -> (d: [Double], e: [Double]) {
        var d: [Double] = [], e: [Double?] = []
        var base = 0.0
        for p in pieces {
            let n = max(1, Int((p.length / 10).rounded(.up)))
            let prof = profiles[p.line]
            for i in 0...n where !(i == 0 && !d.isEmpty) {
                let t = Double(i) / Double(n)
                let a = p.from + (p.to - p.from) * t
                d.append(base + p.length * t)
                if let prof { e.append(Self.interp(prof.d, prof.e, a * prof.scale)) } else { e.append(nil) }
            }
            base += p.length
        }
        // fill gaps
        var filled = e.map { $0 ?? .nan }
        var lastKnown: Int?
        for i in 0..<filled.count {
            if !filled[i].isNaN {
                if let lk = lastKnown, i - lk > 1 {
                    for j in (lk + 1)..<i { filled[j] = filled[lk] + (filled[i] - filled[lk]) * (d[j] - d[lk]) / max(1e-6, d[i] - d[lk]) }
                } else if lastKnown == nil, i > 0 {
                    for j in 0..<i { filled[j] = filled[i] }
                }
                lastKnown = i
            }
        }
        if let lk = lastKnown, lk < filled.count - 1 { for j in (lk + 1)..<filled.count { filled[j] = filled[lk] } }
        if lastKnown == nil { filled = filled.map { _ in 0 } }
        return (d, filled)
    }

    /// Climb and descent of a walk, 0.7.5: where one stretch meets the next, two trails drawn on the same path (South
    /// Kaibab and the Hayduke Trail) can read 30 to 50 m apart from their own smoothed profiles; that step isn't walked,
    /// so each stretch's change counts and the step at the join doesn't. Climbs and descents still add up across joins.
    public func climb(_ pieces: [RoutePiece]) -> (gain: Double, loss: Double) {
        var seq: [Double] = [], shift = 0.0, last: Double?
        for p in pieces {
            guard let prof = profiles[p.line] else { continue }
            let n = max(1, Int((p.length / 10).rounded(.up)))
            for i in 0...n {
                let a = p.from + (p.to - p.from) * Double(i) / Double(n)
                let v = Self.interp(prof.d, prof.e, a * prof.scale)
                if i == 0 {
                    if let l = last { shift += l - (v + shift) }
                    if !seq.isEmpty { last = v + shift; continue }
                }
                seq.append(v + shift); last = v + shift
            }
        }
        return TrailStats.gainLoss(seq)
    }

    static func interp(_ xs: [Double], _ ys: [Double], _ x: Double) -> Double {
        guard let f = xs.first, let l = xs.last else { return 0 }
        if x <= f { return ys[0] }
        if x >= l { return ys[ys.count - 1] }
        var lo = 0, hi = xs.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if xs[m] <= x { lo = m } else { hi = m } }
        let span = xs[hi] - xs[lo]
        return span == 0 ? ys[lo] : ys[lo] + (ys[hi] - ys[lo]) * (x - xs[lo]) / span
    }

    /// Turn cues worked out from the stitched route in walking direction: where it moves onto another
    /// trail (named for the trail you turn onto), where other trails branch off, and where it turns back
    /// on itself. Lefts and rights come from the walked line, so the same junction reads mirrored when
    /// walked the other way.
    public func junctions(_ pieces: [RoutePiece]) -> [Junction] {
        var out: [Junction] = []
        var along = 0.0
        let total = pieces.reduce(0) { $0 + $1.length }
        for i in 0..<max(0, pieces.count - 1) {
            let a = pieces[i], b = pieces[i + 1]
            along += a.length
            let ea = network.edges[a.edge]
            var node: Int? = nil
            if abs(a.to - ea.a1) < 1 { node = ea.n1 } else if abs(a.to - ea.a0) < 1 { node = ea.n0 }
            if along < 15 || along > total - 15 { continue }
            if let last = out.last, along - last.along < 25 { continue }
            if a.line == b.line && a.forward != b.forward {
                out.append(Junction(along: along, turn: 180, names: "", onto: name(of: b.line), uTurn: true))
                continue
            }
            let next = name(of: b.line)
            if next.isEmpty { continue }   // onto a link path: the cue comes where it meets a named trail
            var j = i
            while j >= 0 && name(of: pieces[j].line).isEmpty { j -= 1 }
            let cur = j >= 0 ? name(of: pieces[j].line) : ""
            let others: [String] = node.map { n in
                Array(Set(adj[n].map { name(of: network.edges[$0.edge].line) }.filter { !$0.isEmpty && $0 != cur && $0 != next })).sorted()
            } ?? []
            if cur == next && others.isEmpty { continue }
            out.append(Junction(along: along, turn: turnAngle(a, b), names: cur != next ? next : others.joined(separator: ", "), onto: next))
        }
        return out
    }

    /// Signed turn in degrees (negative is left) from the last ~15 m of one piece to the first ~15 m of the next.
    func turnAngle(_ a: RoutePiece, _ b: RoutePiece) -> Double {
        guard let pa = lines[a.line], let pb = lines[b.line] else { return 0 }
        let p0 = pa.point(at: a.to - (a.forward ? 1 : -1) * min(15, a.length))
        let p1 = pa.point(at: a.to)
        let p2 = pb.point(at: b.from + (b.forward ? 1 : -1) * min(15, b.length))
        var d = Self.bearing(p1, p2) - Self.bearing(p0, p1)
        while d > 180 { d -= 360 }
        while d <= -180 { d += 360 }
        return d.rounded()
    }

    static func bearing(_ a: LonLat, _ b: LonLat) -> Double {
        let dx = (b.lon - a.lon) * cos(a.lat * .pi / 180), dy = b.lat - a.lat
        return atan2(dx, dy) * 180 / .pi
    }

    // MARK: making a trail record

    /// "Soldier Pass to Brins Mesa Loop": named trails in walking order with at least 10% of the
    /// distance, at most three, "Trail" dropped.
    public func suggestedName(_ pieces: [RoutePiece]) -> String {
        var share: [String: Double] = [:], order: [String] = []
        let total = pieces.reduce(0) { $0 + $1.length }
        for p in pieces {
            let n = name(of: p.line); guard !n.isEmpty else { continue }
            share[n, default: 0] += p.length
            if !order.contains(n) { order.append(n) }
        }
        let keep = order.filter { (share[$0] ?? 0) >= 0.1 * total }.prefix(3)
        let short = keep.map { $0.replacingOccurrences(of: " Trail", with: "").replacingOccurrences(of: " trail", with: "") }
        let c = coords(pieces)
        let closes = c.count > 1 && Geo.distance(c[0], c[c.count - 1]) <= max(60, 0.02 * total)
        let retraced = closes && isOutAndBack(pieces)
        let base = short.isEmpty ? "My route" : short.joined(separator: " to ")
        if retraced { return base + " Out and Back" }
        return closes ? base + " Loop" : base
    }

    /// True when the second half of the route retraces the first.
    public func isOutAndBack(_ pieces: [RoutePiece]) -> Bool {
        let edges = pieces.map(\.edge)
        return edges.count >= 2 && edges == edges.reversed()
    }

    /// `outAndBack`: the walk is there and back, so length, climb, time and difficulty cover both ways
    /// (like the published trails), and the profile stays one way.
    public func makeTrail(_ pieces: [RoutePiece], name: String, id: String, outAndBack: Bool = false) -> Trail? {
        let c = coords(pieces)
        guard c.count > 1 else { return nil }
        let (d, e) = profile(pieces)
        // 0.7.5: a stretch's length is the shipped one (the full line, along the slope); along-the-line metres are the
        // drawn (simplified, flat) line's
        let length = pieces.reduce(0) { sum, p in
            guard p.edge >= 0, p.edge < network.edges.count, network.edges[p.edge].line == p.line else { return sum + p.length }
            let e = network.edges[p.edge], span = abs(e.a1 - e.a0)
            return sum + p.length * (span > 0 ? max(1, e.length / span) : 1)
        }
        let (up, down) = climb(pieces)
        let walk = outAndBack ? 2 * length : length
        let gain = outAndBack ? up + down : up, loss = outAndBack ? up + down : down
        let step = max(1, d.count / 300)
        var prof = stride(from: 0, to: d.count, by: step).map { ProfilePoint(distance: d[$0], elevation: e[$0]) }
        if let ld = d.last, prof.last?.distance != ld { prof.append(ProfilePoint(distance: ld, elevation: e.last ?? 0)) }
        let firstTrail = pieces.compactMap { trailInfo[$0.line] }.first
        let lons = c.map(\.lon), lats = c.map(\.lat)
        return Trail(id: id, name: name, subtitle: nil, source: "custom", parkId: firstTrail?.parkId, parkName: firstTrail?.parkName,
                     areas: firstTrail?.areas ?? [], locality: firstTrail?.locality, start: c[0], routeKind: "custom",
                     lengthM: walk, oneWayM: length, gainM: gain, lossM: loss,
                     difficulty: TrailStats.difficulty(gainM: gain, lengthM: walk, dists: d, eles: e),
                     minutes: HikingPace.minutes(lengthM: walk, gainM: gain), routeType: outAndBack ? .outAndBack : .loop,
                     maxEleM: e.max() ?? 0, minEleM: e.min() ?? 0, startEleM: e.first ?? 0,
                     coords: c, display: [c], profile: prof,
                     bbox: [lons.min() ?? 0, lats.min() ?? 0, lons.max() ?? 0, lats.max() ?? 0], downloadBytes: nil,
                     junctions: junctions(pieces), aka: nil, city: firstTrail?.city, state: firstTrail?.state,
                     combo: nil, pieces: pieces)
    }
}

// MARK: - Drawing

/// A route being drawn on the map: each tap snaps to the nearest trail and the route follows trails
/// from the previous tap.
public struct RouteDraft: Sendable {
    public private(set) var taps: [NetPoint] = []
    public private(set) var legs: [[RoutePiece]] = []
    public init() {}

    public var pieces: [RoutePiece] { legs.flatMap { $0 } }
    public var length: Double { pieces.reduce(0) { $0 + $1.length } }

    public enum AddResult: Equatable, Sendable { case started, added(retraced: Bool), ignoredWobble, notNearTrail, noPath }

    /// A tap that would only nudge back along the last stretch by less than `wobble` metres is ignored,
    /// so an unsteady finger doesn't turn the route around.
    public mutating func add(_ p: LonLat, using b: RouteBuilder, wobble: Double = 30) -> AddResult {
        guard let s = b.snap(p) else { return .notNearTrail }
        guard let last = taps.last else { taps = [s]; legs = []; return .started }
        guard let leg = b.path(from: last, to: s) else { return .noPath }
        if leg.isEmpty { return .ignoredWobble }
        let legLen = leg.reduce(0) { $0 + $1.length }
        var retraced = false
        if let prev = legs.last?.last, let first = leg.first, prev.line == first.line, prev.forward != first.forward {
            if legLen < wobble && leg.count == 1 { return .ignoredWobble }
            retraced = first.length >= wobble || legLen >= wobble
        }
        taps.append(s)
        legs.append(leg)
        return .added(retraced: retraced)
    }

    public mutating func undo() {
        guard !taps.isEmpty else { return }
        taps.removeLast()
        if !legs.isEmpty { legs.removeLast() }
    }

    /// Append pieces made elsewhere (Extend this hike, a way back).
    public mutating func append(_ more: [RoutePiece], endingAt end: NetPoint) {
        guard !more.isEmpty else { return }
        legs.append(more)
        taps.append(end)
    }

    public mutating func start(at p: NetPoint) { taps = [p]; legs = [] }

    /// Ends the route after its first `count` pieces (at a junction along it), dropping the rest, so the
    /// trails that join there can be added. Undo still steps back one leg at a time.
    public mutating func cut(keeping count: Int, endingAt p: NetPoint) {
        var kept: [[RoutePiece]] = [], n = 0
        for leg in legs where n < count {
            let take = min(leg.count, count - n)
            kept.append(Array(leg.prefix(take)))
            n += take
        }
        legs = kept
        taps = Array(taps.prefix(kept.count)) + [p]
    }
}

// MARK: - helpers

extension Polyline {
    /// Points from one along-distance to another (reversed when to < from), ends interpolated.
    public func slice(from a: Double, to b: Double) -> [LonLat] {
        let lo = max(0, min(a, b)), hi = min(length, max(a, b))
        var out = [point(at: lo)]
        for (i, c) in cumulative.enumerated() where c > lo && c < hi { out.append(points[i]) }
        out.append(point(at: hi))
        return a <= b ? out : out.reversed()
    }
}

struct MinHeap {
    private var items: [(Double, Int)] = []
    mutating func push(_ k: Double, _ v: Int) {
        items.append((k, v))
        var i = items.count - 1
        while i > 0 { let p = (i - 1) / 2; if items[p].0 <= items[i].0 { break }; items.swapAt(p, i); i = p }
    }
    mutating func pop() -> (Double, Int)? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < items.count && items[l].0 < items[m].0 { m = l }
                if r < items.count && items[r].0 < items[m].0 { m = r }
                if m == i { break }
                items.swapAt(m, i); i = m
            }
        }
        return top
    }
}

// MARK: - Places and directions (version 5)

/// A named spot people walk to: a peak, viewpoint, spring, cave, pool, ruin or trailhead.
/// [name, kind, lon, lat, nearest town] (the town is missing in data built before Dec 23 2026).
public struct Place: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var kind: String
    public var coord: LonLat
    public var near: String? = nil
    /// Where to drive for a trailhead: its car park, or the trailhead itself when it is on a road.
    public var driveTo: LonLat? = nil
    /// false: no road or car park near this trailhead (never offered as a place to drive to or start from);
    /// nil: not known (older data).
    public var drivable: Bool? = nil
    /// USGS GNIS id and variant names ("Indian Garden" for Havasupai Gardens), where USGS names the place too.
    public var gnisId: String? = nil
    public var aka: [String]? = nil
    public var id: String { "\(kind)-\(name)-\(Int(coord.lon * 1e5))-\(Int(coord.lat * 1e5))" }
    public init(name: String, kind: String, coord: LonLat, near: String? = nil) {
        self.name = name; self.kind = kind; self.coord = coord; self.near = near
    }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        name = try c.decode(String.self)
        kind = try c.decode(String.self)
        coord = LonLat(try c.decode(Double.self), try c.decode(Double.self))
        if !c.isAtEnd, let n = try? c.decode(String.self), !n.isEmpty { near = n }
        if !c.isAtEnd, let d = try? c.decode([Double].self) {
            if d.count == 2 { driveTo = LonLat(d[0], d[1]) }
            // a place that isn't a trailhead carries an empty slot here before its USGS details
            if kind == "trailhead" || d.count == 2 { drivable = d.count == 2 }
        }
        if !c.isAtEnd, let info = try? c.decode(PlaceInfo.self) { gnisId = info.gnis; aka = info.aka }
    }
    struct PlaceInfo: Codable { var gnis: String?; var aka: [String]? }
    /// The name and USGS's variants.
    public var names: [String] { [name] + (aka ?? []) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(name); try c.encode(kind); try c.encode(coord.lon); try c.encode(coord.lat)
        if near != nil || drivable != nil { try c.encode(near ?? "") }
        if let drivable { try c.encode(drivable ? [driveTo?.lon ?? coord.lon, driveTo?.lat ?? coord.lat] : [Double]()) }
        else if gnisId != nil || aka != nil { if near == nil { try c.encode("") }; try c.encode([Double]()) }
        if gnisId != nil || aka != nil { try c.encode(PlaceInfo(gnis: gnisId, aka: aka)) }
    }

    /// Swapping From and To. nil stands for My location: it becomes the destination when there is a fix.
    public static func swapped(from: Place?, to: Place?, here: LonLat?) -> (from: Place?, to: Place?) {
        let newFrom: Place? = (to?.kind == "me") ? nil : to
        let newTo: Place? = from ?? here.map { Place(name: "My location", kind: "me", coord: $0) }
        return (newFrom, newTo)
    }
    public var kindLabel: String { LandmarkKind.label(kind) }
    public var symbol: String { LandmarkKind.symbol(kind) }
    /// "Peak · near Sedona"
    public var subtitle: String { near.map { "\(kindLabel) · near \($0)" } ?? kindLabel }
    /// The name without spelling differences or words like Summit and Mountain, to spot the same hill
    /// mapped under two names ("Sugarloaf", "Sugar Loaf Summit").
    public var coreName: String {
        let skip: Set<String> = ["the", "summit", "mountain", "mount", "mt", "peak", "point", "butte", "hill"]
        let cleaned: [Character] = name.lowercased().map { (ch: Character) -> Character in ch.isLetter || ch.isNumber ? ch : " " }
        let words: [String] = String(cleaned).split(separator: " ").map { String($0) }
        return words.filter { !skip.contains($0) }.joined()
    }
}

extension Search {
    public static func places(_ query: String, in all: [Place]) -> [Place] {
        // a saddle or a historic spot ranks below trailheads of the same name ("Soldier Pass Trailhead" first)
        var scored: [(Place, Int)] = []
        for p in all {
            let where_: String = p.kindLabel + " " + (p.near ?? "")
            // USGS's variant names find it too ("Indian Garden"), a little below its own name
            var s: Int = max(score(query, name: p.name, place: where_),
                             (p.aka ?? []).map { score(query, name: $0, place: where_) * 9 / 10 }.max() ?? 0)
            if p.kind == "saddle" || p.kind == "historic" { s = s * 2 / 5 }
            if s > 0 { scored.append((p, s)) }
        }
        scored.sort { (a: (Place, Int), b: (Place, Int)) -> Bool in
            a.1 != b.1 ? a.1 > b.1 : a.0.name.count < b.0.name.count
        }
        return scored.map { $0.0 }
    }

}

/// One way to walk from one point to another.
public struct DirectionOption: Sendable, Identifiable {
    /// Why it's offered beside the direct way ("200 ft less climbing, 0.4 mi longer").
    public var reason: String? = nil
    /// For a loop: metres walked twice (the stem from the start and the spur to the destination).
    public var shared: Double? = nil

    /// A way back makes a real loop when, leaving out the spur it starts on and the stem it ends on (stretches
    /// the way out also used), what's left is at least 500 m and less than 30% shared. Returns the shared
    /// length and the loop's total, or nil.
    public static func loopCheck(out: [RoutePiece], back: [RoutePiece]) -> (shared: Double, total: Double)? {
        let used = Set(out.map(\.edge))
        var lo = 0, hi = back.count
        while lo < hi, used.contains(back[lo].edge) { lo += 1 }          // spur from the destination
        while hi > lo, used.contains(back[hi - 1].edge) { hi -= 1 }      // stem back to the start
        let middle = back[lo..<hi]
        let midLen = middle.reduce(0) { $0 + $1.length }
        let midShared = middle.filter { used.contains($0.edge) }.reduce(0) { $0 + $1.length }
        guard midLen >= 500, midShared < 0.3 * midLen else { return nil }
        let shared = back.filter { used.contains($0.edge) }.reduce(0) { $0 + $1.length }
        let total = out.reduce(0) { $0 + $1.length } + back.reduce(0) { $0 + $1.length }
        return (shared, total)
    }

    /// Two walks that share at least 90% of each one's length (ends of stretches can differ a little).
    public static func nearlySame(_ a: [RoutePiece], _ b: [RoutePiece]) -> Bool {
        let la = a.reduce(0) { $0 + $1.length }, lb = b.reduce(0) { $0 + $1.length }
        guard la > 0, lb > 0 else { return la == lb }
        var byEdgeA: [Int: Double] = [:], byEdgeB: [Int: Double] = [:]
        for p in a { byEdgeA[p.edge, default: 0] += p.length }
        for p in b { byEdgeB[p.edge, default: 0] += p.length }
        let shared = byEdgeA.reduce(0.0) { acc, kv in acc + min(kv.value, byEdgeB[kv.key] ?? 0) }
        return shared >= 0.9 * la && shared >= 0.9 * lb
    }

    public var id: String
    public var label: String          // "Most direct", "Easier", "Loop", "More views"
    public var pieces: [RoutePiece]
    public var trail: Trail           // ready to show and navigate
    public var names: [String]
    public var title: String { names.isEmpty ? "Unnamed paths" : names.map(TrailDescription.short).joined(separator: " to ") }
}

extension RouteBuilder {
    /// Metres climbed walking each stretch forward and backward, from the trails' elevation profiles.
    func climb(_ p: RoutePiece) -> Double {
        guard let prof = profiles[p.line] else { return 0 }
        let n = max(1, Int(p.length / 20))
        var up = 0.0
        var prev = Self.interp(prof.d, prof.e, p.from * prof.scale)
        for i in 1...n {
            let a = p.from + (p.to - p.from) * Double(i) / Double(n)
            let e = Self.interp(prof.d, prof.e, a * prof.scale)
            if e > prev { up += e - prev }
            prev = e
        }
        return up
    }

    /// Ways to walk from `a` to `b`: the most direct first, then up to three different ones, each
    /// labelled for what sets it apart. `loops` adds a way back by a different route.
    /// What a way to walk is like: length, climb, how scenic its trails are and which named places it passes.
    struct WalkStats { var length: Double; var climb: Double; var scenery: Double; var passes: [String] }

    func stats(_ pieces: [RoutePiece], landmarks: [Place]) -> WalkStats {
        var len = 0.0, up = 0.0, sceneW = 0.0, sceneL = 0.0
        var passes: [String] = []
        for p in pieces {
            len += p.length
            up += climb(p)
            if let s = trailInfo[p.line]?.scenic?.score { sceneW += s * p.length; sceneL += p.length }
            guard let pl = lines[p.line], !landmarks.isEmpty else { continue }
            let n = max(1, Int(p.length / 100))
            for i in 0...n {
                let pt = pl.point(at: p.from + (p.to - p.from) * Double(i) / Double(n))
                for m in landmarks where !passes.contains(m.name) && Geo.distance(m.coord, pt) < 150 { passes.append(m.name) }
            }
        }
        return WalkStats(length: len, climb: up, scenery: sceneL > 0 ? sceneW / sceneL : 0, passes: passes)
    }

    /// Thresholds for offering a second way: it has to gain something that can be stated.
    public static let easierClimbM = 30.0          // about 100 ft less climbing...
    public static let easierClimbShare = 0.2       // ...and at least a fifth less
    public static let sceneryGain = 8.0            // scenic score points (0-100) over the direct way
    public static let loopNearRoundTrip = 1.25     // a loop no more than 25% longer than there and back needs no other reason

    public func directions(from a: NetPoint, to b: NetPoint, landmarks: [Place] = [], alternatives: Bool = true) -> [DirectionOption] {
        guard let direct = path(from: a, to: b), !direct.isEmpty else { return [] }
        var out: [DirectionOption] = []
        func add(_ label: String, _ pieces: [RoutePiece], reason: String? = nil, shared: Double? = nil) {
            guard !pieces.isEmpty else { return }
            // an alternative that is nearly the same walk as one already listed isn't an alternative
            if out.contains(where: { DirectionOption.nearlySame($0.pieces, pieces) }) { return }
            let name = (namesInOrder(pieces).map(TrailDescription.short)).joined(separator: " to ")
            // a way to a place is walked there and back; a loop is walked once round
        guard let t = makeTrail(pieces, name: name.isEmpty ? "Route" : name,
                                id: "dir-\(label.lowercased().replacingOccurrences(of: " ", with: "-"))-\(out.count)",
                                outAndBack: label != "Loop") else { return }
            var o = DirectionOption(id: "\(label)-\(out.count)", label: label, pieces: pieces, trail: t, names: namesInOrder(pieces))
            o.reason = reason; o.shared = shared
            out.append(o)
        }
        add("Most direct", direct)
        guard alternatives else { return out }
        let d = stats(direct, landmarks: landmarks)
        let directLen = d.length
        func longer(_ x: Double, than y: Double, _ what: String) -> String {
            x - y < 80 ? "about the same distance" : "\(Units.miles(x - y)) longer\(what)"
        }
        // Easier: climbing counts as extra distance (Naismith: 100 m of climb is like 800 m on the flat)
        let climbCost: [Int: Double] = Dictionary(uniqueKeysWithValues: network.edges.indices.map { k in
            let e = network.edges[k]
            let f = climb(RoutePiece(line: e.line, from: e.a0, to: e.a1, edge: k))
            let r = climb(RoutePiece(line: e.line, from: e.a1, to: e.a0, edge: k))
            return (k, max(f, r) * 8 / max(1, e.length))
        })
        if let easy = path(from: a, to: b, extra: { 1 + (climbCost[$0] ?? 0) }) {
            let e = stats(easy, landmarks: landmarks)
            let less = d.climb - e.climb
            if e.length <= directLen * 1.6, less >= Self.easierClimbM, less >= Self.easierClimbShare * d.climb {
                add("Easier", easy, reason: "\(Units.feet(less)) less climbing, " + longer(e.length, than: directLen, ""))
            }
        }
        // More views: stretches that pass within 150 m of a landmark count for less
        if !landmarks.isEmpty {
            var near = Set<Int>()
            for (k, e) in network.edges.enumerated() {
                guard let pl = lines[e.line] else { continue }
                let mid = pl.point(at: (e.a0 + e.a1) / 2)
                if landmarks.contains(where: { Geo.distance($0.coord, mid) < 150 + e.length / 2 }) { near.insert(k) }
            }
            if let scenic = path(from: a, to: b, extra: { near.contains($0) ? 0.5 : 1.2 }) {
                let v = stats(scenic, landmarks: landmarks)
                let new = v.passes.filter { !d.passes.contains($0) }
                if v.length <= directLen * 1.8, !new.isEmpty || v.scenery >= d.scenery + Self.sceneryGain {
                    let what = new.isEmpty ? "More scenic trails" : "Passes " + new.prefix(2).joined(separator: " and ")
                    add("More views", scenic, reason: what + ", " + longer(v.length, than: directLen, ""))
                }
            }
        }
        // Loop: out the direct way, back a different way. Several ways back are tried, from a light to a heavy
        // penalty on stretches already walked, and the shortest real loop is kept: a shared stem at the start
        // and a spur to the destination are fine; the rest of the way back has to be mostly new.
        let used = Set(direct.map(\.edge))
        var best: (pieces: [RoutePiece], shared: Double, total: Double)?
        func consider(_ back: [RoutePiece]) {
            if let l = DirectionOption.loopCheck(out: direct, back: back), l.total <= 2 * directLen * 2.0,
               l.total < (best?.total ?? .infinity) {
                best = (direct + back, l.shared, l.total)
            }
        }
        for w in [1.5, 2.5, 4.0, 6.0, 10.0] {
            if let back = path(from: b, to: a, extra: { used.contains($0) ? w : 1 }) { consider(back) }
        }
        // and ways back that rejoin the way out partway and share its first stretch back to the start
        // (out by Tea Cup to Soldier Pass, back by Brins Mesa, Cibola Pass and Jordan to Tea Cup)
        if direct.count > 1 {
            for i in 0..<(direct.count - 1) {
                let e = network.edges[direct[i].edge]
                guard let pt = lines[e.line]?.point(at: direct[i].to) else { continue }
                let x = NetPoint(edge: direct[i].edge, along: direct[i].to, point: pt)
                guard let home = path(from: b, to: x, extra: { used.contains($0) ? 10 : 1 }) else { continue }
                consider(home + direct[0...i].reversed().map(\.reversed))
            }
        }
        // a loop has to gain something: a named place or clearly better scenery on the way back, or cost little
        if let best {
            let back = Array(best.pieces.dropFirst(direct.count))
            let v = stats(back, landmarks: landmarks)
            let new = v.passes.filter { !d.passes.contains($0) }
            let extra = best.total - 2 * directLen
            let what: String?
            if !new.isEmpty { what = "Back past " + new.prefix(2).joined(separator: " and ") }
            else if v.scenery >= d.scenery + Self.sceneryGain { what = "Back by more scenic trails" }
            else if best.total <= 2 * directLen * Self.loopNearRoundTrip { what = "Back a different way" }
            else { what = nil }
            if let what {
                add("Loop", best.pieces, reason: what + ", " + (extra < 80 ? "about the same as there and back"
                                                                 : "\(Units.miles(extra)) more than there and back"),
                    shared: best.shared)
            }
        }
        return Array(out.prefix(4))
    }

    /// Network points near a place: the nearest trail within `within` metres.
    public func nearestTrailheads(to p: LonLat, among trailheads: [LonLat], limit: Int = 3) -> [(LonLat, Double)] {
        trailheads.map { ($0, Geo.distance($0, p)) }.sorted { $0.1 < $1.1 }.prefix(limit).map { ($0.0, $0.1) }
    }
}

/// Where to drive when a trailhead has no road or car park of its own: the nearest one that has, and the walk
/// from there to the trailhead (along our trails where they connect), kept apart from the hike's own distance.
public enum NearestParking {
    public struct Pick: Hashable, Sendable {
        public var name: String
        public var coord: LonLat
        public var walkM: Double
        /// the walk follows our trails; false: straight-line distance only
        public var onTrails: Bool
    }

    public static func pick(for trailhead: LonLat, places: [Place], trails: [Trail], builder: RouteBuilder?,
                            within: Double = 5_000) -> Pick? {
        var cands: [(String, LonLat)] = places.filter { $0.kind == "trailhead" && $0.drivable == true }
            .map { ($0.name, $0.driveTo ?? $0.coord) }
        for t in trails { if let pk = t.parking { cands.append((pk.name.isEmpty ? "the \(t.name) car park" : pk.name, pk.coord)) } }
        let near = cands.map { ($0, Geo.distance($0.1, trailhead)) }.filter { $0.1 > 30 && $0.1 <= within }
        guard let best = near.min(by: { $0.1 < $1.1 }) else { return nil }
        if let b = builder, let a = b.snap(best.0.1, within: 300), let z = b.snap(trailhead, within: 150),
           let ps = b.path(from: a, to: z) {
            let m = ps.reduce(0.0) { $0 + $1.length }
            if m <= 3 * best.1 + 500 { return Pick(name: best.0.0, coord: best.0.1, walkM: m, onTrails: true) }
        }
        return Pick(name: best.0.0, coord: best.0.1, walkM: best.1, onTrails: false)
    }

    /// One line under the button: the walk from the car park, said apart from the hike.
    public static func walkLine(_ p: Pick, to trailhead: String) -> String {
        "Then walk \(p.onTrails ? "" : "about ")\(Units.miles(p.walkM)) to \(trailhead)\(p.onTrails ? "" : " (straight-line)"). Not counted in the hike."
    }
}
