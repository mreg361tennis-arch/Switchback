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
    /// A start the web gave, already checked on our map and moved to our own car park or road end (never the web's
    /// own point, which is read once and dropped).
    public var start: LonLat? = nil
    public var all: [String] { [town, trailhead].compactMap { $0 } + trails }

    public init(town: String? = nil, trailhead: String? = nil, trails: [String] = [], start: LonLat? = nil) {
        self.town = town; self.trailhead = trailhead; self.trails = trails; self.start = start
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


/// 0.7.5 web step for the start (Sharon's design, Dec 27 2026): a point the reading model copies out of a search
/// result counts only when code finds the same numbers in that result's text, it isn't AllTrails', it lies in the hike's
/// area, by a trail the title names on our map, and by a car park or road end of ours; the start is then OUR point.
/// One web search result: its page address and the text the search returned (read once, never kept).
public struct WebResult: Equatable, Sendable {
    public var url: String
    public var text: String
    public init(url: String, text: String) { self.url = url; self.text = text }
}

/// How the web's checked start compares with ours (0.7.5): more than about 300 m apart, she picks.
public enum StartAgreement: Equatable, Sendable { case agree, differ(Double), none }

/// What the web step came to, for the card's look-up line and for tests.
public enum WebOutcome: Equatable, Sendable {
    case found(start: LonLat, by: String)
    case noKey, noAnswer, failedChecks, capReached
}

/// The web step's order, with the searches and the reading passed in (so it can be tested with made-up answers):
/// each source in turn (Tavily basic, Tavily deeper, Exa), stopping at the first point that passes every check, or
/// when the time cap is reached. A source already searched for placing the hike is reused, never searched again.
public enum WebStartFlow {
    public typealias Fetch = () async -> (results: [WebResult], answer: String?)?
    public static func run(tries: [(name: String, fetch: Fetch)], hasKey: Bool, until: Date, now: () -> Date = Date.init,
                           check: (LonLat) -> LonLat?) async -> WebOutcome {
        guard hasKey else { return .noKey }
        var failed = false
        for t in tries {
            guard now() < until else { return .capReached }
            guard let f = await t.fetch(), !f.results.isEmpty else { continue }
            guard now() < until else { return .capReached }
            guard let a = f.answer else { continue }
            let all = WebStartCheck.parseAll(a, results: f.results)
            guard !all.isEmpty else { continue }
            // several start points: the first that agrees with a trailhead, car park or road end of ours wins over one
            // where no trail of ours starts (Lewis and Clark, Dec 28: a state page's point 560 m off, a trail site's on the lot)
            if let s = all.lazy.compactMap({ check(LonLat($0.lon, $0.lat)) }).first { return .found(start: s, by: t.name) }
            failed = true
        }
        return failed ? .failedChecks : .noAnswer
    }
}

public enum WebStartCheck {
    public static let capSeconds: Double = 30   // the whole web part; one constant, to change after real timings

    public struct Found: Equatable, Sendable {
        public var lat: Double, lon: Double
        public var sourceURL: String
        public init(lat: Double, lon: Double, sourceURL: String) { self.lat = lat; self.lon = lon; self.sourceURL = sourceURL }
    }

    /// Every start point the answer gives (its own, then each of "others"), each checked against the results it read.
    public static func parseAll(_ answer: String, results: [WebResult]) -> [Found] {
        var out: [Found] = []
        if let f = parse(answer, results: results) { out.append(f) }
        guard let a = answer.firstIndex(of: "{"), let b = answer.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(answer[a...b].utf8)) as? [String: Any],
              (o["status"] as? String)?.uppercased() == "FOUND", let others = o["others"] as? [[String: Any]] else { return out }
        for x in others.prefix(4) {
            guard let lat = num(x["latitude"]), let lon = num(x["longitude"]), let url = x["source_url"] as? String else { continue }
            let one = #"{"status":"FOUND","latitude":\#(lat),"longitude":\#(lon),"source_url":"\#(url.replacingOccurrences(of: "\"", with: ""))"}"#
            if let f = parse(one, results: results), !out.contains(where: { abs($0.lat - f.lat) < 1e-7 && abs($0.lon - f.lon) < 1e-7 }) { out.append(f) }
        }
        return out
    }

    /// The model's JSON ({"status","latitude","longitude","source_url",...}) checked against the results it read.
    public static func parse(_ answer: String, results: [WebResult]) -> Found? {
        guard let a = answer.firstIndex(of: "{"), let b = answer.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(answer[a...b].utf8)) as? [String: Any],
              (o["status"] as? String)?.uppercased() == "FOUND",
              let lat = num(o["latitude"]), let lon = num(o["longitude"]), let url = o["source_url"] as? String,
              abs(lat) <= 90, abs(lon) <= 180, !(abs(lat) < 0.01 && abs(lon) < 0.01) else { return nil }
        guard !url.lowercased().contains("alltrails.") else { return nil }
        guard let r = results.first(where: { $0.url == url }), !r.url.lowercased().contains("alltrails."),
              appears(lat, in: r.text), appears(lon, in: r.text) else { return nil }
        return Found(lat: lat, lon: lon, sourceURL: url)
    }

    static func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// The value is written in the text: as a decimal with at least 4 places (sign or N/S/E/W aside), or in degrees,
    /// minutes and seconds that come to it within about 3 m.
    public static func appears(_ v: Double, in text: String) -> Bool {
        let a = abs(v)
        if let re = try? NSRegularExpression(pattern: #"(\d{1,3}\.\d{4,})"#) {
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let r = Range(m.range(at: 1), in: text), let x = Double(text[r]), abs(x - a) < 0.00005 { return true }
            }
        }
        // 34°49'19.4"N style
        if let re = try? NSRegularExpression(pattern: #"(\d{1,3})\s*°\s*(\d{1,2})\s*['′]\s*(\d{1,2}(?:\.\d+)?)\s*(?:"|″|'')?"#) {
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text), let r3 = Range(m.range(at: 3), in: text),
                      let d = Double(text[r1]), let mi = Double(text[r2]), let se = Double(text[r3]) else { continue }
                if abs(d + mi / 60 + se / 3600 - a) < 0.00003 { return true }
            }
        }
        return false
    }

    /// The web's checked start against the route's own start: within about 300 m they agree.
    public static func compare(ours: LonLat, web: LonLat?) -> StartAgreement {
        guard let w = web else { return .none }
        let d = Geo.distance(ours, w)
        return d <= 300 ? .agree : .differ(d)
    }

    /// Our own start for a checked web point: by a trail the title names (150 m) and a car park or road end of ours
    /// (300 m), inside the hike's area. Nil = not used.
    public static func ourStart(for p: LonLat, page: AllTrailsPage, here: LonLat, builder b: RouteBuilder, places: [Place],
                                area: Double = 40_000) -> LonLat? {
        guard Geo.distance(p, here) <= area else { return nil }
        let pw = HikeBuilder.pageWords(page.name)
        let byNamed = b.trailInfo.values.contains { t in
            Geo.distance(t.start, p) <= 30_000 && ([t.name] + (t.aka ?? [])).contains { HikeBuilder.accounts($0, in: pw) != nil }
                && Polyline(t.coords).project(p).distanceFromLine <= 150
        }
        guard byNamed else { return nil }
        var ours: [LonLat] = places.filter { $0.kind == "trailhead" && $0.drivable == true }.map { $0.driveTo ?? $0.coord }
        let net = b.network
        for s in net.starts ?? [] where s.node < net.nodes.count { ours.append(net.nodes[s.node]) }
        return ours.filter { Geo.distance($0, p) <= 300 }.min { Geo.distance($0, p) < Geo.distance($1, p) }
    }
}
