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
    public init(coord: LonLat, horizontalAccuracy: Double, altitude: Double? = nil,
                verticalAccuracy: Double? = nil, timestamp: Date) {
        self.coord = coord; self.horizontalAccuracy = horizontalAccuracy
        self.altitude = altitude; self.verticalAccuracy = verticalAccuracy; self.timestamp = timestamp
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

    public init() {}

    @discardableResult
    public mutating func add(_ fix: Fix) -> Bool {
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= maxAccuracy else { return false }
        guard let last = path.last, let lastT = times.last else {
            path.append(fix.coord); times.append(fix.timestamp); return true
        }
        let d = Geo.distance(last, fix.coord)
        let dt = fix.timestamp.timeIntervalSince(lastT)
        if d < max(4, fix.horizontalAccuracy * 0.4) { return false }
        if dt > 0, d / dt > maxSpeed { return false }
        distance += d
        if dt > 0, dt < 120, d / dt > 0.3 { movingSeconds += dt }
        path.append(fix.coord)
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
        var lines = trail.display.filter { $0.count > 1 }.map { Polyline($0) }
        if lines.isEmpty { lines = [Polyline(pts)] }
        self.anyTrailLine = lines
    }

    public var distanceLeft: Double { max(0, route.length - along) }
    public var progress: Double { route.length > 0 ? along / route.length : 0 }

    /// Climb and descent left from the current point, from the trail's elevation profile.
    public var climbLeft: (gain: Double, loss: Double) {
        var g = 0.0, l = 0.0
        var prev: Double?
        for p in fullProfile where p.distance >= along {
            if let pr = prev {
                let d = p.elevation - pr
                if d > 0 { g += d } else { l -= d }
            }
            prev = p.elevation
        }
        return (g, l)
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
        let proj = started ? route.project(fix.coord, near: along, window: 500) : route.project(fix.coord)
        if proj.distanceFromLine < offRouteMeters * 2 || !started {
            along = started ? max(along - 50, proj.along) : proj.along
        }
        started = true
        switch status {
        case .notStarted, .onRoute:
            if d > offRouteMeters {
                offCount += 1
                if offCount >= 2 { status = .offRoute; return true }
            } else {
                offCount = 0
                status = .onRoute
            }
        case .offRoute:
            if d < backOnRouteMeters { status = .onRoute; offCount = 0 }
        }
        return false
    }
}
