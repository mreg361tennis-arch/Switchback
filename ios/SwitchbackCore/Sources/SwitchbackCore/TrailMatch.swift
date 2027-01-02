import Foundation

/// What Switchback reads from an open AllTrails trail page when she taps Open in Switchback: the name, the
/// figures AllTrails prints, the route type and the town it says the trail is near. Never the route line,
/// waypoints or map data. Read with fixed rules, so each figure is either read as printed or left out.
public struct AllTrailsPage: Codable, Hashable, Sendable {
    public var name: String
    public var miles: Double?
    public var gainFeet: Double?
    /// "Loop", "Out & back" or "Point to point"
    public var routeType: String?
    /// "Sedona, Arizona", from "trail near Sedona, Arizona".
    public var near: String?
    /// "arizona", from the page's address (alltrails.com/trail/us/arizona/...).
    public var region: String?
    public var url: String
    /// "Banff National Park": the park the page prints under the name (0.7.7). A name in the page's text, used for this
    /// one look-up like the title and figures; nothing else is taken from the page.
    public var park: String? = nil

    public init(name: String, miles: Double?, gainFeet: Double?, routeType: String?, near: String?, region: String?, url: String) {
        self.name = name; self.miles = miles; self.gainFeet = gainFeet; self.routeType = routeType
        self.near = near; self.region = region; self.url = url
    }

    public var lengthM: Double? { miles.map { $0 * 1609.344 } }
    public var gainM: Double? { gainFeet.map { $0 / 3.28084 } }

    /// "3.8 mi · 961 ft · Out & back"
    public var figuresLine: String {
        var p: [String] = []
        if let m = miles { p.append(String(format: "%.1f mi", m)) }
        if let g = gainFeet { p.append("\(Int(g.rounded())) ft") }
        if let r = routeType { p.append(r) }
        return p.joined(separator: " · ")
    }

    private static let states = ["alabama", "alaska", "arizona", "arkansas", "california", "colorado", "connecticut", "delaware",
        "florida", "georgia", "hawaii", "idaho", "illinois", "indiana", "iowa", "kansas", "kentucky", "louisiana", "maine",
        "maryland", "massachusetts", "michigan", "minnesota", "mississippi", "missouri", "montana", "nebraska", "nevada",
        "new hampshire", "new jersey", "new mexico", "new york", "north carolina", "north dakota", "ohio", "oklahoma", "oregon",
        "pennsylvania", "rhode island", "south carolina", "south dakota", "tennessee", "texas", "utah", "vermont", "virginia",
        "washington", "west virginia", "wisconsin", "wyoming"]

    /// Reads a trail page. `h1` is the page's main heading, `text` its visible text, `description` the page's
    /// own summary line (meta description). Returns nil when no trail name can be read.
    public static func read(url: String, h1: String, title: String, description: String, text: String) -> AllTrailsPage? {
        var name = h1.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            name = title.components(separatedBy: " | ").first ?? ""
            name = name.components(separatedBy: " - ").first ?? name
        }
        // "Devil's Bridge Trail, Arizona" -> "Devil's Bridge Trail"
        if let r = name.range(of: ", ", options: .backwards), states.contains(String(name[r.upperBound...]).lowercased()) {
            name = String(name[..<r.lowerBound])
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.lowercased() != "alltrails" else { return nil }

        // the address says the country and state: /trail/us/arizona/devils-bridge-trail
        var region: String?
        if let r = url.range(of: "/trail/") {
            let parts = url[r.upperBound...].split(separator: "/").map(String.init)
            if parts.count >= 3 { region = parts[1].replacingOccurrences(of: "-", with: " ") }
        }

        // labeled figures first ("Length 3.8 mi", "Elevation gain 961 ft"), which can't belong to another trail
        let figures = AllTrailsFigures.read(text)
        var miles = figures?.miles, gain = figures?.gainFeet, type = figures?.routeType
        // the page's own summary: "Get to know this 3.8-mile out-and-back trail near Sedona, Arizona."
        let summary = description + "\n" + text.prefix(4000)
        if let g = first(#"([0-9]+(?:\.[0-9]+)?)-(mile|kilometer|km)\s+(loop|out-and-back|point-to-point)"#, in: summary) {
            if miles == nil, let v = Double(g[0]) { miles = g[1].lowercased().hasPrefix("mile") ? v : v / 1.609344 }
            if type == nil { type = g[2].lowercased() == "loop" ? "Loop" : g[2].lowercased() == "out-and-back" ? "Out & back" : "Point to point" }
        }
        // the stats right under the name: only the first figures after the heading, so never a nearby trail's
        if miles == nil || gain == nil, let r = text.range(of: name) {
            let block = String(text[r.upperBound...].prefix(400))
            if miles == nil, let g = first(#"\b([0-9]+(?:\.[0-9]+)?)\s*(mi|km)\b"#, in: block), let v = Double(g[0]) {
                miles = g[1].lowercased() == "km" ? v / 1.609344 : v
            }
            if gain == nil, let g = first(#"\b([0-9][0-9,]*)\s*(ft|m)\b"#, in: block), let v = Double(g[0].replacingOccurrences(of: ",", with: "")) {
                gain = g[1].lowercased() == "m" ? v * 3.28084 : v
            }
        }
        var near: String?
        if let g = first(#"trail near ([A-Z][^.\n]{1,60}?)(?:\.|\n|$)"#, in: summary) { near = g[0].trimmingCharacters(in: .whitespaces) }
        var page = AllTrailsPage(name: name, miles: miles, gainFeet: gain, routeType: type, near: near, region: region, url: url)
        page.park = ParkName.read(text, after: name)
        return page
    }

    static func first(_ pattern: String, in t: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: t).map { String(t[$0]) } ?? "" }
    }
}

/// Finds our trail for an AllTrails page: name first, then distance, with climb weighted less.
public enum TrailMatcher {
    public struct Candidate: Sendable {
        public var trail: Trail
        public var nameScore: Double
        /// |ours - theirs| / theirs, nil when the page gives no distance
        public var lengthError: Double?
        public var gainError: Double?
        public var score: Double
        /// AllTrails' name exactly (or one of our other names for it, or a loop's name without its connectors)
        public var exact = false
        /// share of the trails and landmarks the page's description names that this route has
        public var hint = 0.0
        /// the page names this route's park
        public var inPark = false
        /// how many of the named places on public maps (trailheads, springs, summits, caves...) this route passes,
        /// and whether it meets them in the order the page names them
        public var checks = 0
        public var inOrder = false
        /// the name agrees only once numbers and extra words are set aside: counts only with agreeing figures
        public var loose = false
    }

    /// What the page's visible text says beyond the figures, read on her tap and never kept: its description
    /// (trails and landmarks it names) and the line under the title (the park).
    public struct Hints: Sendable {
        public var text: String
        /// public map points near the hike (OpenStreetMap and Forest Service peaks, springs, caves, arches,
        /// viewpoints, trailheads); the ones the text names become checkpoints a route should pass
        public var places: [Place]
        public init(text: String, places: [Place] = []) { self.text = text; self.places = places }
    }

    /// The places on our map that the page's text names, in the order it names them. Only positive evidence:
    /// a page also names what you see from the trail ("views of Wilson Mountain") and other ways in, so a route
    /// that misses one isn't marked down for it, only one that passes more is preferred.
    public static func checkpoints(_ hints: Hints?, page: AllTrailsPage) -> [(name: String, at: [LonLat])] {
        guard let h = hints, !h.places.isEmpty else { return [] }
        func norm(_ s: String) -> String {
            " " + s.lowercased().replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "'", with: "")
                .split { !($0.isLetter || $0.isNumber) }.joined(separator: " ") + " "
        }
        let text = norm(h.text + " " + page.name)
        var found: [(Int, String, [LonLat])] = []
        for pl in h.places {
            var key = norm(pl.name)
            if pl.kind == "trailhead" && !text.contains(key) { key = key.replacingOccurrences(of: " trailhead ", with: " ") + "trailhead " }
            guard key.count >= 7, let r = text.range(of: key) else { continue }
            let i = text.distance(from: text.startIndex, to: r.lowerBound)
            if let j = found.firstIndex(where: { $0.1 == pl.name }) { found[j].2.append(pl.coord) } else { found.append((i, pl.name, [pl.coord])) }
        }
        return found.sorted { $0.0 < $1.0 }.map { (name: $0.1, at: $0.2) }
    }

    /// Checkpoints a route passes within 80 m, and whether in the page's order (either way round, for a loop).
    static func passes(_ t: Trail, _ cps: [(name: String, at: [LonLat])]) -> (Int, Bool) {
        guard !cps.isEmpty, t.coords.count > 1 else { return (0, false) }
        let line = Polyline(t.coords)
        var along: [Double] = []
        for c in cps {
            let best = c.at.map { line.project($0) }.min { $0.distanceFromLine < $1.distanceFromLine }
            if let b = best, b.distanceFromLine <= 80 { along.append(b.along) }
        }
        let up = zip(along, along.dropFirst()).allSatisfy { $0 <= $1 }
        let down = zip(along, along.dropFirst()).allSatisfy { $0 >= $1 }
        return (along.count, along.count >= 2 && (up || down))
    }

    private static let stop: Set<String> = ["trail", "trails", "tr", "loop", "the", "via", "to", "and", "of", "a", "trailhead",
                                            "th", "path", "hike", "route", "out", "back", "from", "at", "in", "on", "with",
                                            "connector", "spur"]
    private static let swaps = ["mt": "mount", "mtn": "mountain", "st": "saint", "ck": "creek", "cyn": "canyon"]

    /// "Devil's Bridge Trail" -> ["devils", "bridge"]
    public static func tokens(_ s: String) -> [String] {
        let low = s.lowercased().replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
        let words = low.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        var out: [String] = []
        for w in words {
            let t = swaps[w] ?? w
            if !stop.contains(t) && !out.contains(t) { out.append(t) }
        }
        return out
    }

    /// Two words that are the same but for one slip: "kiln"/"klin", "soldiers"/"soldier", "scheurmann"/"schuerman".
    static func near(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let x = Array(a), y = Array(b)
        guard min(x.count, y.count) >= 4, abs(x.count - y.count) <= 1, x[0] == y[0] else { return false }
        // a plural ("Hermits", "Hermit")
        if a.hasSuffix("s") && String(x.dropLast()) == b || b.hasSuffix("s") && String(y.dropLast()) == a { return true }
        if x.count == y.count {
            let d = x.indices.filter { x[$0] != y[$0] }
            // two letters swapped ("Klin", "Kiln"; "Scheurman", "Schuerman")
            if d.count == 2 && d[1] == d[0] + 1 && x[d[0]] == y[d[1]] && x[d[1]] == y[d[0]] { return true }
            // one letter changed, only in longer words ("wave" and "cave" are different words)
            return d.count == 1 && x.count >= 6
        }
        // one letter missing ("Pinacle", "Pinnacle"), only in longer words
        let (s, l) = x.count < y.count ? (x, y) : (y, x)
        guard s.count >= 6 else { return false }
        return l.indices.contains { i in Array(l[..<i] + l[(i + 1)...]) == s }
    }
    /// How many words of `x` have a match in `y`, each word of `y` used once.
    static func common(_ x: Set<String>, _ y: Set<String>) -> Int {
        var free = Array(y), n = 0
        // exact matches first, so a slip never takes a word another one matches exactly
        for a in x.sorted() where free.contains(a) { free.remove(at: free.firstIndex(of: a)!); n += 1 }
        for a in x.sorted() where !y.contains(a) {
            if let i = free.firstIndex(where: { near(a, $0) }) { free.remove(at: i); n += 1 }
        }
        return n
    }

    /// 0...1: the share of words the two names have in common (Dice), allowing one-letter slips.
    public static func nameScore(_ a: String, _ b: String) -> Double {
        let x = Set(tokens(a)), y = Set(tokens(b))
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return min(1, 2 * Double(common(x, y)) / Double(x.count + y.count))
    }

    /// Names that agree once trail numbers, extra words and spacing are set aside: every word of one is in the
    /// other ("Summit Trail 300" in "Piestewa Peak Summit Trail #300", "Trail Through Time" in "Pickle Springs
    /// Natural Area Trail Through Time"), or the same letters ("River Scene", "Riverscene"). Numbers count only
    /// when both names have one in common ("Peak 5057" and "#101" are left out). The shorter name has to say
    /// something: two words, or one of six letters or more. Only for agreeing figures: see `decide`.
    public static func contained(_ page: String, _ ours: String, oursMayBeLonger: Bool = true) -> Bool {
        var a = tokens(page), b = tokens(ours)
        func num(_ w: String) -> Bool { w.allSatisfy(\.isNumber) }
        if Set(a.filter(num)).isDisjoint(with: b.filter(num)) { a = a.filter { !num($0) }; b = b.filter { !num($0) } }
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.joined() == b.joined() { return true }
        let x = Set(a), y = Set(b)
        func says(_ z: Set<String>) -> Bool { z.count >= 2 || (z.first?.count ?? 0) >= 6 }
        if says(y) && common(y, x) == y.count { return true }             // ours inside the page's name
        if oursMayBeLonger && says(x) && common(x, y) == x.count { return true }   // the page's inside ours
        return false
    }
    /// The page's route type exactly (a point-to-point page only takes a point-to-point route of ours).
    static func sameType(_ page: String?, _ t: Trail) -> Bool {
        switch page {
        case "Loop": return t.routeType == .loop && !t.isPointToPoint
        case "Out & back": return t.routeType == .outAndBack
        case "Point to point": return t.isPointToPoint
        default: return true
        }
    }
    /// The page's name with our trail's words taken out still names another of our trails: the page is about
    /// both ("Finger Rock Trail #42 to Pima Canyon Trail #62"), not about ours alone.
    static func restIsAnotherTrail(_ page: String, _ t: Trail, among trails: [Trail]) -> Bool {
        // a trail number both names carry ("#300") says it's this trail
        let pn = Set(tokens(page).filter { $0.allSatisfy(\.isNumber) })
        if !pn.isDisjoint(with: tokens(t.name).filter { $0.allSatisfy(\.isNumber) }) { return false }
        let rest = Set(tokens(page)).filter { w in !w.allSatisfy(\.isNumber) && !tokens(t.name).contains { near(w, $0) } }
        guard !rest.isEmpty else { return false }
        return trails.contains { o in
            guard o.id != t.id, !o.isCombo, !o.isVia else { return false }
            let ow = Set(tokens(o.name).filter { !$0.allSatisfy(\.isNumber) })
            return !ow.isEmpty && common(ow, rest) == ow.count
        }
    }
    /// "Gardeners Wall" for "Gardeners Wall via Tom's Thumb".
    static func viaDestination(_ t: Trail) -> String? {
        guard t.isVia, let r = t.name.range(of: " via ") else { return nil }
        return String(t.name[..<r.lowerBound])
    }

    static let minor = ["connector", "spur", "cutoff", "cut off", "access"]
    /// A route's main trails: connectors and spurs left out.
    static func mainParts(_ t: Trail) -> [String] {
        (t.combo?.parts ?? []).filter { p in !minor.contains { p.lowercased().contains($0) } }
    }
    /// True when most of a part's words are in the page's name.
    public static func covers(_ page: Set<String>, _ part: String) -> Bool {
        let q = Set(tokens(part))
        return !q.isEmpty && Double(common(q, page)) / Double(q.count) >= 0.66
    }
    /// Best name score for one of our routes. A loop made of several trails also scores by how much of the
    /// page's name its trails and landmarks account for (three quarters) and how many of its trails the page
    /// names (a quarter). A suggested route ("Shelter Bluff via Rock Quarry") scores by its whole name only,
    /// so it never stands in for the plain trail.
    public static func nameScore(_ page: String, trail t: Trail) -> Double {
        var s = ([t.name] + (t.aka ?? [])).map { nameScore(page, $0) }.max() ?? 0
        let parts = mainParts(t)
        let pt = Set(tokens(page))
        if t.isCombo, !parts.isEmpty, !pt.isEmpty {
            var words = Set<String>(), cov = 0
            for q in parts { words.formUnion(tokens(q)); if covers(pt, q) { cov += 1 } }
            for l in t.landmarks ?? [] where !l.name.isEmpty { words.formUnion(tokens(l.name)) }
            s = max(s, 0.75 * Double(common(pt, words)) / Double(pt.count) + 0.25 * Double(cov) / Double(parts.count))
        }
        return s
    }

    static func typeFits(_ page: String?, _ t: Trail) -> Bool {
        guard let p = page else { return true }
        switch p {
        case "Loop": return t.routeType == .loop && !t.isPointToPoint
        case "Out & back": return t.routeType == .outAndBack
        default: return true
        }
    }

    /// Our trails ranked for the page, best first. Only trails with at least one word of the name in common.
    /// A loop's name without connector and access stretches: "White Connector 1 to Dogwood Loop" -> "Dogwood Loop".
    public static func cleanName(_ t: Trail) -> String {
        guard t.isCombo, let parts = t.combo?.parts, !parts.isEmpty else { return t.name }
        let real = parts.filter { p in !connectorWords.contains { p.lowercased().range(of: "\\b\($0)\\b", options: .regularExpression) != nil } }
        guard !real.isEmpty, real.count < parts.count else { return t.name }
        let j = real.prefix(3).map { $0.replacingOccurrences(of: " Trail", with: "").replacingOccurrences(of: " trail", with: "") }
            .joined(separator: " to ")
        return j.lowercased().hasSuffix(" loop") ? j : j + " Loop"
    }
    static let connectorWords = ["access", "connector", "parking", "link", "spur", "cut-off", "cutoff", "tie"]

    /// Names a route carries: its own, its trails', its landmarks', where a suggested route goes.
    static func words(_ t: Trail) -> [String] {
        var w = [t.name, cleanName(t)] + (t.aka ?? []) + (t.combo?.parts ?? [])
        w += (t.landmarks ?? []).map(\.name).filter { !$0.isEmpty }
        if let v = t.viaTo { w.append(v) }
        return w
    }

    /// The trail and landmark names near here that the page's text names, other than the trail itself.
    static func mentioned(_ page: AllTrailsPage, _ text: String, among trails: [Trail]) -> [String] {
        let low = text.lowercased()
        guard !low.isEmpty else { return [] }
        let own = Set(tokens(page.name))
        var seen = Set<String>(), out: [String] = []
        for t in trails {
            for n in words(t) {
                let key = n.lowercased().replacingOccurrences(of: " trail", with: "").replacingOccurrences(of: " loop", with: "")
                guard key.count >= 4, !seen.contains(key) else { continue }
                seen.insert(key)
                let nt = Set(tokens(key))
                if nt.isEmpty || nt.isSubset(of: own) { continue }
                if low.contains(key) { out.append(key) }
            }
        }
        return out
    }

    static let genericParkWords: Set<String> = ["state", "park", "county", "memorial", "conservation", "area", "national",
                                                "forest", "wilderness", "recreation", "natural", "city", "dr", "edmund"]

    public static func rank(_ page: AllTrailsPage, among trails: [Trail], hints: Hints? = nil) -> [Candidate] {
        var out: [Candidate] = []
        let text = hints?.text ?? ""
        let named = mentioned(page, text, among: trails)
        let pageWords = Set(tokens(text))
        let cps = checkpoints(hints, page: page)
        for t in trails where !t.isReversed && t.noRoute != true {
            var n = nameScore(page.name, trail: t)
            // a suggested route to somewhere ("Gardeners Wall via Tom's Thumb") only if the page names where
            var loose = false
            let destNamed = viaDestination(t).map { covers(Set(tokens(page.name)), $0) } ?? true
            // the same name but for a trail number ("Pima Canyon Trail", "Pima Canyon Trail #62") is that trail
            if n < 0.85, ([t.name] + (t.aka ?? [])).contains(where: { nm in
                let a = tokens(page.name).filter { !$0.allSatisfy(\.isNumber) }, b = tokens(nm).filter { !$0.allSatisfy(\.isNumber) }
                return !a.isEmpty && Set(a) == Set(b)
            }) { n = 0.9 }
            if n < 0.85, destNamed, sameType(page.routeType, t),
               ([t.name, cleanName(t)] + (t.aka ?? [])).contains(where: { contained(page.name, $0, oursMayBeLonger: !t.isCombo && !t.isVia) }),
               !restIsAnotherTrail(page.name, t, among: trails) {
                n = 0.86; loose = true
            }
            guard n > 0 else { continue }
            let le = page.lengthM.map { abs(t.lengthM - $0) / max($0, 1) }
            // our climb reads low on steep hikes: up to a quarter under AllTrails' doesn't count against
            let ge = page.gainM.map { g in t.gainM < g ? max(0, 0.75 * g - t.gainM) / max(g, 30) : (t.gainM - g) / max(g, 30) }
            var s = 0.6 * n
            s += 0.30 * (le.map { max(0, 1 - $0 / 0.4) } ?? 0.5)
            s += 0.10 * (ge.map { max(0, 1 - $0 / 0.6) } ?? 0.5)
            s -= typeFits(page.routeType, t) ? 0 : 0.15
            var c = Candidate(trail: t, nameScore: n, lengthError: le, gainError: ge, score: s)
            c.loose = loose
            c.exact = ([t.name, cleanName(t)] + (t.aka ?? [])).contains { nameScore(page.name, $0) >= 0.99 }
            if !named.isEmpty {
                let w = words(t).joined(separator: " | ").lowercased()
                c.hint = Double(named.filter { w.contains($0) }.count) / Double(named.count)
                c.score += 0.1 * c.hint
            }
            (c.checks, c.inOrder) = passes(t, cps)
            if !cps.isEmpty { c.score += 0.1 * Double(c.checks) / Double(cps.count) }
            if let pk = t.parkName {
                let pw = Set(tokens(pk)).subtracting(genericParkWords)
                c.inPark = !pw.isEmpty && common(pw, pageWords) == pw.count
            }
            out.append(c)
        }
        return out.sorted { $0.score > $1.score }
    }

    public enum Decision: Sendable {
        /// one of our trails, as sure as names and figures allow
        case sure(Trail)
        /// one of our trails with AllTrails' name, but a different length: shown with that said plainly
        case lengthDiffers(Trail)
        /// one of our trails with AllTrails' name and distance, but a climb 25% or 500 ft off: not verified
        case climbDiffers(Trail)
        /// two or three about as likely: she picks, on a map
        case choose([Trail])
        /// nothing of ours with that name nearby
        case none
    }

    /// The same walk listed twice (a loop and its reverse, a copy from another start).
    static func sameRoute(_ a: Trail, _ b: Trail) -> Bool {
        Geo.distance(a.start, b.start) < 150 && abs(a.lengthM - b.lengthM) < 0.05 * max(a.lengthM, 1)
    }
    static func distinct(_ cs: [Candidate]) -> [Candidate] {
        var out: [Candidate] = []
        for c in cs where !out.contains(where: { sameRoute($0.trail, c.trail) }) { out.append(c) }
        return out
    }

    /// Sure only when one route has AllTrails' name (or most of it), the same kind of route, the distance within
    /// 15% and a climb that isn't far off. A wrong card shown as sure is the worst result, so two such routes
    /// become a choice. With AllTrails' name but not its distance, the name wins, said plainly; two of those
    /// about as near become a choice too.
    /// Furthest off the page's length one of ours can be and still be offered as that hike.
    public static let maxOff = 0.35

    public static func decide(_ page: AllTrailsPage, among trails: [Trail], hints: Hints? = nil) -> Decision {
        // 1,000 ft or more off AllTrails' climb is never that hike, in any answer
        func climb(_ c: Candidate) -> ClimbLimit.Check { ClimbLimit.check(pageGainM: page.gainM, oursM: c.trail.gainM) }
        func climbSure(_ c: Candidate) -> Bool { switch climb(c) { case .fits, .unknown: return true; default: return false } }
        let cs = rank(page, among: trails, hints: hints).filter { if case .tooFar = climb($0) { return false }; return true }
        func lk(_ c: Candidate) -> Double { c.lengthError ?? 0 }
        // when the page names a park and some of our routes are in it, only those count
        func inPark(_ xs: [Candidate]) -> [Candidate] { xs.contains(where: \.inPark) ? xs.filter(\.inPark) : xs }
        let strong = inPark(distinct(cs.filter { $0.nameScore >= 0.85 }))
        let fits = strong.filter { typeFits(page.routeType, $0.trail) && lk($0) <= 0.15 && climbSure($0) }
        // a name that agrees only loosely counts only when nothing with the name itself fits
        let close = fits.contains { !$0.loose } ? fits.filter { !$0.loose } : fits
        let exact = close.filter(\.exact)
        // a route that passes clearly fewer of the places the page names than another fitting one isn't sure
        func checked(_ pick: Candidate) -> Decision {
            let rivals = inPark(distinct(cs.filter { $0.nameScore >= 0.5 && typeFits(page.routeType, $0.trail) && lk($0) <= 0.25 }))
                .filter { !sameRoute($0.trail, pick.trail) && $0.checks >= pick.checks + 2 }
            if let r = rivals.first { return .choose([r.trail, pick.trail]) }
            // one of ours carries the page's exact name at another length: she should see both
            if !pick.exact, let ex = strong.first(where: { $0.exact && typeFits(page.routeType, $0.trail) && lk($0) <= maxOff
                                                            && !sameRoute($0.trail, pick.trail) }) {
                return .choose([pick.trail, ex.trail])
            }
            return .sure(pick.trail)
        }
        func cpv(_ c: Candidate) -> Double { Double(c.checks) + (c.inOrder ? 0.5 : 0) }
        if close.count == 1 || exact.count == 1 { return checked(exact.first ?? close[0]) }
        if close.count > 1 {
            // the description names trails or landmarks that only one of them passes
            let byHint = close.sorted { $0.hint > $1.hint }
            if byHint[0].hint > 0 && byHint[0].hint - byHint[1].hint >= 0.34 { return checked(byHint[0]) }
            // or it passes more of the places the page names, in its order
            let byCheck = close.sorted { cpv($0) > cpv($1) }
            if byCheck[0].checks >= 2 && cpv(byCheck[0]) - cpv(byCheck[1]) >= 1 { return .sure(byCheck[0].trail) }
            return .choose(close.sorted { lk($0) < lk($1) }.prefix(3).map(\.trail))
        }
        // the name, kind and distance agree but the climb is 25% or 500 ft off (under 1,000): never sure, said plainly
        let offClimb = strong.filter { typeFits(page.routeType, $0.trail) && lk($0) <= 0.15 && !climbSure($0) }
        if offClimb.count == 1 { return .climbDiffers(offClimb[0].trail) }
        if offClimb.count > 1 { return .choose(offClimb.prefix(3).map(\.trail)) }
        // never one of ours as "this hike, another length" when it's more than 35% off: that's another hike
        // (a short trail of the same name, or the whole trail a popular hike is part of); the page then gets
        // a route made to its distance instead. A name that agrees only loosely needs agreeing figures.
        let named = strong.filter { !$0.loose && ($0.lengthError ?? 0) <= maxOff }
        let ex = named.filter(\.exact)
        let exFit = ex.filter { typeFits(page.routeType, $0.trail) }
        let fitStrong = named.filter { typeFits(page.routeType, $0.trail) }
        // another kind of route (a loop for an out-and-back page) only when the page doesn't say which
        let anyType = page.routeType == nil
        var pick = !exFit.isEmpty ? exFit : !fitStrong.isEmpty ? fitStrong : anyType ? (!ex.isEmpty ? ex : named) : []
        if !pick.isEmpty {
            pick.sort { lk($0) - 0.1 * $0.hint < lk($1) - 0.1 * $1.hint }
            if pick.count > 1 && lk(pick[1]) - lk(pick[0]) < 0.15 && !(pick[0].hint - pick[1].hint >= 0.34) {
                return .choose(pick.prefix(3).map(\.trail))
            }
            return .lengthDiffers(pick[0].trail)
        }
        let mid = inPark(distinct(cs.filter { $0.nameScore >= 0.7 && !$0.loose && ($0.lengthError ?? 0) <= maxOff
                                              && typeFits(page.routeType, $0.trail) }))
        if mid.count >= 2 { return .choose(mid.prefix(3).map(\.trail)) }
        return .none
    }

    /// The sure match, if any (kept for tests and simple callers).
    public static func best(_ page: AllTrailsPage, among trails: [Trail]) -> Candidate? {
        if case .sure(let t) = decide(page, among: trails) { return rank(page, among: trails).first { $0.trail.id == t.id } }
        return nil
    }
}

/// A probable route for an AllTrails page we have no close match for, built from OpenStreetMap lines that carry
/// the page's trail name, at the page's distance. Always labeled as a probable route, never as AllTrails' own.
public enum ProbableRoute {
    /// The walked line and its heights for an out-and-back that turns around after `oneWayM`.
    static func cut(_ line: [LonLat], _ eles: [Double?], oneWayM: Double) -> ([LonLat], [Double?]) {
        var pts = [line[0]], es = [eles.first ?? nil]
        var d = 0.0
        for i in 1..<line.count {
            let step = Geo.distance(line[i - 1], line[i])
            if d + step >= oneWayM {
                let f = step > 0 ? (oneWayM - d) / step : 0
                pts.append(LonLat(line[i - 1].lon + (line[i].lon - line[i - 1].lon) * f, line[i - 1].lat + (line[i].lat - line[i - 1].lat) * f))
                let a = eles[i - 1], b = eles[i]
                es.append(a.flatMap { a in b.map { a + ($0 - a) * f } } ?? a)
                return (pts, es)
            }
            d += step
            pts.append(line[i]); es.append(eles[i])
        }
        return (pts, es)
    }

    /// Heights along a line from a trail's profile.
    static func heights(_ line: [LonLat], profile: [ProfilePoint]) -> [Double?] {
        guard profile.count > 1 else { return line.map { _ in nil } }
        var out: [Double?] = [], d = 0.0, j = 0
        for (i, p) in line.enumerated() {
            if i > 0 { d += Geo.distance(line[i - 1], p) }
            while j < profile.count - 2 && profile[j + 1].distance < d { j += 1 }
            let a = profile[j], b = profile[j + 1]
            let f = b.distance > a.distance ? min(1, max(0, (d - a.distance) / (b.distance - a.distance))) : 0
            out.append(a.elevation + (b.elevation - a.elevation) * f)
        }
        return out
    }

    /// Makes the walk: a loop when the line closes and the page says loop, otherwise out and back, turned
    /// around where the page's distance runs out (or at the line's end).
    /// Points at most 20 m apart, heights filled between, so the turnaround and the climb read well.
    static func densify(_ line: [LonLat], _ eles: [Double?]) -> ([LonLat], [Double?]) {
        var pts = [line[0]], es = [eles.first ?? nil]
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i], d = Geo.distance(a, b)
            let n = max(1, Int((d / 20).rounded(.up)))
            for k in 1...n {
                let f = Double(k) / Double(n)
                pts.append(LonLat(a.lon + (b.lon - a.lon) * f, a.lat + (b.lat - a.lat) * f))
                let ea = eles[i - 1], eb = eles[i]
                es.append(ea.flatMap { x in eb.map { x + ($0 - x) * f } } ?? (k == n ? eb : ea))
            }
        }
        return (pts, es)
    }

    /// A line whose two ends meet (within 60 m, or 2% of its length).
    public static func closes(_ line: [LonLat]) -> Bool {
        guard line.count >= 2 else { return false }
        return Geo.distance(line[0], line[line.count - 1]) <= max(60, 0.02 * Geo.length(line))
    }

    /// A page AllTrails calls a loop: its route must end where it starts ("If it identifies as a loop, then the start
    /// should be same place as end"). Every path that makes a card checks this; no loop = no route on the card.
    public static func loopBroken(_ page: AllTrailsPage, _ t: Trail) -> Bool {
        page.routeType == "Loop" && t.coords.count >= 2 && (t.routeType == .outAndBack || !closes(t.coords))
    }

    /// Note added to a card whose line was turned around at AllTrails' half distance: its distance agrees by design.
    public static let turnedNote = " The route turns around at half AllTrails' distance, so the distance agrees by design; the climb is the real check."

    public static func walk(_ line: [LonLat], _ eles: [Double?], page: AllTrailsPage, id: String) -> Trail? {
        guard line.count >= 2, eles.count == line.count else { return nil }
        let (line, eles) = densify(line, eles)
        let length = Geo.length(line)
        let isLoop = closes(line)
        var pts = line, es = eles
        var turned = false
        if page.routeType == "Loop" {
            // a loop page never gets a doubled or cut line
            guard isLoop else { return nil }
        } else if page.routeType == "Point to point" {
            if !isLoop, let w = page.lengthM, w < length { (pts, es) = cut(line, eles, oneWayM: w) }
        } else if !(isLoop && page.routeType != "Out & back") {
            let target = page.lengthM.map { $0 / 2 } ?? length
            (pts, es) = cut(line, eles, oneWayM: min(target, length))
            pts += pts.dropLast().reversed()
            es += es.dropLast().reversed()
            turned = page.lengthM != nil && target < length
        }
        let f = GPXFile(name: page.name, creator: "Switchback", points: pts, elevations: es, isRouteOnly: false)
        guard var t = GPXImport.makeTrail(f, id: id) else { return nil }
        // a route 1,000 ft or more off AllTrails' climb is never offered as that hike
        if case .tooFar = ClimbLimit.check(pageGainM: page.gainM, oursM: t.gainM) { return nil }
        if turned { t.matchNote = turnedNote }
        return t
    }

    /// For a loop page naming several trails ("Seven Sacred Pools, Soldier Pass and Brins Mesa Loop"): our loop
    /// that takes at least two of them and accounts for most of the name (its landmarks count), nearest in length.
    static func loopPick(_ page: AllTrailsPage, among trails: [Trail]) -> Trail? {
        let pt = Set(TrailMatcher.tokens(page.name))
        guard !pt.isEmpty else { return nil }
        var found: [(Double, Trail)] = []
        for t in trails where t.routeType == .loop && !t.isPointToPoint && !t.isReversed {
            let parts = TrailMatcher.mainParts(t)
            guard parts.count >= 2 else { continue }
            let cov = parts.filter { TrailMatcher.covers(pt, $0) }.count
            var words = Set<String>()
            for q in parts { words.formUnion(TrailMatcher.tokens(q)) }
            for l in t.landmarks ?? [] where !l.name.isEmpty { words.formUnion(TrailMatcher.tokens(l.name)) }
            let f = Double(pt.intersection(words).count) / Double(pt.count)
            if cov >= 2 && f >= 0.5 { found.append((f, t)) }
        }
        guard let top = found.map({ $0.0 }).max() else { return nil }
        let best = found.filter { $0.0 >= top - 0.01 }.map { $0.1 }
        guard let w = page.lengthM else { return best.first }
        return best.min { abs($0.lengthM - w) < abs($1.lengthM - w) }
    }

    /// From our own trails near the page: for a loop page our loop through the trails it names; otherwise the
    /// trail whose name fits best, at the page's distance. Returns the new card and the trail it came from.
    /// The page's climb against ours, with the builder's limits (70% less 10 m to 125% plus 10 m); no climb given fits.
    public static func climbFits(_ page: AllTrailsPage, _ t: Trail) -> Bool {
        guard let g = page.gainM, g > 0 else { return true }
        if case .tooFar = ClimbLimit.check(pageGainM: g, oursM: t.gainM) { return false }
        return t.gainM >= 0.7 * g - 10 && t.gainM <= 1.25 * g + 10
    }

    public static func fromOurTrails(_ page: AllTrailsPage, among trails: [Trail], id: String) -> (Trail, Trail)? {
        if page.routeType == nil || page.routeType == "Loop", let src = loopPick(page, among: trails), src.coords.count >= 2,
           let t = walk(src.coords, heights(src.coords, profile: src.profile), page: page, id: id), climbFits(page, t) {
            return (t, src)
        }
        let ranked = TrailMatcher.rank(page, among: trails).filter { $0.nameScore >= 0.5 && !$0.trail.isCombo }
        guard let top = ranked.first?.nameScore else { return nil }
        // the best-named trails; among them the one that can make the page's distance
        let named = ranked.filter { $0.nameScore >= top - 0.01 }
        let want = page.lengthM
        let pick = named.min { a, b in
            guard let w = want else { return a.score > b.score }
            func reach(_ t: Trail) -> Double { abs(min(t.routeType == .outAndBack ? 2 * t.oneWayM : t.lengthM, w * 1.0) - w) }
            return reach(a.trail) < reach(b.trail)
        }
        guard let src = pick?.trail, src.coords.count >= 2 else { return nil }
        // "X via Y": our trail has to carry Y's words too, or it's another hike of a like name
        if let r = page.name.range(of: " via ", options: .caseInsensitive) {
            let via = Set(TrailMatcher.tokens(String(page.name[r.upperBound...])).filter { !["trail", "trails", "the", "loop"].contains($0) && !$0.allSatisfy(\.isNumber) })
            let ours = Set(([src.name] + (src.aka ?? [])).flatMap { TrailMatcher.tokens($0) })
            if !via.isEmpty, TrailMatcher.common(via, ours) < via.count { return nil }
        }
        let line = src.coords
        let eles = heights(line, profile: src.profile)
        guard let t = walk(line, eles, page: page, id: id), climbFits(page, t) else { return nil }
        return (t, src)
    }

    /// Joins OpenStreetMap ways (each a list of points) whose ends meet into the longest connected line,
    /// started at the end nearest `near`.
    public static func join(_ ways: [[LonLat]], near: LonLat?) -> [LonLat] {
        var pool = ways.filter { $0.count >= 2 }
        guard !pool.isEmpty else { return [] }
        func ends(_ w: [LonLat]) -> (LonLat, LonLat) { (w[0], w[w.count - 1]) }
        // grow a chain from each way; keep the longest
        var best: [LonLat] = []
        for seed in pool.indices {
            var chain = pool[seed]
            var used: Set<Int> = [seed]
            var grew = true
            while grew {
                grew = false
                for i in pool.indices where !used.contains(i) {
                    let (a, b) = ends(pool[i]), (s, e) = ends(chain)
                    if Geo.distance(e, a) < 25 { chain += pool[i].dropFirst(); used.insert(i); grew = true }
                    else if Geo.distance(e, b) < 25 { chain += pool[i].reversed().dropFirst(); used.insert(i); grew = true }
                    else if Geo.distance(s, b) < 25 { chain = pool[i] + chain.dropFirst(); used.insert(i); grew = true }
                    else if Geo.distance(s, a) < 25 { chain = pool[i].reversed() + chain.dropFirst(); used.insert(i); grew = true }
                }
            }
            if Geo.length(chain) > Geo.length(best) { best = chain }
        }
        pool = []
        if let p = near, best.count >= 2, Geo.distance(p, best[best.count - 1]) < Geo.distance(p, best[0]) { best.reverse() }
        return best
    }
}

public extension ProbableRoute {
    /// "AllTrails 3.8 mi · 961 ft. Ours 3.7 mi · 826 ft."
    static func compare(_ page: AllTrailsPage, _ t: Trail) -> String {
        let theirs = [page.miles.map { String(format: "%.1f mi", $0) }, page.gainFeet.map { "\(Int($0.rounded())) ft" }].compactMap { $0 }
        let ours = String(format: "%.1f mi", t.lengthM / 1609.344) + " · \(Int((t.gainM * 3.28084).rounded())) ft"
        var out = (theirs.isEmpty ? "" : "AllTrails \(theirs.joined(separator: " · ")). ") + "Ours \(ours)."
        switch ClimbLimit.check(pageGainM: page.gainM, oursM: t.gainM) {
        case .fits: break
        case .unknown: out += " AllTrails' page gives no climb, so the climb isn't checked."
        case .notVerified(let d), .tooFar(let d): out += " Climb not verified: \(d) ft apart."
        }
        return out
    }

    /// The card for a close match, a probable route, or a page with no route found: always says which.
    static func label(_ t: inout Trail, page: AllTrailsPage, from src: Trail?, live: Bool) {
        t.name = page.name
        t.source = "alltrails"
        t.subtitle = "Probable route"
        let how = src.map { "built from our \($0.name) at AllTrails' distance" } ?? (live ? "built from OpenStreetMap trails with this name" : "")
        let turned = t.matchNote == turnedNote
        t.matchNote = "Probable route, not verified: \(how). Not AllTrails' own line. " + compare(page, t) + (turned ? turnedNote : "")
    }

    /// A card with AllTrails' figures and no route yet, at the town the page names. Add route fills it.
    static func noRouteCard(_ page: AllTrailsPage, at p: LonLat, id: String) -> Trail {
        let len = page.lengthM ?? 0, gain = page.gainM ?? 0
        let type: RouteType = page.routeType == "Out & back" ? .outAndBack : .loop
        var t = Trail(id: id, name: page.name, subtitle: "No route yet", source: "alltrails", parkId: nil, parkName: nil, areas: [],
                      locality: page.near, start: p, routeKind: "import", lengthM: len, oneWayM: type == .outAndBack ? len / 2 : len,
                      gainM: gain, lossM: gain, difficulty: TrailStats.difficulty(gainM: gain, lengthM: len, dists: [], eles: []),
                      minutes: HikingPace.minutes(lengthM: len, gainM: gain), routeType: type, maxEleM: 0, minEleM: 0, startEleM: 0,
                      coords: [p], display: [], profile: [], bbox: [p.lon, p.lat, p.lon, p.lat], downloadBytes: nil)
        t.noRoute = true
        t.matchNote = "No route found for this trail yet. The distance and climb are AllTrails' figures. Add a GPX file to put the route on this card."
        return t
    }

    /// A GPX file's line on a card made from an AllTrails page: same card, same name, now with a route.
    static func attach(_ f: GPXFile, to card: Trail, builder: RouteBuilder? = nil) -> Trail? {
        guard var t = GPXImport.makeTrail(f, id: card.id, builder: builder) else { return nil }
        t.name = card.name
        t.source = "alltrails"
        t.subtitle = "Route from a GPX file"
        t.matchNote = "Route from your GPX file (\(f.name)). " + String(format: "%.1f mi · %d ft.", t.lengthM / 1609.344, Int((t.gainM * 3.28084).rounded()))
        return t
    }
}

public extension ProbableRoute {
    /// Our trail turned around (or cut) at AllTrails' distance, as a new card labeled as a probable route.
    static func version(of src: Trail, page: AllTrailsPage, id: String) -> Trail? {
        guard src.coords.count >= 2, var t = walk(src.coords, heights(src.coords, profile: src.profile), page: page, id: id) else { return nil }
        label(&t, page: page, from: src, live: false)
        return t
    }
}

public extension ProbableRoute {
    /// A popular hike that is part of a longer trail ("Fremont Saddle via Peralta", "Ooh Aah Point via
    /// South Kaibab", "Tom's Thumb Trail"): when the page's name names a place on public maps (a saddle,
    /// viewpoint, spring, peak...), our route goes along the trails from a trailhead to that place and back,
    /// and is kept only if it comes within 25% of the page's distance. Trails the name gives ("via Peralta",
    /// "from Bear Canyon") are the way there. Out-and-back pages only.
    static func toNamedPlace(_ page: AllTrailsPage, places: [Place], trails: [Trail], builder b: RouteBuilder?, id: String)
        -> (trail: Trail, place: String)? {
        guard let b, page.routeType == nil || page.routeType == "Out & back" else { return nil }
        let pageWords = Set(TrailMatcher.tokens(page.name))
        func num(_ w: String) -> Bool { w.allSatisfy(\.isNumber) }
        // places the name names, most specific first
        var named: [Place] = []
        for p in places where p.kind != "trailhead" {
            let w = Set(TrailMatcher.tokens(p.name).filter { !num($0) })
            guard !w.isEmpty, w.joined().count >= 5, TrailMatcher.common(w, pageWords) == w.count else { continue }
            named.append(p)
        }
        named.sort { TrailMatcher.tokens($0.name).count > TrailMatcher.tokens($1.name).count }
        guard !named.isEmpty else { return nil }
        let heads = places.filter { $0.kind == "trailhead" }
        var best: (t: Trail, place: String, err: Double)?
        for pl in named.prefix(3) {
            let pw = Set(TrailMatcher.tokens(pl.name).filter { !num($0) })
            // where to turn around: the far end of a trail named for the place ("Plateau Point Trail"), else
            // the nearest point of a trail to the place (a peak or a rock can stand a little off the trail)
            var goal: NetPoint?
            if let own = trails.first(where: { t in !t.isCombo && !t.isVia && t.coords.count > 1
                    && TrailMatcher.common(pw, Set(TrailMatcher.tokens(t.name))) == pw.count
                    && Polyline(t.coords).project(pl.coord).distanceFromLine < 1000 }) {
                let end = [own.coords.first!, own.coords.last!].min { Geo.distance($0, pl.coord) < Geo.distance($1, pl.coord) }!
                goal = b.snap(end, within: 60)
            }
            if goal == nil { goal = b.snap(pl.coord, within: ["peak", "rock", "arch", "cave"].contains(pl.kind) ? 400 : 150) }
            guard let goal else { continue }
            let rest = pageWords.subtracting(TrailMatcher.tokens(pl.name)).filter { !num($0) }
            // where to start: the trailhead ends of trails the rest of the name gives; with nothing left,
            // trailheads within 4 km
            var starts: [(LonLat, String?)] = []
            if rest.isEmpty {
                starts = heads.filter { Geo.distance($0.coord, goal.point) < 4000 }.map { ($0.coord, nil) }
            } else {
                for t in trails where !t.isCombo && !t.isVia && !t.isCustom && t.coords.count > 1 && Geo.distance(t.start, pl.coord) < 20_000 {
                    let tw = Set(TrailMatcher.tokens(t.name).filter { !num($0) })
                    // every word of our trail's name is in the page's ("Peralta" in "via Peralta Canyon Trail"),
                    // or two of the page's other words are in ours
                    guard !tw.isEmpty, TrailMatcher.common(tw, pageWords) == tw.count || TrailMatcher.common(tw, Set(rest)) >= min(2, rest.count)
                    else { continue }
                    let ends = [t.coords.first!, t.coords.last!]
                    let atHead = ends.filter { e in heads.contains { Geo.distance($0.coord, e) < 300 } }
                    starts += (atHead.isEmpty ? ends : atHead).map { ($0, t.id) }
                }
            }
            for (s, via) in starts.prefix(24) {
                // two ways to measure it: the named trail alone when it reaches the place, and the shortest walk
                // along all trails (a road or a line mapped beside it can be shorter); the page's distance decides
                var paths: [[RoutePiece]] = []
                if let v = via, let a = b.snap(s, onLine: v, within: 60), let z = b.snap(pl.coord, onLine: v, within: 150) {
                    paths.append(b.slice(v, from: a.along, to: z.along))
                }
                if let a = b.snap(s, within: 60), let p = b.path(from: a, to: goal) { paths.append(p) }
                for path in paths where !path.isEmpty {
                    let len = path.reduce(0) { $0 + $1.length }
                    guard len > 100 else { continue }
                    // a fair part of the way on the trail the name gives
                    if let v = via, path.filter({ $0.line == v }).reduce(0, { $0 + $1.length }) < 0.3 * len { continue }
                    let err = page.lengthM.map { abs(2 * len - $0) / max($0, 1) } ?? 0
                    if err <= 0.25, err < (best?.err ?? .infinity),
                       var r = b.makeTrail(path, name: page.name, id: id, outAndBack: true) {
                        r.source = "alltrails"
                        r.subtitle = "Our route to \(pl.name)"
                        r.matchNote = "Not verified: our route to \(pl.name) on \(b.namesInOrder(path).joined(separator: " and ")), turned around there "
                            + "as the page's name says. Not AllTrails' own line. " + compare(page, r)
                            + (err > 0.1 ? " The difference may be where the hike starts." : "")
                        best = (r, pl.name, err)
                    }
                }
            }
        }
        return best.map { ($0.t, $0.place) }
    }
}

extension RouteBuilder {
    /// One trail from one point along it to another, stretch by stretch.
    func slice(_ id: String, from x: Double, to y: Double) -> [RoutePiece] {
        guard let ks = edgesByLine[id] else { return [] }
        let lo = min(x, y), hi = max(x, y)
        var out: [RoutePiece] = []
        for k in ks {
            let e = network.edges[k]
            guard e.a1 > lo + 0.5, e.a0 < hi - 0.5 else { continue }
            out.append(RoutePiece(line: id, from: max(e.a0, lo), to: min(e.a1, hi), edge: k))
        }
        return x <= y ? out : out.reversed().map { RoutePiece(line: $0.line, from: $0.to, to: $0.from, edge: $0.edge) }
    }

    /// The nearest point on one trail's line, if it passes within `within` metres.
    func snap(_ p: LonLat, onLine id: String, within: Double) -> NetPoint? {
        guard let pl = lines[id], let ks = edgesByLine[id] else { return nil }
        let pr = pl.project(p)
        guard pr.distanceFromLine <= within else { return nil }
        let k = ks.first { network.edges[$0].a0 <= pr.along + 0.01 && pr.along <= network.edges[$0].a1 + 0.01 } ?? ks[0]
        let e = network.edges[k]
        return NetPoint(edge: k, along: min(max(pr.along, e.a0), e.a1), point: pr.point)
    }
}

/// The strict check behind the "Matched" label: AllTrails' name, distance, climb and route type all agree with
/// our route, and the official line too where the trail has one. Anything else is "not verified".
public enum MatchCheck {
    /// What disagrees, in words; empty when everything agrees.
    public static func differences(_ page: AllTrailsPage, _ t: Trail, others: [Trail] = [], land: [LandArea] = [],
                                   near place: LonLat? = nil) -> [String] {
        var out: [String] = []
        // a combined loop that adds a trail the hike doesn't name is another hike ("Shut-Ins Trail" against our
        // Mudlick Hike Only to Shut-Ins Loop, in another park): never "Matched"
        if let a = addedTrail(page, t) { out.append("route (it adds \(a))") }
        // the place must agree: another of our trails with the hike's name, nearer where the hike was placed
        if let p = place, let o = nearerNamesake(page, t, others: others, place: p) { out.append("place (our \(o) is nearer)") }
        // never "Matched" onto tribal or closed land
        if let c = LandCheck.crossings(t.coords, land).first { out.append("land (it enters \(c.area.name))") }
        if let m = missingTrail(page, t, others: others) { out.append("route (it doesn't include \(m))") }
        let words = { (s: String) in Set(TrailMatcher.tokens(s).filter { !$0.allSatisfy(\.isNumber) }) }
        let sameName = TrailMatcher.nameScore(page.name, trail: t) >= 0.85
            || ([t.name] + (t.aka ?? [])).contains { words($0) == words(page.name) && !words($0).isEmpty }
        if !sameName { out.append("name") }
        if let L = page.lengthM { if abs(t.lengthM - L) / max(L, 1) > 0.10 { out.append("distance") } } else { out.append("distance unknown") }
        // "Matched" only within 25% and 500 ft of AllTrails' climb (100 ft allowed on a short, flat hike)
        if page.gainM != nil { if ClimbLimit.check(pageGainM: page.gainM, oursM: t.gainM) != .fits { out.append("climb") } } else { out.append("climb unknown") }
        if !TrailMatcher.sameType(page.routeType, t) { out.append("route type") }
        return out
    }
    public static func verified(_ page: AllTrailsPage, _ t: Trail, others: [Trail] = [], land: [LandArea] = [],
                                near place: LonLat? = nil) -> Bool {
        differences(page, t, others: others, land: land, near: place).isEmpty
    }

    private static let generic: Set<String> = ["trail", "trails", "loop", "connector", "spur", "section", "path", "route"]

    /// A part of our combined loop whose name shares no word with the hike's name.
    static func addedTrail(_ page: AllTrailsPage, _ t: Trail) -> String? {
        guard let parts = t.combo?.parts, !parts.isEmpty else { return nil }
        let pw = TrailMatcher.tokens(page.name)
        return parts.first { part in
            let w = TrailMatcher.tokens(part).filter { !generic.contains($0) && !$0.allSatisfy(\.isNumber) }
            return !w.isEmpty && !w.contains { a in pw.contains { TrailMatcher.near(a, $0) } }
        }
    }

    /// Another of our own trails (not a loop we made) with the hike's name, starting 5 km or more nearer where
    /// the hike was placed than ours does.
    static func nearerNamesake(_ page: AllTrailsPage, _ t: Trail, others: [Trail], place: LonLat) -> String? {
        let d = Geo.distance(place, t.start)
        return others.first { o in
            o.id != t.id && !o.isCombo && !o.isVia && !o.isCustom
                && Geo.distance(place, o.start) + 5_000 < d && TrailMatcher.nameScore(page.name, trail: o) >= 0.85
        }?.name
    }

    /// Another of our trails the page's name holds in full that our route doesn't: "Brins Mesa, Soldier Pass,
    /// Jordan Trail, and Cibola Pass Loop" against our loop without Jordan Trail. A trail number both names
    /// carry settles it.
    static func missingTrail(_ page: AllTrailsPage, _ t: Trail, others: [Trail]) -> String? {
        let num = { (w: String) in w.allSatisfy(\.isNumber) }
        let pn = Set(TrailMatcher.tokens(page.name).filter(num))
        if !pn.isDisjoint(with: TrailMatcher.tokens(t.name).filter(num)) { return nil }
        var ours = Set<String>()
        var names: [String] = [t.name]
        names += t.aka ?? []
        names += t.combo?.parts ?? []
        names += (t.landmarks ?? []).map { $0.name }
        if let v = t.viaTo { names.append(v) }
        for n in names { ours.formUnion(TrailMatcher.tokens(n)) }
        let rest = Set(TrailMatcher.tokens(page.name).filter { w in !num(w) && !ours.contains { TrailMatcher.near(w, $0) } })
        guard !rest.isEmpty else { return nil }
        return others.first { o in
            guard o.id != t.id, !o.isCombo, !o.isVia, !o.isCustom, Geo.distance(o.start, t.start) < 15_000 else { return false }
            let ow = Set(TrailMatcher.tokens(o.name).filter { !num($0) })
            return !ow.isEmpty && TrailMatcher.common(ow, rest) == ow.count
        }?.name
    }

    /// The note on the card.
    public static func note(_ page: AllTrailsPage, _ t: Trail, how: String, others: [Trail] = [], land: [LandArea] = [],
                            near place: LonLat? = nil) -> String {
        let d = differences(page, t, others: others, land: land, near: place)
        if d.isEmpty {
            let off = t.official?.source.map { $0 == "nps" ? " and the Park Service's line" : " and the Forest Service's line" } ?? ""
            return "Matched: AllTrails' \(page.name) agrees with our route on name, distance, climb and route type\(off). "
                + ProbableRoute.compare(page, t)
        }
        return "Not verified: \(how), but the \(d.joined(separator: ", ")) \(d.count == 1 ? "differs" : "differ"). "
            + ProbableRoute.compare(page, t) + " Use GPX puts AllTrails' exact route on this card."
    }
}


/// The park a trail page prints under the trail's name ("Banff National Park", "Parc national de la Vanoise").
public enum ParkName {
    static let kinds = #"(?:National Park(?: and Preserve)?|National Forest|National Recreation Area|National Monument|National Seashore|"#
        + #"National Lakeshore|National Wildlife Refuge|National Grassland|State Park|State Forest|State Natural Area|Provincial Park|"#
        + #"Regional Park|County Park|Metro Park|Nature Preserve|Nature Reserve|Natural Area|Conservation Area|Recreation Area|"#
        + #"Wilderness(?: Area)?|Forest Preserve|Preserve|Reserve|Park)"#
    /// In the first lines after the name: a line that is a park's name, or "… • Banff National Park" at a line's end.
    public static func read(_ text: String, after name: String) -> String? {
        guard let r = text.range(of: name) else { return nil }
        // the trail's path at the top of the page: "Canada / Alberta / Banff National Park / Lake Louise Lakeshore"
        let before = String(text[..<r.lowerBound].suffix(200))
        let crumbs = before.components(separatedBy: CharacterSet(charactersIn: "/›>\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let last = crumbs.last, let p = parkName(last, own: Set(TrailMatcher.tokens(name))) { return p }
        let block = String(text[r.upperBound...].prefix(400))
        let lines = block.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(6)
        let own = Set(TrailMatcher.tokens(name))
        for line in lines {
            for piece in line.components(separatedBy: CharacterSet(charactersIn: "•·|")).map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if let p = parkName(piece, own: own) { return p }
            }
        }
        return nil
    }

    static func parkName(_ piece: String, own: Set<String>) -> String? {
        guard piece.count <= 70, !piece.isEmpty else { return nil }
        let english = piece.range(of: #"^[A-Z][A-Za-z0-9'’.\- ]*\b"# + kinds + #"$"#, options: .regularExpression) != nil
        let other = piece.range(of: #"^(Parc national|Parc naturel|Parque Nacional|Parque Natural|Parco Nazionale|Nationalpark|Naturpark|Réserve naturelle|Reserva Natural)\b.{2,50}$"#,
                                options: [.regularExpression, .caseInsensitive]) != nil
            || piece.range(of: #"^[A-ZÀ-Ý][\p{L}'’.\- ]{1,40}(Nationalpark|nationalpark)$"#, options: .regularExpression) != nil
        guard english || other else { return nil }
        // not the trail's own name ("Lake Louise Lakeshore" is no park)
        if Set(TrailMatcher.tokens(piece)).isSubset(of: own) { return nil }
        return piece
    }
}

/// Where a park lies, once found: its box, with a margin for trailheads just outside. Used to keep the hike's candidate
/// places inside the park the page names (0.7.7).
public struct ParkArea: Sendable, Equatable {
    public var name: String
    public var bbox: [Double]       // lon, lat, lon, lat
    public var by: String
    public static let marginM = 5_000.0
    public init(name: String, bbox: [Double], by: String) { self.name = name; self.bbox = bbox; self.by = by }
    public func contains(_ p: LonLat) -> Bool {
        guard bbox.count == 4 else { return true }
        let dLat = Self.marginM / 110_540, dLon = Self.marginM / (111_320 * max(0.2, cos(p.lat * .pi / 180)))
        return p.lon >= bbox[0] - dLon && p.lon <= bbox[2] + dLon && p.lat >= bbox[1] - dLat && p.lat <= bbox[3] + dLat
    }
    /// The candidates inside the park when any is; all of them otherwise (behave as before).
    public func keep(_ ps: [LonLat]) -> [LonLat] {
        let inside = ps.filter(contains)
        return inside.isEmpty ? ps : inside
    }
    /// A park's box from a centre and a radius (Apple's search gives a circle for a park).
    public static func box(_ c: LonLat, radiusM r: Double) -> [Double] {
        let dLat = r / 110_540, dLon = r / (111_320 * max(0.2, cos(c.lat * .pi / 180)))
        return [c.lon - dLon, c.lat - dLat, c.lon + dLon, c.lat + dLat]
    }
}
