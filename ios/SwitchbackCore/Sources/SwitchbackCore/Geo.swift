import Foundation

public enum Geo {
    public static let earthRadius = 6_371_008.8

    public static func distance(_ a: LonLat, _ b: LonLat) -> Double {
        let lat1 = a.lat * .pi / 180, lat2 = b.lat * .pi / 180
        let dlat = lat2 - lat1, dlon = (b.lon - a.lon) * .pi / 180
        let h = sin(dlat / 2) * sin(dlat / 2) + cos(lat1) * cos(lat2) * sin(dlon / 2) * sin(dlon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    public static func length(_ line: [LonLat]) -> Double {
        guard line.count > 1 else { return 0 }
        var t = 0.0
        for i in 0..<(line.count - 1) { t += distance(line[i], line[i + 1]) }
        return t
    }

    public static func cumulative(_ line: [LonLat]) -> [Double] {
        var out = [0.0]
        out.reserveCapacity(line.count)
        for i in 0..<max(0, line.count - 1) { out.append(out[out.count - 1] + distance(line[i], line[i + 1])) }
        return out
    }

    /// Offset a point by meters east and north.
    /// Compass bearing from a to b in degrees (0 = north, 90 = east).
    public static func bearing(_ a: LonLat, _ b: LonLat) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180, dl = (b.lon - a.lon) * .pi / 180
        let y = sin(dl) * cos(p2), x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    public static func offset(_ p: LonLat, east: Double, north: Double) -> LonLat {
        let dLat = north / earthRadius * 180 / .pi
        let dLon = east / (earthRadius * cos(p.lat * .pi / 180)) * 180 / .pi
        return LonLat(p.lon + dLon, p.lat + dLat)
    }
}

/// A polyline prepared for fast nearest-point queries.
public struct Polyline: Sendable {
    public let points: [LonLat]
    public let cumulative: [Double]
    public var length: Double { cumulative.last ?? 0 }

    public init(_ points: [LonLat]) {
        self.points = points
        self.cumulative = Geo.cumulative(points)
    }

    public struct Projection: Sendable, Equatable {
        public var distanceFromLine: Double  // meters
        public var along: Double             // meters from start
        public var point: LonLat
    }

    /// Nearest point on the line. If `near` is given, prefers matches within `window` meters
    /// of that along-distance (so a loop or out-and-back doesn't jump to the other side).
    public func project(_ p: LonLat, near: Double? = nil, window: Double = 400) -> Projection {
        guard points.count > 1 else {
            let q = points.first ?? p
            return Projection(distanceFromLine: Geo.distance(p, q), along: 0, point: q)
        }
        let kx = cos(p.lat * .pi / 180) * .pi / 180 * Geo.earthRadius
        let ky = Double.pi / 180 * Geo.earthRadius
        let px = p.lon * kx, py = p.lat * ky
        var best = Projection(distanceFromLine: .infinity, along: 0, point: p)
        var bestScore = Double.infinity
        for i in 0..<(points.count - 1) {
            let ax = points[i].lon * kx, ay = points[i].lat * ky
            let bx = points[i + 1].lon * kx, by = points[i + 1].lat * ky
            let dx = bx - ax, dy = by - ay
            let L2 = dx * dx + dy * dy
            let t = L2 == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / L2))
            let qx = ax + t * dx, qy = ay + t * dy
            let d = hypot(px - qx, py - qy)
            let along = cumulative[i] + t * (cumulative[i + 1] - cumulative[i])
            var score = d
            if let near {
                if abs(along - near) > window { score += 1000 }
                // hikers move forward: going backwards along the route costs a little
                if along < near - 20 { score += (near - along) * 0.5 }
            }
            if score < bestScore {
                bestScore = score
                best = Projection(distanceFromLine: d, along: along, point: LonLat(qx / kx, qy / ky))
            }
        }
        return best
    }

    /// Elevation profile index helpers
    public func point(at along: Double) -> LonLat {
        guard points.count > 1 else { return points.first ?? LonLat(0, 0) }
        let a = max(0, min(length, along))
        var lo = 0, hi = cumulative.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if cumulative[mid] <= a { lo = mid } else { hi = mid }
        }
        let seg = cumulative[hi] - cumulative[lo]
        let t = seg == 0 ? 0 : (a - cumulative[lo]) / seg
        let p0 = points[lo], p1 = points[hi]
        return LonLat(p0.lon + (p1.lon - p0.lon) * t, p0.lat + (p1.lat - p0.lat) * t)
    }
}
