import Foundation

/// Where an AllTrails hike is, from the names in its title, before any matching: "Cathedral Rock via Baldwin Trail"
/// is looked up as "Cathedral Rock" and "Baldwin Trail", and the hike is where both are found within a few km.
/// Points come from our map and public map search; a search's own words only narrow it. Never a guess: none or
/// several spots means the app says so or asks.
public enum HikeLocator {
    public enum Result: Equatable, Sendable {
        case one(LonLat)
        case several([LonLat])
        /// one spot, but only by name: nothing else agreed (a trail of that name and distance, Apple, the web)
        case unconfirmed(LonLat)
        case none
    }

    /// The named parts of a title, split at via, to, and, loop, &, commas: "Cathedral Rock via Baldwin Trail" ->
    /// ["Cathedral Rock", "Baldwin Trail"].
    public static func parts(_ name: String) -> [String] {
        let cut = name.replacingOccurrences(of: #"(?i)\b(via|to|and|from|loop|out and back|&)\b|[,:;/+()]"#, with: "|", options: .regularExpression)
        return cut.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { p in !TrailMatcher.tokens(p).filter { !["trail", "trails", "the"].contains($0) && !$0.allSatisfy(\.isNumber) }.isEmpty }
    }

    /// Spots where every part has a point within `within` m: anchors are the first part's points, merged when
    /// closer than `within`. `points[i]` holds where part i was found.
    public static func spots(_ points: [[LonLat]], within: Double = 5_000) -> Result {
        guard let first = points.first, !first.isEmpty, !points.contains(where: \.isEmpty) else { return .none }
        var found: [LonLat] = []
        for a in first where points.dropFirst().allSatisfy({ $0.contains { Geo.distance($0, a) <= within } }) {
            if !found.contains(where: { Geo.distance($0, a) <= within }) { found.append(a) }
        }
        switch found.count {
        case 0: return .none
        case 1: return .one(found[0])
        default: return .several(found)
        }
    }

    /// Our own names (trails, places) that fit a part well enough to place it.
    public static func fits(_ part: String, _ name: String) -> Bool {
        let w = Set(TrailMatcher.tokens(part).filter { !["trail", "trails", "the"].contains($0) && !$0.allSatisfy(\.isNumber) })
        let n = Set(TrailMatcher.tokens(name))
        return !w.isEmpty && TrailMatcher.common(w, n) == w.count
    }

    /// Names of ours that a search answer's text mentions (trails, trailheads, places), for narrowing the spot.
    public static func mentioned(in text: String, among names: [String]) -> [String] {
        let low = text.lowercased()
        return names.filter { n in
            let core = n.lowercased().replacingOccurrences(of: #"\s*#\s*\d+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            return core.count >= 6 && low.contains(core)
        }
    }

    /// A suggested line of points can't be longer, straight, than the walk itself one way (her Google answer's
    /// points were 3 mi apart for a 4.0 mi round trip), and each point must lie on or near our trails.
    public static func plausible(_ pts: [LonLat], oneWayM: Double, nearTrail: (LonLat) -> Bool) -> Bool {
        guard pts.count >= 2 else { return pts.allSatisfy(nearTrail) }
        return Geo.length(pts) <= oneWayM * 1.05 && pts.allSatisfy(nearTrail)
    }
}
