import Foundation

/// What to do after leaving the route (a missed turn, a wrong trail, a wander off the path). Two answers:
/// the way back to the route, along mapped trails when there are any here (a straight line only when there
/// aren't, and said so), and, when one exists, a new way to the same finish that is clearly shorter or has
/// clearly less climb. The new way is only offered: the route never changes unless she picks it.
public struct RerouteAdvice: Sendable {
    public enum Back: Sendable {
        /// along mapped trails: the line to walk from here, its length and the trails it uses in order
        case trails(line: [LonLat], meters: Double, names: [String])
        /// no mapped trail here: the nearest point of the route, as a straight line
        case straight(to: LonLat, meters: Double, bearing: Double)
    }
    public var back: Back
    /// where this was worked out from (her last good GPS fix)
    public var from: LonLat
    /// where the way back meets the route (metres along the hike)
    public var rejoinAlong: Double
    /// the route in a straight line, for when it's much nearer than the way along trails
    public var straightM: Double
    /// back to the route and then the rest of it
    public var backTotalM: Double
    public var backGainM: Double
    public var newWay: NewWay?

    public struct NewWay: Sendable {
        /// from here to the finish, ready to navigate (planned route kept from where it joins)
        public var trail: Trail
        public var cues: [TurnCue]
        public var meters: Double
        public var gainM: Double
        public var savesM: Double
        public var savesClimbM: Double
        /// how much of the planned route it leaves out
        public var skipsM: Double
        /// the trails it takes before joining the planned route
        public var names: [String]
        /// the part that isn't on the planned route, for the map
        public var line: [LonLat]
    }

    public var backMeters: Double {
        switch back { case .trails(_, let m, _): return m; case .straight(_, let m, _): return m }
    }
    /// The line to draw for the way back.
    public var backLine: [LonLat] {
        switch back { case .trails(let l, _, _): return l; case .straight(let to, _, _): return [from, to] }
    }
}

public enum Reroute {
    /// Mapped trails within this distance count as "on a trail" here.
    static let snapM = 60.0

    /// "southeast" from a compass bearing.
    /// Trail names along a path, leaving out slivers under 30 m (a few metres onto the trail you rejoin).
    static func names(_ p: [RoutePiece], _ b: RouteBuilder) -> [String] {
        var out: [String] = []
        for x in p where x.length >= 30 {
            let n = b.name(of: x.line)
            if !n.isEmpty && out.last != n { out.append(n) }
        }
        return out
    }

    /// Cuts the path where it first meets the planned route near `s`, and gives that place on the route.
    static func joinPoint(_ head: [LonLat], route: Polyline, near s: Double) -> (head: [LonLat], s: Double) {
        let hl = Polyline(head)
        var d = 0.0
        while d <= hl.length {
            let p = hl.point(at: d)
            let pr = route.project(p, near: s, window: 120)
            if pr.distanceFromLine < 8 && abs(pr.along - s) <= 120 {
                var cut: [LonLat] = []
                for i in 0..<head.count where hl.cumulative[i] < d { cut.append(head[i]) }
                cut.append(pr.point)
                return (cut, pr.along)
            }
            d += 5
        }
        return (head + [route.point(at: s)], s)
    }

    public static func compass(_ b: Double) -> String {
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        return names[Int(((b + 22.5).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 45) % 8]
    }

    /// Climb left on the hike from `s` metres along it.
    static func gainLeft(_ e: NavigationEngine, from s: Double) -> Double {
        var t = ElevationTracker(threshold: 4)
        for p in e.fullProfile where p.distance >= s { t.add(p.elevation) }
        return t.gain
    }

    /// The part of the hike she can still rejoin: on an out-and-back still heading out, only the way out
    /// (rejoining on the way back would skip the far end); otherwise the rest of the hike.
    static func window(_ e: NavigationEngine) -> ClosedRange<Double> {
        let len = e.route.length
        let lo = max(0, e.along - 150)
        var hi = len
        if e.trail.routeType == .outAndBack && !e.goingBack { hi = min(len, e.trail.oneWayM) }
        return lo...max(lo, hi)
    }

    public static func advise(_ e: NavigationEngine, at here: LonLat, builder: RouteBuilder?) -> RerouteAdvice? {
        let route = e.route
        guard route.length > 0 else { return nil }
        let w = window(e)
        // nearest point of the route still ahead (a little behind allowed)
        var nearest = (s: w.lowerBound, d: Double.infinity)
        for s in stride(from: w.lowerBound, through: w.upperBound, by: 10) {
            let d = Geo.distance(here, route.point(at: s))
            if d < nearest.d { nearest = (s, d) }
        }
        let straight = RerouteAdvice(back: .straight(to: route.point(at: nearest.s), meters: nearest.d,
                                                     bearing: Geo.bearing(here, route.point(at: nearest.s))),
                                     from: here, rejoinAlong: nearest.s, straightM: nearest.d,
                                     backTotalM: nearest.d + route.length - nearest.s,
                                     backGainM: gainLeft(e, from: nearest.s), newWay: nil)
        guard let b = builder, let a = b.snap(here, within: snapM) else { return straight }
        let ea = b.network.edges[a.edge]
        let lead = Geo.distance(here, a.point)
        let r = b.dijkstra([(ea.n0, a.along - ea.a0), (ea.n1, ea.a1 - a.along)], maxM: 10_000)

        struct Cand { var s: Double; var m: Double; var np: NetPoint }
        var cands: [Cand] = []
        for s in stride(from: w.lowerBound, through: w.upperBound, by: 40) {
            let pt = route.point(at: s)
            guard let np = b.snap(pt, within: 20) else { continue }
            let eb = b.network.edges[np.edge]
            var m: Double
            if np.edge == a.edge { m = abs(np.along - a.along) } else {
                m = min((r.dist[eb.n0] ?? .infinity) + (np.along - eb.a0), (r.dist[eb.n1] ?? .infinity) + (eb.a1 - np.along))
            }
            m += lead + Geo.distance(np.point, pt)
            if m.isFinite { cands.append(Cand(s: s, m: m, np: np)) }
        }
        guard !cands.isEmpty else { return straight }

        // the way back: the nearest place to rejoin, close to where she left the route
        let nearby = cands.filter { $0.s >= e.along - 300 && $0.s <= e.along + 400 }
        let backC = (nearby.isEmpty ? cands : nearby).min { $0.m < $1.m }!
        guard let backPieces = b.path(from: a, to: backC.np) else { return straight }
        let backLine = [here] + b.coords(backPieces)
        let backGain = TrailStats.gainLoss(b.profile(backPieces).e).gain + gainLeft(e, from: backC.s)
        var advice = RerouteAdvice(back: .trails(line: backLine, meters: backC.m, names: names(backPieces, b)),
                                   from: here, rejoinAlong: backC.s, straightM: nearest.d,
                                   backTotalM: backC.m + route.length - backC.s, backGainM: backGain, newWay: nil)

        // a new way: rejoining further on (or at the finish) by another trail, clearly shorter or easier
        let remaining = route.length - e.along
        // a way that leaves out more than two thirds of what's left is a different hike, not a new way
        let ahead = cands.filter { $0.s - backC.s >= 200 && $0.s - max(e.along, backC.s) <= 2.0 / 3.0 * remaining }
            // about equal totals: the earliest place to rejoin, so as little of the plan as possible is left out
            .sorted { (($0.m - $0.s) / 25).rounded() != (($1.m - $1.s) / 25).rounded() ? $0.m - $0.s < $1.m - $1.s : $0.s < $1.s }
        // it has to leave from here by another way than the way back: going back first and then cutting
        // across is the planned hike made shorter, not a way on from where she is
        func sameStart(_ p: [RoutePiece]) -> Bool {
            guard let x = p.first(where: { $0.length > 5 }), let y = backPieces.first(where: { $0.length > 5 }) else { return false }
            return x.edge == y.edge && x.forward == y.forward
        }
        var best: (c: Cand, pieces: [RoutePiece], total: Double, gain: Double)?
        var tried: [Double] = []
        for c in ahead where tried.count < 4 && !tried.contains(where: { abs($0 - c.s) < 150 }) {
            tried.append(c.s)
            guard let p = b.path(from: a, to: c.np), !sameStart(p) else { continue }
            let total = c.m + route.length - c.s
            let gain = TrailStats.gainLoss(b.profile(p).e).gain + gainLeft(e, from: c.s)
            if best == nil || total + 8 * gain < best!.total + 8 * best!.gain - 20 { best = (c, p, total, gain) }
        }
        if let n = best {
            let shorter = advice.backTotalM - n.total >= max(150, 0.1 * advice.backTotalM) && n.gain <= advice.backGainM + 15
            let easier = advice.backGainM - n.gain >= 30 && n.total <= 1.1 * advice.backTotalM
            if shorter || easier {
                let (head, js) = joinPoint([here] + b.coords(n.pieces), route: route, near: n.c.s)
                let pathLen = Geo.length(head)
                let offset = Geo.distance(here, b.coords(n.pieces).first ?? here)
                let pr = b.profile(n.pieces)
                let headProf = zip(pr.d, pr.e).map { ProfilePoint(distance: offset + $0, elevation: $1) }.filter { $0.distance < pathLen }
                let t = newTrail(e, head: head, headProfile: headProf, joinAt: js)
                var cues = b.junctions(n.pieces).filter { $0.along + offset < pathLen - 15 }.map { j in
                    TurnCue(along: j.along + offset, kind: j.uTurn ? .turnAround : TurnCue.kind(forTurn: j.turn),
                            others: j.onto != nil && j.names == j.onto ? "" : j.names, trailName: j.onto ?? e.trail.name)
                }
                // where it joins the planned route: the turn read from the walked line
                let hl = Polyline(head)
                let p0 = hl.point(at: max(0, pathLen - 25)), p1 = route.point(at: js), p2 = route.point(at: js + 25)
                var turn = Geo.bearing(p1, p2) - Geo.bearing(p0, p1)
                while turn > 180 { turn -= 360 }
                while turn <= -180 { turn += 360 }
                cues.append(TurnCue(along: pathLen, kind: TurnCue.kind(forTurn: turn), others: "", trailName: e.trail.name))
                for c in TurnCues.build(for: e.trail) where c.along > js + 10 {
                    var c = c; c.along = pathLen + (c.along - js); cues.append(c)
                }
                let total = pathLen + route.length - js
                advice.newWay = .init(trail: t, cues: cues.sorted { $0.along < $1.along }, meters: total, gainM: n.gain,
                                      savesM: max(0, advice.backTotalM - total), savesClimbM: max(0, advice.backGainM - n.gain),
                                      skipsM: max(0, js - max(e.along, backC.s)), names: names(n.pieces, b), line: head)
            }
        }
        return advice
    }

    /// The new way as a hike to navigate: the trails from here, then the planned route from where it joins.
    static func newTrail(_ e: NavigationEngine, head: [LonLat], headProfile: [ProfilePoint], joinAt s: Double) -> Trail {
        let route = e.route
        var tail: [LonLat] = []
        for i in 0..<route.points.count where route.cumulative[i] > s + 1 { tail.append(route.points[i]) }
        let coords = head + tail
        let headLen = Geo.length(head)
        // heights: the new trails' own, then the planned hike's from where it joins
        var prof = headProfile
        if prof.isEmpty, let z = ProfileMath.elevation(e.fullProfile, at: s) { prof.append(ProfilePoint(distance: 0, elevation: z)) }
        for p in e.fullProfile where p.distance >= s { prof.append(ProfilePoint(distance: headLen + p.distance - s, elevation: p.elevation)) }
        let len = Geo.length(coords)
        let (up, down) = TrailStats.gainLoss(prof.map(\.elevation))
        let lons = coords.map(\.lon), lats = coords.map(\.lat)
        var t = e.trail
        t.id = "reroute-" + e.trail.id
        t.subtitle = "New way to the finish"
        t.routeKind = "custom"
        t.routeType = .loop
        t.start = head.first ?? t.start
        t.coords = coords
        t.display = [coords]
        t.lengthM = len; t.oneWayM = len
        t.gainM = up; t.lossM = down
        t.profile = prof
        t.junctions = nil
        t.combo = nil
        t.pieces = nil
        t.bbox = [lons.min() ?? 0, lats.min() ?? 0, lons.max() ?? 0, lats.max() ?? 0]
        t.minutes = HikingPace.minutes(lengthM: len, gainM: up)
        return t
    }
}

public extension RouteBuilder {
    /// The nearest mapped trail to a point, for noticing a wrong turn (NavigationEngine.nearbyTrail).
    func nearestTrail(_ p: LonLat, within: Double = 12) -> (name: String, point: LonLat, distance: Double)? {
        guard let np = snap(p, within: within) else { return nil }
        return (name(of: network.edges[np.edge].line), np.point, Geo.distance(p, np.point))
    }
}

public extension Reroute {
    /// For the simulated walk in the app's UI test: the route up to its first junction with a trail that
    /// leaves it (from 150 m in), then 300 m down that trail. Returns the line and where the wrong turn is.
    static func wrongTurnWalk(route: Polyline, builder b: RouteBuilder) -> (line: [LonLat], turnAt: Double)? {
        let end = min(route.length * 0.6, 4000)
        var s = 150.0
        while s < end {
            if let np = b.snap(route.point(at: s), within: 10), let node = b.node(at: np, slack: 15) {
                for (_, k) in b.adj[node] {
                    let p = b.piece(k, from: node)
                    guard p.length >= 120, !b.name(of: p.line).isEmpty else { continue }
                    let c = b.coords([p])
                    let pl = Polyline(c)
                    if route.project(pl.point(at: 100)).distanceFromLine > 40 {
                        var head: [LonLat] = []
                        for i in 0..<route.points.count where route.cumulative[i] < s { head.append(route.points[i]) }
                        let wrong = stride(from: 0.0, through: min(300, pl.length), by: 10).map { pl.point(at: $0) }
                        return (head + [route.point(at: s)] + wrong, s)
                    }
                }
            }
            s += 20
        }
        return nil
    }
}
