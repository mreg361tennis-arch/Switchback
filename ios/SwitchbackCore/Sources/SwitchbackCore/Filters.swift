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
    public static func score(_ query: String, name: String, place: String) -> Int {
        let q = fold(query).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !q.isEmpty else { return 1 }
        let n = fold(name), p = fold(place)
        var s = 0
        let phrase = q.joined(separator: " ")
        if n == phrase || n == phrase + " trail" { s += 100 }
        else if n.hasPrefix(phrase) { s += 15 }
        for w in q {
            if n.hasPrefix(w) { s += 30 }
            else if n.contains(" " + w) { s += 20 }
            else if n.contains(w) { s += 10 }
            else if p.contains(w) { s += 5 }
            else { return 0 }
        }
        return s
    }

    static func before(_ a: (Trail, Int), _ b: (Trail, Int)) -> Bool {
        if a.1 != b.1 { return a.1 > b.1 }
        let la = a.0.name.count, lb = b.0.name.count
        if la != lb { return la < lb }
        return a.0.name < b.0.name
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
