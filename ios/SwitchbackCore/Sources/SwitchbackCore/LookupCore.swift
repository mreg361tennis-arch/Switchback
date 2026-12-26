import Foundation

/// How far our climb may be from AllTrails' and still be called that hike. Both are the total climb of the whole walk
/// (round trip for an out and back). Sharon's rule (Dec 25, 2026): 1,000 ft off isn't acceptable.
public enum ClimbLimit {
    public enum Check: Equatable, Sendable {
        /// within 25% and 500 ft (at least 100 ft allowed for a short, flat hike): can be sure
        case fits
        /// further off but under 1,000 ft: never sure, shown as not verified with the difference
        case notVerified(diffFt: Int)
        /// 1,000 ft or more off: never offered as that hike
        case tooFar(diffFt: Int)
        /// the page gives no climb
        case unknown
    }
    public static let sureFt = 500.0, floorFt = 100.0, rejectFt = 1_000.0
    static let ftPerM = 3.28084

    public static func check(pageGainM: Double?, oursM: Double) -> Check {
        guard let g = pageGainM, g > 0 else { return .unknown }
        let diffFt = abs(oursM - g) * ftPerM
        let gFt = g * ftPerM
        if diffFt >= rejectFt { return .tooFar(diffFt: Int(diffFt.rounded())) }
        if diffFt <= max(floorFt, min(0.25 * gFt, sureFt)) { return .fits }
        return .notVerified(diffFt: Int(diffFt.rounded()))
    }

    /// One plain sentence on the climb, for a card's note.
    public static func sentence(pageGainM: Double?, oursM: Double) -> String {
        let ours = Int((oursM * ftPerM).rounded())
        switch check(pageGainM: pageGainM, oursM: oursM) {
        case .unknown: return "AllTrails' page gives no climb, so the climb isn't checked (ours is \(ours) ft)."
        case .fits: return "The climb agrees: ours \(ours) ft, AllTrails \(Int(((pageGainM ?? 0) * ftPerM).rounded())) ft."
        case .notVerified(let d), .tooFar(let d):
            return "Not verified: our climb is \(ours) ft, \(d) ft \(oursM < (pageGainM ?? 0) ? "less" : "more") than AllTrails' \(Int(((pageGainM ?? 0) * ftPerM).rounded())) ft."
        }
    }
}

/// What a model pulled from search results: only names, and only names that appear in that text.
public struct LookupNames: Equatable, Sendable {
    public var town: String?
    public var trailhead: String?
    public var trails: [String]
    public var all: [String] { [town, trailhead].compactMap { $0 } + trails }

    public init(town: String? = nil, trailhead: String? = nil, trails: [String] = []) {
        self.town = town; self.trailhead = trailhead; self.trails = trails
    }

    /// Reads the model's answer: JSON {"town", "trailhead", "trails"}, possibly in a code fence. Coordinates and any
    /// other keys are ignored. With `sourceText`, a name counts only if its words appear together in that text (the
    /// model reads results, it doesn't recall). Nil when the answer can't be read or holds no usable name.
    public static func parse(_ answer: String, sourceText: String?) -> LookupNames? {
        guard let a = answer.firstIndex(of: "{"), let b = answer.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(answer[a...b].utf8)) as? [String: Any] else { return nil }
        func clean(_ v: Any?) -> String? {
            guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 3, s.count <= 80,
                  s.rangeOfCharacter(from: .letters) != nil,
                  // a coordinate pair or a number isn't a name
                  s.range(of: #"^-?\d+(\.\d+)?\s*,?\s*-?\d+(\.\d+)?$"#, options: .regularExpression) == nil,
                  !["null", "none", "unknown", "n/a"].contains(s.lowercased()) else { return nil }
            if let t = sourceText, !inText(s, t) { return nil }
            return s
        }
        var out = LookupNames(town: clean(o["town"]), trailhead: clean(o["trailhead"]),
                              trails: ((o["trails"] as? [Any]) ?? []).compactMap(clean))
        var seen = Set<String>()
        out.trails = out.trails.filter { seen.insert($0.lowercased()).inserted }.prefix(6).map { $0 }
        return out.all.isEmpty ? nil : out
    }

    /// The name's words, in order, somewhere in the text ("Baldwin Trail" in "...the Baldwin Trail climbs...").
    public static func inText(_ name: String, _ text: String) -> Bool {
        let w = TrailMatcher.tokens(name)
        guard !w.isEmpty else { return false }
        let t = " " + TrailMatcher.tokens(text).joined(separator: " ") + " "
        return t.contains(" " + w.joined(separator: " ") + " ")
    }
}

extension HikeLocator {
    /// Candidate spots (from search terms a model gave, say) where every part of the title is also found within
    /// `within` m. The terms alone never place a hike: a made-up name finds nothing, and a real trail of that name
    /// in another state has none of the title's other parts nearby.
    public static func confirmAt(_ candidates: [LonLat], parts points: [[LonLat]], within: Double = 5_000) -> Result {
        var found: [LonLat] = []
        for c in candidates where !points.isEmpty && points.allSatisfy({ $0.contains { Geo.distance($0, c) <= within } }) {
            // the spot is the title's first part nearest the candidate, so the place comes from our map
            guard let a = points[0].min(by: { Geo.distance($0, c) < Geo.distance($1, c) }) else { continue }
            if !found.contains(where: { Geo.distance($0, a) <= within }) { found.append(a) }
        }
        switch found.count {
        case 0: return .none
        case 1: return .one(found[0])
        default: return .several(found)
        }
    }

    /// The web's answer as a second check on a spot the map already gave: agrees if it puts the hike within 10 km.
    public enum WebCheck: Equatable, Sendable { case agreed, elsewhere([LonLat]), nothing }
    public static func webCheck(_ spot: LonLat, web: [LonLat], within: Double = 10_000) -> WebCheck {
        if web.isEmpty { return .nothing }
        if web.contains(where: { Geo.distance($0, spot) <= within }) { return .agreed }
        return .elsewhere(web)
    }
}

/// A U.S. state from an AllTrails address ("arizona", "new-mexico") as its two-letter code, so a hike is placed only
/// in the state its page names.
public enum USState {
    public static let codes: [String: String] = [
        "alabama": "AL", "alaska": "AK", "arizona": "AZ", "arkansas": "AR", "california": "CA", "colorado": "CO",
        "connecticut": "CT", "delaware": "DE", "district of columbia": "DC", "florida": "FL", "georgia": "GA", "hawaii": "HI",
        "idaho": "ID", "illinois": "IL", "indiana": "IN", "iowa": "IA", "kansas": "KS", "kentucky": "KY", "louisiana": "LA",
        "maine": "ME", "maryland": "MD", "massachusetts": "MA", "michigan": "MI", "minnesota": "MN", "mississippi": "MS",
        "missouri": "MO", "montana": "MT", "nebraska": "NE", "nevada": "NV", "new hampshire": "NH", "new jersey": "NJ",
        "new mexico": "NM", "new york": "NY", "north carolina": "NC", "north dakota": "ND", "ohio": "OH", "oklahoma": "OK",
        "oregon": "OR", "pennsylvania": "PA", "rhode island": "RI", "south carolina": "SC", "south dakota": "SD",
        "tennessee": "TN", "texas": "TX", "utah": "UT", "vermont": "VT", "virginia": "VA", "washington": "WA",
        "west virginia": "WV", "wisconsin": "WI", "wyoming": "WY"]

    /// "new-mexico", "New Mexico" or "NM" -> "NM"; nil for anything else (a country, a park).
    public static func code(_ s: String?) -> String? {
        guard let s else { return nil }
        let k = s.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if let c = codes[k] { return c }
        let up = k.uppercased()
        return codes.values.contains(up) ? up : nil
    }
}

extension HikeLocator {
    /// Each part's points kept only where they're in the page's state; with no state on the page, all of them.
    /// A point whose state isn't known is dropped when the page names one.
    public static func inState(_ points: [[LonLat]], state want: String?, stateAt: (LonLat) -> String?) -> [[LonLat]] {
        guard let want = USState.code(want) else { return points }
        return points.map { $0.filter { USState.code(stateAt($0)) == want } }
    }

    /// Some point within `within` m of the spot.
    public static func agrees(_ s: LonLat, _ pts: [LonLat], within: Double = 10_000) -> Bool {
        pts.contains { Geo.distance($0, s) <= within }
    }

    /// One of our trails at the spot carries the page's name and a distance within 35% of it: enough on its own to
    /// trust a spot our map gave.
    public static func trailFits(_ page: AllTrailsPage, at s: LonLat, trails: [Trail], within: Double = 5_000) -> Bool {
        trails.contains { t in
            Geo.distance(t.start, s) <= within && TrailMatcher.nameScore(page.name, trail: t) >= 0.85
                && (page.lengthM.map { abs(t.lengthM - $0) / max($0, 1) <= 0.35 } ?? true)
        }
    }
}
