import Foundation

public enum LengthBucket: String, CaseIterable, Sendable {
    case under3 = "Under 3 mi", from3to6 = "3–6 mi", from6to10 = "6–10 mi", over10 = "10+ mi"
    public func contains(meters m: Double) -> Bool {
        let mi = m / Units.metersPerMile
        switch self {
        case .under3: return mi < 3
        case .from3to6: return mi >= 3 && mi < 6
        case .from6to10: return mi >= 6 && mi < 10
        case .over10: return mi >= 10
        }
    }
}

public enum GainBucket: String, CaseIterable, Sendable {
    case under500 = "Under 500 ft", from500to1500 = "500–1,500 ft", from1500to3000 = "1,500–3,000 ft", over3000 = "3,000+ ft"
    public func contains(meters m: Double) -> Bool {
        let ft = m * Units.feetPerMeter
        switch self {
        case .under500: return ft < 500
        case .from500to1500: return ft >= 500 && ft < 1500
        case .from1500to3000: return ft >= 1500 && ft < 3000
        case .over3000: return ft >= 3000
        }
    }
}

public struct TrailFilter: Equatable, Sendable {
    public var difficulties: Set<Difficulty> = []
    public var lengths: Set<LengthBucket> = []
    public var gains: Set<GainBucket> = []
    public var routeTypes: Set<RouteType> = []
    public var text: String = ""

    public init() {}

    public var isActive: Bool { !difficulties.isEmpty || !lengths.isEmpty || !gains.isEmpty || !routeTypes.isEmpty }

    public func matches(_ t: Trail) -> Bool {
        if !difficulties.isEmpty && !difficulties.contains(t.difficulty) { return false }
        if !lengths.isEmpty && !lengths.contains(where: { $0.contains(meters: t.lengthM) }) { return false }
        if !gains.isEmpty && !gains.contains(where: { $0.contains(meters: t.gainM) }) { return false }
        if !routeTypes.isEmpty && !routeTypes.contains(t.routeType) { return false }
        return true
    }
}

public enum Search {
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
    }

    /// Score > 0 when every word of the query appears in the trail's name or park.
    /// Words that join names in a hike's title; they needn't match ("baldwin trail to cathedral" finds
    /// "Cathedral Rock via Baldwin"), unless they're all the query has ("trail").
    public static let joining: Set<String> = ["trail", "trails", "to", "via", "the", "and", "from", "of", "a", "loop"]

    public static func score(_ query: String, name: String, place: String) -> Int {
        let all = fold(query).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !all.isEmpty else { return 1 }
        let q = all.allSatisfy { joining.contains($0) } ? all : all.filter { !joining.contains($0) }
        let n = fold(name), p = fold(place)
        var s = 0
        let phrase = q.joined(separator: " "), whole = all.joined(separator: " ")
        // the whole name typed, joining words and all ("The Narrows"), is as exact as its main words
        // and above the main words alone ("the narrows" puts The Narrows before Narrows Trail)
        if whole != phrase && (n == whole || n == whole + " trail") { s += 120 }
        else if n == phrase || n == phrase + " trail" || n == whole || n == whole + " trail" { s += 100 }
        else if n.hasPrefix(phrase) { s += 15 }
        for w in q {
            if n.hasPrefix(w) { s += 30 }
            else if n.contains(" " + w) { s += 20 }
            else if n.contains(w) { s += 10 }
            else if p.contains(w) { s += 5 }
            else { return 0 }
        }
        for w in all where !q.contains(w) {    // a joining word that is there still helps the order
            if n.contains(w) { s += 2 }
        }
        return s
    }

    static func before(_ a: (Trail, Int), _ b: (Trail, Int)) -> Bool {
        if a.1 != b.1 { return a.1 > b.1 }
        let la = a.0.name.count, lb = b.0.name.count
        if la != lb { return la < lb }
        return a.0.name < b.0.name
    }

    /// Search results in two lists. Trails come first and in tiers: the trail's own name matches, then another
    /// name it is listed under, then a landmark on it or only its place. A loop is never ranked among them, so
    /// a loop that merely contains a matching trail can't push the trail down. Within a tier, trails within
    /// 30 km of `near` (the map's centre) come first, so "soldier" on the Sedona map finds Soldier Pass Trail
    /// before Flagstaff's trail called just "Soldier".
    public static func results(_ query: String, in all: [Trail], near: LonLat? = nil) -> (trails: [Trail], loops: [Trail]) {
        struct Hit { var t: Trail; var tier: Int; var score: Int; var dist: Double }
        var hits: [Hit] = []
        for t in all {
            let own = score(query, name: t.name, place: "")
            var tier = 0, best = own
            if own <= 0 {
                let alt = ((t.aka ?? []) + (t.combo?.parts ?? [])).map { score(query, name: $0, place: "") }.max() ?? 0
                if alt > 0 { tier = 1; best = alt } else {
                    let marks = (t.landmarks ?? []).map(\.name).filter { !$0.isEmpty }
                    let byMark = marks.map { score(query, name: $0, place: "") }.max() ?? 0
                    let byPlace = score(query, name: "", place: t.place + " " + (t.city ?? ""))
                    best = max(byMark, byPlace); tier = 2
                }
            }
            guard best > 0 else { continue }
            hits.append(Hit(t: t, tier: tier, score: best, dist: near.map { Geo.distance($0, t.start) } ?? 0))
        }
        hits.sort { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            let na = a.dist < 30_000, nb = b.dist < 30_000
            if na != nb { return na }
            if a.score != b.score { return a.score > b.score }
            if a.dist != b.dist { return a.dist < b.dist }
            return a.t.name.count < b.t.name.count
        }
        let ts = hits.filter { !$0.t.isCombo }.map(\.t)
        // loops: the best-matching first, and the most scenic first among those
        let ls = hits.filter { $0.t.isCombo }.sorted { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            let na = a.dist < 30_000, nb = b.dist < 30_000
            if na != nb { return na }
            return (a.t.scenic?.score ?? 0) > (b.t.scenic?.score ?? 0)
        }.map(\.t)
        return (ts, ls)
    }

    public static func trails(_ query: String, in all: [Trail]) -> [Trail] {
        let scored: [(Trail, Int)] = all.map { t in
            // other spellings it was listed under still find it, ranked a little lower
            // so do the trails a loop is made of
            // and the named landmarks along it (Seven Sacred Pools finds the loops that pass them)
            let marks = (t.landmarks ?? []).map(\.name).filter { !$0.isEmpty }
            let alt = ((t.aka ?? []) + (t.combo?.parts ?? [])).map { score(query, name: $0, place: t.place) - 1 }.max() ?? 0
            let byMark = marks.map { score(query, name: $0, place: t.place) - 2 }.max() ?? 0
            let place = t.place + " " + (t.city ?? "")
            return (t, max(score(query, name: t.name, place: place), alt, byMark))
        }
        return scored.filter { $0.1 > 0 }.sorted(by: before).map { $0.0 }
    }

    public static func parks(_ query: String, in all: [Park]) -> [Park] {
        all.map { ($0, score(query, name: $0.name, place: $0.designation)) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
            .map { $0.0 }
    }
}


extension Search {
    /// Every hike behind a tap on the map: the trails and loops tapped, the others that start at the same
    /// trailhead (within 60 m), and the loops that use a tapped trail. No repeats; the ones that start
    /// nearest the tap first, then the most scenic.
    public static func hikesAt(tapped: [Trail], all: [Trail], tap: LonLat) -> [Trail] {
        var out: [String: Trail] = [:]
        for t in tapped { out[t.id] = t }
        let starts = tapped.map(\.start)
        let names = Set(tapped.filter { !$0.isCombo && !$0.isVia }.map(\.name))
        for t in all where out[t.id] == nil {
            if starts.contains(where: { Geo.distance($0, t.start) < 60 }) { out[t.id] = t; continue }
            if t.isCombo || t.isVia, let parts = t.combo?.parts, parts.contains(where: names.contains) { out[t.id] = t }
        }
        return out.values.sorted { a, b in
            let da = Geo.distance(a.start, tap), db = Geo.distance(b.start, tap)
            if abs(da - db) > 40 { return da < db }
            let sa = a.scenic?.score ?? 0, sb = b.scenic?.score ?? 0
            if sa != sb { return sa > sb }
            return a.name < b.name
        }
    }
}
