import Foundation

/// Elevation gain/loss from a stream of altitude readings, ignoring noise below `threshold`.
public struct ElevationTracker: Sendable {
    public private(set) var gain: Double = 0
    public private(set) var loss: Double = 0
    public private(set) var current: Double?
    private var reference: Double?
    public var threshold: Double

    public init(threshold: Double = 3.0) { self.threshold = threshold }

    public mutating func add(_ altitude: Double) {
        current = altitude
        guard let ref = reference else { reference = altitude; return }
        let d = altitude - ref
        if d >= threshold { gain += d; reference = altitude }
        else if d <= -threshold { loss += -d; reference = altitude }
    }

    public mutating func reset() { gain = 0; loss = 0; current = nil; reference = nil }
}

/// A GPS fix, independent of CoreLocation so it can be tested anywhere.
public struct Fix: Sendable, Equatable {
    public var coord: LonLat
    public var horizontalAccuracy: Double
    public var altitude: Double?
    public var verticalAccuracy: Double?
    public var timestamp: Date
    /// The phone's own speed (m/s) and its accuracy; negative or nil when it has none.
    public var speed: Double?
    public var speedAccuracy: Double?
    public init(coord: LonLat, horizontalAccuracy: Double, altitude: Double? = nil,
                verticalAccuracy: Double? = nil, timestamp: Date, speed: Double? = nil, speedAccuracy: Double? = nil) {
        self.coord = coord; self.horizontalAccuracy = horizontalAccuracy
        self.altitude = altitude; self.verticalAccuracy = verticalAccuracy; self.timestamp = timestamp
        self.speed = speed; self.speedAccuracy = speedAccuracy
    }
    /// The phone's speed when it reports one it trusts.
    public var reportedSpeed: Double? {
        guard let s = speed, s >= 0, let a = speedAccuracy, a >= 0, a < 2 else { return nil }
        return s
    }
}

/// Records the walked path and its distance, dropping poor or jumpy fixes.
public struct TrackRecorder: Sendable {
    public private(set) var path: [LonLat] = []
    public private(set) var times: [Date] = []
    public private(set) var distance: Double = 0
    public private(set) var movingSeconds: Double = 0
    public var maxAccuracy: Double = 30
    public var maxSpeed: Double = 8   // m/s; faster jumps are GPS glitches on foot
    /// Positions are averaged over this many seconds before measuring distance. With one reading a second,
    /// raw GPS wander adds distance on every step; averaging removes most of it (tested on a noisy walk).
    public static let smoothingSeconds: TimeInterval = 5
    private var recent: [Fix] = []

    public init() {}

    @discardableResult
    public mutating func add(_ fix: Fix) -> Bool {
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= maxAccuracy else { return false }
        if let prev = recent.last {
            let dt = fix.timestamp.timeIntervalSince(prev.timestamp)
            if dt > 0, Geo.distance(prev.coord, fix.coord) / dt > maxSpeed { return false }   // a jump
        }
        recent.append(fix)
        recent.removeAll { fix.timestamp.timeIntervalSince($0.timestamp) >= Self.smoothingSeconds || $0.timestamp > fix.timestamp }
        let n = Double(recent.count)
        let c = LonLat(recent.map(\.coord.lon).reduce(0, +) / n, recent.map(\.coord.lat).reduce(0, +) / n)
        guard let last = path.last, let lastT = times.last else {
            path.append(c); times.append(fix.timestamp); return true
        }
        let d = Geo.distance(last, c)
        let dt = fix.timestamp.timeIntervalSince(lastT)
        if d < max(4, fix.horizontalAccuracy * 0.4) { return false }
        // standing still: the phone says it isn't moving, so a short jump is GPS wander, not distance
        if let s = fix.reportedSpeed, s < SpeedMeter.stoppedBelow, d < max(10, fix.horizontalAccuracy * 2) { return false }
        distance += d
        if dt > 0, dt < 120, d / dt > 0.3 { movingSeconds += dt }
        path.append(c)
        times.append(fix.timestamp)
        return true
    }
}

/// Live navigation along one trail.
public struct NavigationEngine: Sendable {
    public enum RouteStatus: Equatable, Sendable { case notStarted, onRoute, offRoute }

    public let trail: Trail
    public let route: Polyline            // the full hike: out and back doubled
    public let fullProfile: [ProfilePoint]
    private let anyTrailLine: [Polyline]  // every drawn piece, for off-route checks
    public private(set) var along: Double = 0
    public private(set) var distanceFromTrail: Double = .infinity
    public private(set) var status: RouteStatus = .notStarted
    public var offRouteMeters: Double = 50
    public var backOnRouteMeters: Double = 35
    private var offCount = 0
    private var started = false
    private var backCount = 0
    /// Out and back: the turnaround, half way along `route`.
    private var turnaround: Double? { trail.routeType == .outAndBack ? trail.oneWayM : nil }
    /// Out and back only: true once the hiker turned back before the end of the trail.
    public private(set) var turnedBackEarly = false
    /// Out and back: the way out as one line, where you are on it (0 to its length) and which way you're
    /// walking. A turn is read from the furthest point reached, not from the last fix, so it registers with
    /// fixes a few metres apart; wandering at a viewpoint (under 60 m back) doesn't count as turning.
    private let outLine: Polyline?
    private var x: Double = 0
    public private(set) var goingBack = false
    private var extreme: Double = 0
    /// Loop only: the furthest along reached since the start (or a flip), and whether she's walking it the
    /// other way round. The app then offers a one-tap flip.
    private var peak: Double = 0
    private var againstCount = 0
    public private(set) var walkingAgainst = false
    /// The nearest mapped trail to a point (name, nearest point, distance), set by the app from its trail
    /// network. With it a wrong turn onto another trail is noticed after about 25 m instead of 50 m.
    public var nearbyTrail: (@Sendable (LonLat) -> (name: String, point: LonLat, distance: Double)?)? = nil
    /// The other trail she's on after a wrong turn, while off route.
    public private(set) var wrongTrail: String?
    private var wrongCount = 0
    /// Away from the route by at least this much, on another mapped trail that itself is at least this far
    /// from the route: a wrong turn, not GPS drift at a junction.
    public var wrongTurnMeters: Double = 25

    public init(trail: Trail) {
        self.trail = trail
        let pts = trail.coords
        if trail.routeType == .outAndBack {
            self.route = Polyline(pts + pts.reversed().dropFirst())
            let p = trail.profile
            let total = trail.oneWayM
            let back = p.reversed().dropFirst().map { ProfilePoint(distance: 2 * total - $0.distance, elevation: $0.elevation) }
            self.fullProfile = p + back
        } else {
            self.route = Polyline(pts)
            self.fullProfile = trail.profile
        }
        self.outLine = trail.routeType == .outAndBack && pts.count > 1 ? Polyline(pts) : nil
        var lines = trail.display.filter { $0.count > 1 }.map { Polyline($0) }
        if lines.isEmpty { lines = [Polyline(pts)] }
        self.anyTrailLine = lines
    }

    public var distanceLeft: Double { max(0, route.length - along) }

    /// Puts the hiker at a point along this route (after a flip), already started.
    public mutating func place(along a: Double) {
        along = min(max(0, a), route.length)
        peak = along; started = true; againstCount = 0; walkingAgainst = false
    }
    public var progress: Double { route.length > 0 ? along / route.length : 0 }

    /// Climb and descent left from the current point, from the trail's elevation profile.
    /// Uses the same 4 m noise threshold as the trail's listed gain, so the numbers agree at the start.
    public var climbLeft: (gain: Double, loss: Double) {
        var t = ElevationTracker(threshold: 4)
        for p in fullProfile where p.distance >= along { t.add(p.elevation) }
        return (t.gain, t.loss)
    }

    /// Elevation from the trail profile at the current spot.
    public var profileElevation: Double? {
        guard let i = fullProfile.firstIndex(where: { $0.distance >= along }) else { return fullProfile.last?.elevation }
        return fullProfile[i].elevation
    }

    /// Returns true when the hiker has just gone off route (for alerts).
    @discardableResult
    public mutating func update(_ fix: Fix) -> Bool {
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= 50 else { return false }
        let d = anyTrailLine.map { $0.project(fix.coord).distanceFromLine }.min() ?? .infinity
        distanceFromTrail = d
        // Position on the route is tracked apart from distance walked: joining the trail partway, or coming
        // back to it after a detour further along, puts you where you are, not where the walk began.
        let global = route.project(fix.coord)
        if let line = outLine, let L = turnaround {
            var p = line.project(fix.coord, near: x, window: 500)
            let g = line.project(fix.coord)
            if !started || (p.distanceFromLine > 60 && g.distanceFromLine < 30) { p = g }
            if p.distanceFromLine < offRouteMeters * 2 {
                if !started { started = true; extreme = p.along }
                if !goingBack {
                    extreme = max(extreme, p.along)
                    // at the far end a short way back is the turnaround; anywhere else it takes 60 m
                    let need = extreme >= L - 40 ? 15.0 : 60.0
                    if p.distanceFromLine < 30 && p.along < extreme - need { backCount += 1 } else { backCount = 0 }
                    if backCount >= 3 { goingBack = true; turnedBackEarly = extreme < L - 40; extreme = p.along; backCount = 0 }
                } else {
                    extreme = min(extreme, p.along)
                    // heading out again after turning (a missed junction, say)
                    if p.distanceFromLine < 30 && p.along > extreme + 60 { backCount += 1 } else { backCount = 0 }
                    if backCount >= 3 { goingBack = false; turnedBackEarly = false; extreme = p.along; backCount = 0 }
                }
                x = p.along
                along = goingBack ? 2 * L - x : x
            }
        } else if !started {
            // the first fix: on a loop the start and the finish are the same place, so take the earliest point
            // on the route that is about as close as the nearest one (never the finish)
            let early = route.project(fix.coord, near: 0, window: route.length / 2)
            let pick = early.distanceFromLine <= global.distanceFromLine + 15 ? early : global
            if pick.distanceFromLine < offRouteMeters * 2 { along = pick.along; started = true; peak = along }
        } else {
            var proj = route.project(fix.coord, near: along, window: 500)
            let isLoop = trail.routeType == .loop && route.points.count > 2
                && Geo.distance(route.points[0], route.points[route.points.count - 1]) < 80
            // a jump to near the finish from near the start is the loop walked backwards, not the end reached
            let wrapsBack = isLoop && global.along > along + route.length / 2 && proj.distanceFromLine > 30
            if !wrapsBack, proj.distanceFromLine > 60, global.distanceFromLine < 30, global.along > along - 200 { proj = global }
            if isLoop, global.distanceFromLine < 30, wrapsBack || proj.along < peak - 80 {
                againstCount += 1
            } else if proj.along >= peak - 20 {
                againstCount = 0
            }
            walkingAgainst = isLoop && againstCount >= 3
            if !wrapsBack, proj.distanceFromLine < offRouteMeters * 2 { along = max(along - 50, proj.along) }
            peak = max(peak, along)
        }
        // on another mapped trail that has left the route: a wrong turn. Three good fixes in a row, the trail
        // within 12 m, and that trail's own nearest point well away from the route, so standing at a fork
        // with GPS wandering doesn't count.
        var onOther: String?
        if started, status != .offRoute, fix.horizontalAccuracy <= 20, d >= wrongTurnMeters,
           let near = nearbyTrail?(fix.coord), near.distance <= 12, !near.name.isEmpty {
            let theirs = anyTrailLine.map { $0.project(near.point).distanceFromLine }.min() ?? .infinity
            if theirs >= wrongTurnMeters { onOther = near.name }
        }
        wrongCount = onOther == nil ? 0 : wrongCount + 1
        switch status {
        case .notStarted, .onRoute:
            if wrongCount >= 3, let name = onOther {
                status = .offRoute; wrongTrail = name; offCount = 0; wrongCount = 0
                return true
            }
            if d > offRouteMeters {
                offCount += 1
                if offCount >= 2 { status = .offRoute; return true }
            } else {
                offCount = 0
                status = .onRoute
            }
        case .offRoute:
            if d < (wrongTrail == nil ? backOnRouteMeters : 18) { status = .onRoute; offCount = 0; wrongTrail = nil }
        }
        return false
    }
}


/// One turn-by-turn prompt, in walking order along the whole hike.
public struct TurnCue: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case straight, slightLeft, slightRight, left, right, sharpLeft, sharpRight, turnAround, finish
    }
    public var along: Double      // metres from the start of the hike
    public var kind: Kind
    public var others: String     // other trails at this junction
    public var trailName: String

    public static func kind(forTurn t: Double) -> Kind {
        let a = abs(t)
        if a < 20 { return .straight }
        if a < 45 { return t < 0 ? .slightLeft : .slightRight }
        if a < 135 { return t < 0 ? .left : .right }
        return t < 0 ? .sharpLeft : .sharpRight
    }

    /// The action in words, e.g. "Keep left on Soldier Pass Trail".
    public var instruction: String {
        switch kind {
        case .straight: return "Continue straight on \(trailName)"
        case .slightLeft: return "Keep left on \(trailName)"
        case .slightRight: return "Keep right on \(trailName)"
        case .left: return "Turn left on \(trailName)"
        case .right: return "Turn right on \(trailName)"
        case .sharpLeft: return "Sharp left on \(trailName)"
        case .sharpRight: return "Sharp right on \(trailName)"
        case .turnAround: return "Turn around and head back"
        case .finish: return "Arrive at the trailhead"
        }
    }

    /// SF Symbol for the panel's arrow.
    public var symbol: String {
        switch kind {
        case .straight: return "arrow.up"
        case .slightLeft: return "arrow.up.left"
        case .slightRight: return "arrow.up.right"
        case .left: return "arrow.turn.up.left"
        case .right: return "arrow.turn.up.right"
        case .sharpLeft: return "arrow.uturn.left"
        case .sharpRight: return "arrow.uturn.right"
        case .turnAround: return "arrow.uturn.down"
        case .finish: return "flag.checkered"
        }
    }

    /// "In 300 ft, keep left on Soldier Pass Trail".
    public func spoken(distance: Double) -> String {
        let i = instruction
        let lower = i.prefix(1).lowercased() + i.dropFirst()
        if distance < 25 { return i }
        return "In \(Units.shortDistance(distance)), \(lower)"
    }
}

public enum TurnCues {
    /// Cues for the whole hike in walking order. Out-and-back hikes get a turnaround at the far end
    /// and the junctions again on the way back, with left and right swapped.
    public static func build(for trail: Trail) -> [TurnCue] {
        let js = (trail.junctions ?? []).sorted { $0.along < $1.along }
        var cues = js.map { j in
            TurnCue(along: j.along, kind: j.uTurn ? .turnAround : TurnCue.kind(forTurn: j.turn),
                    others: j.onto != nil && j.names == j.onto ? "" : j.names, trailName: j.onto ?? trail.name)
        }
        if trail.routeType == .outAndBack {
            let L = trail.oneWayM
            cues.append(TurnCue(along: L, kind: .turnAround, others: "", trailName: trail.name))
            for j in js.reversed() {
                cues.append(TurnCue(along: 2 * L - j.along, kind: TurnCue.kind(forTurn: -j.turn), others: j.names, trailName: trail.name))  // out-and-back trails have no onto
            }
            cues.append(TurnCue(along: 2 * L, kind: .finish, others: "", trailName: trail.name))
        } else {
            cues.append(TurnCue(along: trail.oneWayM, kind: .finish, others: "", trailName: trail.name))
        }
        return cues
    }

    /// The next cue ahead of `along`, skipping ones already passed (with a little slack for GPS).
    public static func next(_ cues: [TurnCue], after along: Double, slack: Double = 10) -> TurnCue? {
        cues.first { $0.along > along - slack }
    }
}
