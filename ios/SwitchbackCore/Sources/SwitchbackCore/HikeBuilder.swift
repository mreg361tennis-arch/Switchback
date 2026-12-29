import Foundation

/// A hiking route relation from OpenStreetMap, kept whole by the data build: its name, its member trails in
/// order, its ends, and its line when it's hike-sized.
public struct OsmRoute: Codable, Hashable, Sendable {
    public var id: String
    public var name: String?
    public var ref: String?
    public var aka: [String]?
    public var from: String?
    public var to: String?
    public var via: String?
    public var roundtrip: String?
    public var network: String?
    public var members: [String]?
    public var lengthM: Double
    public var gapM: Double?
    public var start: LonLat
    public var end: LonLat
    public var line: [LonLat]?

    public init(id: String, name: String?, members: [String]? = nil, lengthM: Double, start: LonLat, end: LonLat, line: [LonLat]?) {
        self.id = id; self.name = name; self.members = members; self.lengthM = lengthM
        self.start = start; self.end = end; self.line = line
    }
    public var names: [String] { ([name] + (aka ?? []).map { Optional($0) }).compactMap { $0 }.filter { !$0.isEmpty } }
}

/// Builds a hike for a page's name from our own trail network when no card of ours fits: from a real trailhead,
/// along the trails, routes and places the name gives, to the page's distance. "Built to match", never "Matched".
public enum HikeBuilder {
    public struct Built: Sendable {
        public var trail: Trail
        /// whole name accounted for, 70%+ on named trails, distance within 7%, climb 70-125%
        public var fits: Bool
        public var score: Double
        public var coverage: Double
        public var namedShare: Double
        /// misses the start, end or turnaround the title names ("from X", "to Y", "via X Trailhead")
        public var missesNamedPart = false
        /// a loop through two or more named trails whose start nobody names (not the title, not the web's checked start):
        /// any loop built for it is a best guess, and a choice of several is a choice of best guesses
        public var loopStartUnknown = false
        /// no trailhead, car park or road end of ours at its start (and, for a loop, none on it or a short link away):
        /// never offered, not even as a best guess; the card has AllTrails' figures only
        public var noReachableStart = false
        /// one named trail of ours walked end to end (90-110% of its length), every name on it: shown as a labeled best
        /// guess even when its start is near no road of ours (Shaw Peak #251), with a note saying so
        public var endToEnd = false
        /// words of the title not on or by the walk, and a start or end the title names that it misses
        public var missingNames: [String] = []
        public var missedRole: String?
    }

    /// 0.7.5 reachable start (Dec 28, chosen by test on the 188 older-set hikes: 150 m and 300 m gave the same routes):
    /// a built walk starts within this distance of a trailhead, a car park or a road end of ours, or the web's checked start
    public static let reachableM = 150.0
    /// how far a loop with no such point on it may be joined to one (out and back on the same link)
    public static let reachLinkM = 400.0

    /// What a loop with no known start gets. Sharon's call, one line: .bestGuess draws it labeled as our best guess
    /// (and offers several as best guesses); .figuresOnly gives AllTrails' figures and no route.
    public enum LoopsWithoutStart: Sendable { case bestGuess, figuresOnly }
    public static let loopsWithoutStart: LoopsWithoutStart = .bestGuess

    /// 0.7.5: a built walk that doesn't fit is drawn as a best guess only when it is the named hike in the named place:
    /// every name the title gives is on or by the walk, it misses no start or end the title names, and it starts within
    /// 10 km of where the hike was placed. Otherwise the card has AllTrails' figures only. (Chosen by test on our older
    /// sets: it drops every best guess built in another place, among them Camelback, Sabino, Massai Point and Bridle Path.)
    /// Also (by test, Dec 28): at least 30% of it on the trails the name gives (Sabino Walkway 24%, Prospector's View 15%
    /// were other walks), and, for a page climb of 300 ft or more, a climb within 40% of the page's (Mesquite Canyon read
    /// 109 ft against 702).
    public static func bestGuess(_ built: [Built], near: LonLat, pageGainFeet: Double? = nil, pageLengthM: Double? = nil) -> Built? {
        let whole = built.first { b in
            // (a name that is only a place, "Coconino Overlook", has no trail to be on: share 0 is allowed there)
            guard !b.fits, !b.noReachableStart || b.endToEnd, b.coverage >= 0.99, !b.missesNamedPart, b.namedShare >= 0.3 || b.namedShare == 0,
                  !(b.loopStartUnknown && loopsWithoutStart == .figuresOnly),
                  Geo.distance(b.trail.start, near) <= 10_000 else { return false }
            if let g = pageGainFeet, g >= 300, abs(b.trail.gainM * 3.28084 - g) > 0.4 * g { return false }
            return true
        }
        if var w = whole {
            if w.noReachableStart { w.trail.matchNote = (w.trail.matchNote ?? "") + " Its start isn't near a road on our map." }
            return w
        }
        // a walk missing part of its name, close on everything else (Dec 28, chosen by test on the 188 older-set hikes and
        // the 95 known loops: 3% and 10% gave three right walks, Hermit's Rest to Santa Maria Spring, Grandview Point to
        // Horseshoe Mesa, Hieroglyphic Trail to Petroglyphs; 5% and 15% added Flatiron from the wrong trailhead):
        // a labeled best guess, never a match, and the card says which part wasn't found
        guard let L = pageLengthM, L > 0 else { return nil }
        let part = built.first { b in
            guard !b.fits, !b.noReachableStart, b.coverage >= partialMinNames, b.namedShare >= partialMinShare,
                  !b.missingNames.isEmpty || b.missedRole != nil,
                  !(b.loopStartUnknown && loopsWithoutStart == .figuresOnly),
                  abs(b.trail.lengthM - L) / L <= partialLength, Geo.distance(b.trail.start, near) <= partialStartM else { return false }
            let ours = b.trail.gainM * 3.28084
            if let g = pageGainFeet { return g >= 300 ? abs(ours - g) <= partialClimb * g : abs(ours - g) <= 50 }
            return true
        }
        guard var p = part else { return nil }
        var miss: [String] = []
        if !p.missingNames.isEmpty { miss.append("“" + p.missingNames.joined(separator: " ") + "” isn't on this walk.") }
        if let r = p.missedRole { miss.append(r) }
        p.trail.matchNote = (p.trail.matchNote ?? "") + " Part of the name wasn't found: " + miss.joined(separator: " ")
        return p
    }
    static let partialLength = 0.03, partialClimb = 0.10, partialStartM = 500.0, partialMinNames = 0.5, partialMinShare = 0.9

    /// 0.7.5 (Dec 28): other titles to build from when the page's own title gives no fitting walk and no best guess, taken
    /// from the page's text (her rule: a matching hint only, read on her tap, never shown, kept or sent anywhere). Only
    /// names that are trails or trailheads of ours near the hike count, so a view or another way in the text names
    /// can't add a trail we don't have. First an "also known as" name ("Two Bit Peak" is "Dixie Peak"), then the trails
    /// the text names with the trailhead it names. A walk built from these is only ever a labeled best guess.
    public static func descriptionTitles(_ text: String, page: AllTrailsPage, here: LonLat, builder b: RouteBuilder,
                                         places: [Place], area: Double = 25_000) -> [String] {
        func norm(_ x: String) -> String {
            x.lowercased().replacingOccurrences(of: "&", with: " and ")
                .replacingOccurrences(of: #"#\s*\d+[a-z]?|\b(no\.?\s*\d+|trail|trails|trailhead|th)\b"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"[^a-z0-9' ]"#, with: " ", options: .regularExpression)
                .split(separator: " ").joined(separator: " ")
        }
        let body = " " + norm(text) + " "
        // a name of two words or more, or one long word: a trail called "Canyon Trail" isn't named by every "canyon"
        func inText(_ name: String) -> Bool {
            let n = norm(name)
            return (n.contains(" ") ? n.count >= 5 : n.count >= 8) && body.contains(" " + n + " ")
        }
        let ours = b.trailInfo.values.filter { Geo.distance($0.start, here) <= area }.sorted { $0.id < $1.id }
        var out: [String] = []
        // "also known as X", "aka X": X must be a trail of ours here
        if let re = try? NSRegularExpression(pattern: #"(?i)\b(?:also known as|a\.?k\.?a\.?)\s+(?:the\s+)?([A-Z][A-Za-z' ]{2,40}?)(?=\s*[,.;)\n]|\s+(?:and|or|is|in|on)\b|$)"#) {
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let r = Range(m.range(at: 1), in: text) else { continue }
                let x = String(text[r]).trimmingCharacters(in: .whitespaces)
                let pw = pageWords(x)
                guard ours.contains(where: { accounts($0.name, in: pw) != nil }) else { continue }
                let t = page.name.range(of: #"(?i)\btrail\s*$"#, options: .regularExpression) != nil && !x.lowercased().hasSuffix("trail") ? x + " Trail" : x
                if !out.contains(t) { out.append(t) }
            }
        }
        // the trails of ours the text names, in the order it names them, from the trailhead of ours it names
        var named: [(at: String.Index, name: String)] = []
        for t in ours where inText(t.name) {
            let n = " " + norm(t.name) + " "
            if let r = body.range(of: n), !named.contains(where: { norm($0.name) == norm(t.name) }) { named.append((r.lowerBound, t.name)) }
        }
        let th = places.filter { $0.kind == "trailhead" && Geo.distance($0.coord, here) <= area }
            .sorted { $0.name < $1.name }.first { $0.name.split(separator: ";").contains { inText(String($0)) } }
        if !named.isEmpty {
            let names = named.sorted { $0.at < $1.at }.map { $0.name.replacingOccurrences(of: #"(?i)\s*#\s*\d+[a-z]?"#, with: "", options: .regularExpression) }
            let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
            let loop = page.routeType == "Loop" && !list.lowercased().hasSuffix("loop") ? " Loop" : ""
            let from = th.map { " from " + String($0.name.split(separator: ";").first { inText(String($0)) } ?? "") } ?? ""
            let t = list + loop + from
            if !out.contains(t), t.lowercased() != page.name.lowercased() { out.append(t) }
        }
        return out
    }

    /// A walk built from the titles the page's text gives (descriptionTitles), as a labeled best guess, never a match.
    public static func fromDescription(_ text: String, page: AllTrailsPage, at here: LonLat, places: [Place], builder b: RouteBuilder,
                                       land: [LandArea] = [], id: String) -> Built? {
        for alt in descriptionTitles(text, page: page, here: here, builder: b, places: places) {
            var ap = page; ap.name = alt
            let built = build(ap, at: here, places: places, builder: b, land: land, id: id).filter { !ProbableRoute.loopBroken(page, $0.trail) }
            guard var g = built.first(where: { $0.fits && !$0.noReachableStart })
                    ?? bestGuess(built, near: here, pageGainFeet: page.gainFeet, pageLengthM: page.lengthM) else { continue }
            g.fits = false
            g.trail.name = page.name
            g.trail.matchNote = "Built to match, not verified: built from \(alt) on our map, trails AllTrails' page for \(page.name) names. "
                + "Not AllTrails' own line. " + ProbableRoute.compare(page, g.trail)
            return g
        }
        return nil
    }

    /// Land words a trail's name can carry that a page's often leaves out ("Romero Canyon Trail" for "Romero Trail").
    static let landWords: Set<String> = ["canyon", "creek", "wash", "gulch", "draw", "hollow", "fork", "ridge"]
    /// Words that only say which part of a trail ("Lower Rhyolite Canyon Trail" for "Rhyolite Canyon Trail").
    static let partWords: Set<String> = ["upper", "lower", "middle"]   // not north or south: "North Mountain" is a name
    /// Words that only describe a hike ("Short Loop", "Extended", "Outer"): a route isn't blocked for them, and the
    /// card says the page's word wasn't checked (0.7.5 name rule; 15 of the 129 titles with no route on Dec 26).
    static let describing: Set<String> = ["short", "extended", "outer", "upper", "view", "summit", "nature", "inner",
                                          "long", "full", "mini", "easy", "scenic", "hike", "walk"]
    /// How far an inferred start (car park, road end) may be from a trail the name gives (the build snaps car parks
    /// within 150 m of a trail; 50 and 100 m were measured against it, Dec 27 2026).
    public static var inferredStartM = 150.0
    /// A title's parts by role: "Paradise Trail via Gateway Trailhead" -> start Gateway; "Blackett's Ridge Trail from
    /// Bear Canyon" -> start Bear Canyon; "South Kaibab Trail to Skeleton Point" -> start South Kaibab Trail, end Skeleton
    /// Point; a loop's "Grotpeter to White Connector 2 Loop" only lists trails. Text before a colon is a label.
    /// How much shorter than the page a built route may be and still fit (longer: 7%).
    public static let shortRoom = 0.07

    public static func titleRoles(_ name: String, loop: Bool) -> (start: String?, end: String?) {
        var t = name
        if let c = t.firstIndex(of: ":") { t = String(t[t.index(after: c)...]) }
        func grab(_ pat: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pat),
                  let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: t).map { String(t[$0]) } }
        }
        func strip(_ x: String) -> String {
            x.trimmingCharacters(in: CharacterSet(charactersIn: " .,:-"))
                .replacingOccurrences(of: #"(?i)\s+(trail ?head|th|parking( area| lot)?)$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        var start = grab(#"(?i)\bvia\s+(?:the\s+)?(.+?)\s+trail ?head\b"#)?.first
        var end: String?
        if start == nil, let f = grab(#"(?i)\bfrom\s+(?:the\s+)?(.+?)(?=\s+(?:to|via)\b|$)"#)?.first { start = strip(f) }
        let loopish = loop || t.range(of: #"(?i)\bloop\b"#, options: .regularExpression) != nil
        if !loopish, let g = grab(#"(?i)^(.+?)\s+to\s+(.+?)(?=\s+(?:via|from)\b|$)"#), g.count == 2 {
            if start == nil, g[0].range(of: #"(?i)\bfrom\b"#, options: .regularExpression) == nil { start = strip(g[0]) }
            end = strip(g[1])
        }
        return (start.flatMap { $0.isEmpty ? nil : $0 }, end.flatMap { $0.isEmpty ? nil : $0 })
    }

    static let roleGeneric: Set<String> = ["trail", "trails", "tr", "trailhead", "th", "the"]
    /// A role's name matches a name of ours (each ";" part of a place's names counts): all its words, or its words run
    /// together ("Tip Off" for "The Tipoff").
    public static func roleMatch(_ x: String, _ name: String) -> Bool {
        let xs = TrailMatcher.tokens(x).filter { !roleGeneric.contains($0) }
        guard !xs.isEmpty else { return false }
        let joined = xs.joined()
        return name.split(separator: ";").contains { part in
            let ps = TrailMatcher.tokens(String(part)).filter { !roleGeneric.contains($0) }
            return Set(xs).isSubset(of: Set(ps)) || (joined.count >= 5 && ps.joined().contains(joined))
        }
    }

    static let numberWords = ["1": "one", "2": "two", "3": "three", "4": "four", "5": "five", "6": "six", "7": "seven",
                              "8": "eight", "9": "nine", "10": "ten"]

    /// Page words, plus each pair of neighbours joined ("Tea Cup" also as "teacup").
    static func pageWords(_ name: String) -> Set<String> {
        let w = TrailMatcher.tokens(name).filter { !$0.allSatisfy(\.isNumber) }
        var s = Set(w)
        for i in w.indices.dropLast() { s.insert(w[i] + w[i + 1]) }
        // "1.5 Mile Resthouse" for "Mile-and-a-Half Resthouse", "3-Mile" for "Three Mile"
        if name.range(of: #"(^|\D)(1\.5|1 1/2|1½|\.5)\b"#, options: .regularExpression) != nil { s.formUnion(["one", "half"]) }
        if let re = try? NSRegularExpression(pattern: #"(?<![\d.])(\d{1,2})(?![\d.])"#) {
            for m in re.matches(in: name, range: NSRange(name.startIndex..., in: name)) {
                if let r = Range(m.range(at: 1), in: name), let word = numberWords[String(name[r])] { s.insert(word) }
            }
        }
        return s
    }

    /// The words of a name, when all are in the page's (a land word may be missing): what it accounts for.
    static func accounts(_ name: String, in page: Set<String>) -> Set<String>? {
        let w = TrailMatcher.tokens(name).filter { !$0.allSatisfy(\.isNumber) }
        guard !w.isEmpty else { return nil }
        // a number in the name has to be the page's too: "3 Mile Resthouse" is not "1.5 Mile Resthouse"
        // (a trail number, "#8" or "No. 8", isn't such a number)
        let bare = name.replacingOccurrences(of: #"#\s*\d+|\b[Nn]o\.?\s*\d+"#, with: "", options: .regularExpression)
        guard pageWords(bare).intersection(Set(numberWords.values).union(["half"])).isSubset(of: page) else { return nil }
        let joined = w.joined()
        if page.contains(joined), joined.count >= 5 { return [joined] }
        let ws = Set(w), hit = TrailMatcher.common(ws, page)
        if hit == ws.count { return ws }
        // one word missing, a land word or a part word: the same trail ("Romero Canyon Trail", "Lower Rhyolite Canyon Trail")
        let rest = ws.subtracting(landWords).subtracting(partWords)
        if hit >= ws.count - 1, rest.count < ws.count, !rest.isEmpty, TrailMatcher.common(rest, page) == rest.count,
           rest.joined().count >= 5 { return rest }
        return nil
    }

    /// How many of the page's words a set of words accounts for (joined pairs count as both words).
    static func covered(_ got: Set<String>, page: [String]) -> Int {
        var n = 0, prev = false
        for (i, w) in page.enumerated() {
            if got.contains(where: { TrailMatcher.near($0, w) }) { n += 1; prev = true; continue }
            // "Peralta Canyon Trail" for our "Peralta Trail": a land word after a word we have
            if landWords.contains(w) && prev { n += 1; continue }
            prev = false
            let pair = (i > 0 ? [page[i - 1] + w] : []) + (i + 1 < page.count ? [w + page[i + 1]] : [])
            if pair.contains(where: got.contains) { n += 1; prev = true }
        }
        return n
    }

    /// Hikes built on two networks (the data's own, and one cut at named places) as one list: the same hike
    /// (start within 100 m, length within 3%) once, the fitting copy kept.
    public static func merge(_ a: [Built], _ b: [Built]) -> [Built] {
        var out = a
        for o in b {
            let same = out.indices.filter { i in Geo.distance(out[i].trail.start, o.trail.start) <= 100
                && abs(out[i].trail.lengthM - o.trail.lengthM) <= 0.03 * out[i].trail.lengthM }
            if !same.isEmpty, !o.fits || same.contains(where: { out[$0].fits }) { continue }
            for i in same.reversed() { out.remove(at: i) }
            out.append(o)
        }
        return out.sorted { $0.score > $1.score }
    }

    public static func build(_ page: AllTrailsPage, at here: LonLat, places: [Place], builder b: RouteBuilder,
                             routes: [OsmRoute] = [], land: [LandArea] = [], id: String, timeLimit: TimeInterval = 3,
                             web: LookupNames? = nil) -> [Built] {
        guard let L = page.lengthM, L > 200 else { return [] }
        let oneWay = page.routeType == "Point to point"
        let t0 = Date()
        let routes = routes.isEmpty ? b.routes : routes
        let loop = page.routeType == "Loop"
        let G = (page.gainFeet ?? 0) / 3.28084
        // text before a colon is a label ("Rim-to-Rim: North Kaibab to Bright Angel Trails"), not a place on the walk
        let titleText = page.name.firstIndex(of: ":").map { String(page.name[page.name.index(after: $0)...]).trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 } ?? page.name
        let pw = pageWords(page.name)   // trails named in the label still count as named; the label isn't required on the walk
        let order0 = TrailMatcher.tokens(titleText).filter { !$0.allSatisfy(\.isNumber) }
        guard !order0.isEmpty else { return [] }
        let area = 40_000.0
        let net = b.network
        // never walk into tribal or closed land: a route that would ends at its boundary instead
        let nearLand = land.filter { a in a.rings.first?.contains { Geo.distance($0, here) <= area + 20_000 } ?? false }
        let blocked: Set<Int> = nearLand.isEmpty ? [] : Set(net.nodes.indices.filter { i in
            Geo.distance(net.nodes[i], here) <= area + 5_000 && nearLand.contains { $0.contains(net.nodes[i]) } })

        // named trails: their words, kept only when no other named trail's words hold them
        var named: [String: Set<String>] = [:], partial = Set<String>()
        for (lid, t) in b.trailInfo.sorted(by: { $0.key < $1.key }) where Geo.distance(t.start, here) <= area {
            for n in [t.name] + (t.aka ?? []) {
                if let w = accounts(n, in: pw), w.count > (named[lid]?.count ?? 0) { named[lid] = w }
            }
        }
        let sets = Array(named.values)
        // a trail whose words sit inside another's is left out ("Mesa Trail" beside "Brins Mesa Trail"), unless the
        // other only adds land words: the same trail by another name ("Romero Trail", "Romero Canyon Trail")
        named = named.filter { _, w in !sets.contains { w.isStrictSubset(of: $0) && !$0.subtracting(w).isSubset(of: landWords) } }
        // 0.7.5 name rule: part of a trail's name counts when only ONE trail near the hike has it ("Crosscut" for
        // "Jacob's Crosscut Trail"); two trails with that word = no route from it (she picks among the cards)
        let have = named.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for w in Set(order0) where w.count >= 5 && !have.contains(w) && !describing.contains(w) && !landWords.contains(w)
            && !partWords.contains(w) && !["trail", "trails", "trailhead", "loop", "north", "south", "east", "west", "mountain",
                                           "point", "peak", "spring", "springs", "falls", "lake"].contains(w) {
            var lids: [String] = [], names = Set<String>()
            for (lid, t) in b.trailInfo.sorted(by: { $0.key < $1.key }) where Geo.distance(t.start, here) <= area {
                if ([t.name] + (t.aka ?? [])).contains(where: { TrailMatcher.tokens($0).contains(w) }) {
                    lids.append(lid); names.insert(TrailMatcher.tokens(t.name).joined(separator: " "))
                }
            }
            if names.count == 1 { for lid in lids { named[lid, default: []].insert(w) }; partial.insert(w); continue }
            // Dec 29: a word whose trails read "<word> Trail ..." names that family ("Zombie" for Zombie Trail East and
            // Zombie Trail West, "Al Foster and Zombie Short Loop"): the walk has to use one of them
            let fam = lids.filter { b.trailInfo[$0]!.name.lowercased().split(separator: " ").prefix(2).map(String.init) == [w, "trail"] }
            if Set(fam.map { b.trailInfo[$0]!.name.lowercased() }).count >= 2 {
                for lid in fam { named[lid, default: []].insert(w) }; partial.insert(w)
            }
        }
        // drawn pieces of a named trail that its walking line leaves out (branches, parts past a gap) count as that trail
        if let cn = net.connectorNames {
            var byName: [String: Set<String>] = [:]
            for (lid, w) in named { if let n = b.trailInfo[lid]?.name { byName[n] = w } }
            for (i, n) in cn.enumerated() where !n.isEmpty && n != "road" { if let w = byName[n] { named["c\(i)"] = w } }
        }
        // routes the name gives: their stretches count as named, their members too
        var relEdges: [Int: Set<String>] = [:], relName: [Int: String] = [:]
        for r in routes where Geo.distance(r.start, here) <= area || Geo.distance(r.end, here) <= area {
            guard let w = r.names.compactMap({ accounts($0, in: pw) }).max(by: { $0.count < $1.count }) else { continue }
            if let line = r.line, line.count > 1 {
                let pl = Polyline(line)
                for (k, e) in net.edges.enumerated() {
                    let a = net.nodes[e.n0], c = net.nodes[e.n1]
                    guard Geo.distance(a, r.start) < r.lengthM + 500 || Geo.distance(c, r.start) < r.lengthM + 500 else { continue }
                    if pl.project(a).distanceFromLine < 20, pl.project(c).distanceFromLine < 20 {
                        relEdges[k, default: []].formUnion(w); relName[k] = r.name ?? r.ref
                    }
                }
            }
            // members are matched by their line only: a member's name can be a whole other trail that shares a stretch
        }
        // places the name gives (not trailheads)
        let goals: [(Place, Set<String>)] = places.compactMap { p in
            // a canyon's or creek's point is its mouth or head, never where a hike is sure to turn or end
            guard !["trailhead", "canyon", "creek"].contains(p.kind), !p.name.lowercased().contains("trailhead"),
                  Geo.distance(p.coord, here) <= area, !nearLand.contains(where: { $0.contains(p.coord) }) else { return nil }
            // the place's own name or a USGS variant ("Indian Garden")
            guard let w = p.names.compactMap({ accounts($0, in: pw) }).max(by: { $0.count < $1.count }), w.joined().count >= 5 else { return nil }
            return (p, w)
        }
        // describing words no trail, route or place of ours accounts for don't count against coverage
        let accounted = named.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            .union(goals.flatMap(\.1)).union(relEdges.values.flatMap { $0 })
        let unchecked = order0.filter { describing.contains($0) && !accounted.contains($0) }
        let order = order0.count > unchecked.count ? order0.filter { !unchecked.contains($0) } : order0
        /// A place passed on the way counts for its name only if it's a point (a viewpoint, a spring, a rest stop)
        /// within 200 m.
        func passes(_ p: Place, _ nodes: some Sequence<Int>) -> Bool {
            guard !["canyon", "creek", "tank", "lake"].contains(p.kind) else { return false }
            return nodes.contains { Geo.distance(net.nodes[$0], p.coord) <= 200 }
        }
        /// How near a route has to come to a place it turns around or ends at.
        func reach(_ p: Place) -> Double {
            switch p.kind {
            case "peak", "rock", "arch", "cave": return 400
            case "canyon", "creek": return 500
            default: return 200
            }
        }
        guard !named.isEmpty || !relEdges.isEmpty || !goals.isEmpty else { return [] }

        var targets: [LonLat] = goals.map { $0.0.coord }
        for (k, e) in net.edges.enumerated() where named[e.line] != nil || relEdges[k] != nil { targets.append(net.nodes[e.n0]) }
        // trailheads, with or without a car park of their own (South Kaibab's has none; directions go to the nearest)
        let near = min(L / 2, 6000)
        var starts: [(node: Int, name: String, d: Double)] = []
        for p in places where p.kind == "trailhead" && Geo.distance(p.coord, here) <= area {
            guard let sp = b.snap(p.coord, within: 150) else { continue }
            let e = net.edges[sp.edge]
            let n = abs(sp.along - e.a0) <= abs(sp.along - e.a1) ? e.n0 : e.n1
            let d = targets.prefix(2000).map { Geo.distance($0, net.nodes[n]) }.min() ?? .infinity
            if d <= near, !starts.contains(where: { $0.node == n }) { starts.append((n, p.name, d)) }
        }
        // and the car park of each trail the name gives (some trailheads have no road of their own)
        for lid in named.keys.sorted() {
            guard let pk = b.trailInfo[lid]?.parking, let sp = b.snap(pk.coord, within: 300) else { continue }
            let e = net.edges[sp.edge]
            let n = abs(sp.along - e.a0) <= abs(sp.along - e.a1) ? e.n0 : e.n1
            guard !starts.contains(where: { $0.node == n }) else { continue }
            let d = targets.prefix(2000).map { Geo.distance($0, net.nodes[n]) }.min() ?? .infinity
            if d <= near { starts.append((n, pk.name.isEmpty ? "the \(b.trailInfo[lid]!.name) car park" : pk.name, d)) }
        }
        starts.sort { $0.d != $1.d ? $0.d < $1.d : $0.node < $1.node }
        starts.removeAll { blocked.contains($0.node) }
        starts = Array(starts.prefix(30))
        // a start the title names (the hiked trail's own trailhead): of two copies of a walk from starts within 300 m that
        // both fit, it wins (South Kaibab Trailhead, not a mislabeled one 285 m off)
        func ownName(_ nm: String) -> Bool {
            if let w = web?.trailhead, nm.split(separator: ";").contains(where: { TrailMatcher.nameScore(w, String($0)) >= 0.6 }) { return true }
            return nm.split(separator: ";").contains { part in
                let bare = String(part).replacingOccurrences(of: #"(?i)\b(trail ?head|th|parking( area| lot)?|lot)\b"#, with: "", options: .regularExpression)
                return (accounts(bare, in: pw)?.joined().count ?? 0) >= 5
            }
        }
        // a named trail with no trailhead or car park of ours (Shaw Peak #251): its own start, tried after the real ones
        for lid in named.keys.sorted() {
            guard let t = b.trailInfo[lid], Geo.distance(t.start, here) <= area,
                  !starts.contains(where: { Geo.distance(net.nodes[$0.node], t.start) <= 1500 }),
                  let sp = b.snap(t.start, within: 100) else { continue }
            let e = net.edges[sp.edge]
            let n = abs(sp.along - e.a0) <= abs(sp.along - e.a1) ? e.n0 : e.n1
            if !blocked.contains(n), !starts.contains(where: { $0.node == n }) { starts.append((n, "the \(t.name) start", 1e6)) }
        }
        // a start the web gave, checked and moved to our own car park or road end (WebStartCheck)
        if let ws = web?.start, let sp = b.snap(ws, within: 150) {
            let e = net.edges[sp.edge]
            let n = abs(sp.along - e.a0) <= abs(sp.along - e.a1) ? e.n0 : e.n1
            if !blocked.contains(n), !starts.contains(where: { $0.node == n }) { starts.append((n, web?.trailhead ?? "the trailhead the web names", 0)) }
        }
        // 0.7.5 inferred starts: a public car park by a trail the name gives, or where that trail meets a public road,
        // when no trailhead of ours marks it; tried after the real trailheads, after a trail's bare start is set (so it never hides that one)
        var inferredNames = Set<String>()
        if let inferred = net.starts, !named.isEmpty {
            let lines = named.keys.sorted().compactMap { lid in b.trailInfo[lid].map { (t: $0, pl: Polyline($0.coords)) } }
            var extra: [(node: Int, name: String, d: Double)] = []
            for s in inferred where s.node < net.nodes.count && !blocked.contains(s.node) && !starts.contains(where: { $0.node == s.node }) {
                let at = net.nodes[s.node]
                guard Geo.distance(at, here) <= area,
                      let by = lines.first(where: { $0.pl.project(at).distanceFromLine <= inferredStartM }) else { continue }
                // a mapped trailhead within 150 m already stands for it
                if starts.contains(where: { Geo.distance(net.nodes[$0.node], at) <= 150 }) { continue }
                let d = targets.prefix(2000).map { Geo.distance($0, at) }.min() ?? .infinity
                guard d <= near else { continue }
                let nm = !s.name.isEmpty ? s.name : s.kind == "parking" ? "the car park by \(by.t.name)" : "the road end of \(by.t.name)"
                extra.append((s.node, nm, d))
            }
            // the 12 kept are the ones nearest the hike's place: a long named trail has road ends along all of it
            let toHere = Dictionary(uniqueKeysWithValues: extra.map { ($0.node, Geo.distance(net.nodes[$0.node], here)) })
            extra.sort { toHere[$0.node]! != toHere[$1.node]! ? toHere[$0.node]! < toHere[$1.node]! : $0.node < $1.node }
            starts += extra.prefix(12)
            inferredNames.formUnion(extra.prefix(12).map(\.name))
        }

        // named trails with a trailhead or car park of their own: a hike on them starts on one of the named trails
        let thPts = places.filter { $0.kind == "trailhead" }.map(\.coord)
        let ownTH = named.keys.contains { lid in
            guard let t = b.trailInfo[lid] else { return false }
            let ends = [t.start] + (t.coords.last.map { [$0] } ?? [])
            return t.parking != nil || thPts.contains { q in ends.contains { Geo.distance(q, $0) <= 300 } }
        }
        let namedLines = named.keys.compactMap { b.trailInfo[$0].map { Polyline($0.coords) } }
        func startOK(_ at: LonLat, _ name: String) -> Bool {
            guard ownTH else { return true }
            let bare = name.replacingOccurrences(of: #"(?i)\b(trail ?head|parking|car park|lot|the|start)\b"#, with: " ", options: .regularExpression)
            if accounts(bare, in: pw) != nil { return true }   // "Bear Canyon Trailhead" for "... from Bear Canyon"
            return namedLines.contains { $0.project(at).distanceFromLine <= 400 }
        }

        struct Cand { var start: String; var edges: [(k: Int, fwd: Bool)]; var turn: Int?; var cheap: Double; var oneWay = false; var walk = false; var role = false }
        // where a one-way hike can end: any trailhead with a road or car park, or a named trail's car park
        var ends = Set(starts.map(\.node))
        if oneWay {
            for p in places where p.kind == "trailhead" && Geo.distance(p.coord, here) <= area {
                guard let sp = b.snap(p.coord, within: 150) else { continue }
                let e = net.edges[sp.edge]
                ends.insert(abs(sp.along - e.a0) <= abs(sp.along - e.a1) ? e.n0 : e.n1)
            }
            for lid in named.keys.sorted() {
                guard let pk = b.trailInfo[lid]?.parking, let sp = b.snap(pk.coord, within: 300) else { continue }
                let e = net.edges[sp.edge]
                ends.insert(abs(sp.along - e.a0) <= abs(sp.along - e.a1) ? e.n0 : e.n1)
            }
        }
        // what the web's text named: the trailhead counts most (the research's strongest extra fact), the order of the
        // trails only breaks ties; a name only counts where our own map has it
        // a mapped trailhead can carry several names ("Spur Cross Trail Trailhead;Metate Trail Trailhead")
        // where a trail's line begins ("the Spur Cross Trail start") is no trailhead, whatever its words
        func sameTH(_ w: String, _ n: String) -> Bool { !n.hasSuffix(" start") && n.split(separator: ";").contains { TrailMatcher.nameScore(w, String($0)) >= 0.6 } }
        let thNamed: [LonLat] = (web?.trailhead.map { w in
            places.filter { $0.kind == "trailhead" && sameTH(w, $0.name) }.map(\.coord) } ?? []) + (web?.start.map { [$0] } ?? [])
        func webBonus(_ start: String, _ at: LonLat?, _ names: [String]) -> Double {
            guard let web else { return 0 }
            var bonus = 0.0
            if (web.trailhead.map { sameTH($0, start) } ?? false) || (at.map { a in thNamed.contains { Geo.distance($0, a) <= 300 } } ?? false) {
                bonus += 0.25
            }
            let wanted = web.trails.filter { w in names.contains { TrailMatcher.nameScore(w, $0) >= 0.6 } }
            if wanted.count >= 2 {
                let at = wanted.compactMap { w in names.firstIndex { TrailMatcher.nameScore(w, $0) >= 0.6 } }
                if at == at.sorted() || at == at.sorted(by: >) { bonus += 0.05 }
            }
            return bonus
        }
        var cands: [Cand] = []
        func stats(_ es: [(k: Int, fwd: Bool)]) -> (len: Double, namedM: Double, lead: Double, trail: Double, words: Set<String>, nodes: [Int]) {
            var len = 0.0, nm = 0.0, lead = 0.0, trail = 0.0, seenNamed = false
            var by: [String: Double] = [:], words = Set<String>(), nodes: [Int] = []
            for (k, f) in es {
                let e = net.edges[k]
                len += e.length
                nodes.append(f ? e.n1 : e.n0)
                let isNamed = named[e.line] != nil || relEdges[k] != nil
                if isNamed { nm += e.length; seenNamed = true; trail = 0 } else { if !seenNamed { lead += e.length }; trail += e.length }
                by[e.line, default: 0] += e.length
                if let w = relEdges[k] { by["rel:" + w.sorted().joined(separator: " "), default: 0] += e.length }
            }
            for (l, m) in by.sorted(by: { $0.key < $1.key }) where m >= 100 {
                if l.hasPrefix("rel:") { words.formUnion(l.dropFirst(4).split(separator: " ").map(String.init)) }
                else if let w = named[l] { words.formUnion(w) }
            }
            return (len, nm, lead, trail, words, nodes)
        }
        for (s, sname, _) in starts {
            // a safety stop only: work is bounded by counts, so a busy phone or test machine gets the same answer
            if Date().timeIntervalSince(t0) > 4 * timeLimit { break }
            for f in [0.25, 0.6] {
                let maxW = L * (loop ? 0.75 : oneWay ? 1.15 : 0.62)
                // Dijkstra on cost (named trails cheaper), walking distance kept beside it
                var cost: [Int: Double] = [s: 0], walk: [Int: Double] = [s: 0], prev: [Int: (n: Int, k: Int)] = [:]
                var heap = MinHeap(); heap.push(0, s)
                while let (c, u) = heap.pop() {
                    if c > (cost[u] ?? .infinity) { continue }
                    for (v, k) in b.adj[u] where !blocked.contains(v) {
                        let e = net.edges[k], w = walk[u]! + e.length
                        guard w <= maxW else { continue }
                        let cf = relEdges[k] != nil ? f * 0.5 : (named[e.line] != nil ? f : 1)
                        let nc = c + e.length * cf
                        if nc < (cost[v] ?? .infinity) - 1e-6 { cost[v] = nc; walk[v] = w; prev[v] = (u, k); heap.push(nc, v) }
                    }
                }
                func path(to v: Int) -> [(k: Int, fwd: Bool)] {
                    var out: [(k: Int, fwd: Bool)] = [], cur = v
                    while cur != s, let p = prev[cur] { out.append((p.k, net.edges[p.k].n0 == p.n)); cur = p.n }
                    return out.reversed()
                }
                if loop {
                    var seen = Set<Int>()
                    for u in walk.keys.sorted() {
                        for (v, k) in b.adj[u] where !seen.contains(k) {
                            seen.insert(k)
                            guard let wu = walk[u], let wv = walk[v], prev[u]?.k != k, prev[v]?.k != k else { continue }
                            let e = net.edges[k]
                            if u == v && e.length < 200 { continue }
                            let T = wu + e.length + wv
                            guard T <= 1.1 * L, T >= (1 - max(0.1, shortRoom)) * L else { continue }
                            let a = path(to: u), bb = path(to: v)
                            let ka = Set(a.map(\.k))
                            let shared = bb.filter { ka.contains($0.k) }.reduce(0.0) { $0 + net.edges[$1.k].length }
                            if 2 * shared > 0.45 * T { continue }
                            let r = a + [(k, net.edges[k].n0 == u)] + bb.reversed().map { ($0.k, !$0.fwd) }
                            let st = stats(r)
                            let cov = Double(covered(st.words, page: order)) / Double(order.count)
                            cands.append(Cand(start: sname, edges: r, turn: nil, cheap: cov + 0.4 * st.namedM / max(1, st.len) - 2 * abs(T - L) / L))
                        }
                    }
                } else if oneWay {
                    // one way: to another trailhead or car park, or to a place the name gives
                    for (v, w) in walk.sorted(by: { $0.key < $1.key }) where abs(w - L) <= 0.15 * L && v != s {
                        let atGoal = goals.contains { Geo.distance(net.nodes[v], $0.0.coord) <= reach($0.0) }
                        guard ends.contains(v) || atGoal else { continue }
                        let r = path(to: v), st = stats(r)
                        var words = st.words
                        for (p, pw) in goals where passes(p, st.nodes.dropLast()) || Geo.distance(net.nodes[v], p.coord) <= reach(p) { words.formUnion(pw) }
                        let cov = Double(covered(words, page: order)) / Double(order.count)
                        cands.append(Cand(start: sname, edges: r, turn: nil, cheap: cov + 0.4 * st.namedM / max(1, st.len) - 2 * abs(w - L) / L, oneWay: true))
                    }
                } else {
                    for (v, w) in walk.sorted(by: { $0.key < $1.key }) where abs(2 * w - L) <= 0.15 * L {
                        let r = path(to: v), st = stats(r)
                        var words = st.words
                        for (p, pw) in goals where Geo.distance(net.nodes[v], p.coord) <= reach(p) {
                            words.formUnion(pw)
                        }
                        let cov = Double(covered(words, page: order)) / Double(order.count)
                        cands.append(Cand(start: sname, edges: r, turn: v, cheap: cov + 0.4 * st.namedM / max(1, st.len) - 2 * abs(2 * w - L) / L))
                    }
                }
            }
        }
        // 0.7.5: walks that collect every name the page gives (loops and one-way hikes); the search above can't
        if loop || oneWay {
            let orderW = Array(order.prefix(30))
            func bits(_ ws: Set<String>) -> UInt32 {
                var m: UInt32 = 0
                for (i, o) in orderW.enumerated() where ws.contains(where: { TrailMatcher.near($0, o) }) { m |= 1 << UInt32(i) }
                for i in 0..<max(0, min(29, orderW.count - 1)) where ws.contains(orderW[i] + orderW[i + 1]) { m |= 3 << UInt32(i) }
                return m
            }
            var lineBits: [String: UInt32] = [:]
            for (l, w) in named { lineBits[l] = bits(w) }
            var em = [UInt32](repeating: 0, count: net.edges.count), en = [Bool](repeating: false, count: net.edges.count)
            for (k, e) in net.edges.enumerated() {
                if let m = lineBits[e.line] { em[k] = m; en[k] = true }
                if let w = relEdges[k] { em[k] |= bits(w); en[k] = true }
            }
            // a stretch two trails share (Spur Cross and Maricopa Trail on one path) counts for both names: each copy
            // carries the words of all
            var same: [String: [Int]] = [:], namedMate: [Int: Int] = [:]
            for (k, e) in net.edges.enumerated() where e.n0 != e.n1 { same["\(min(e.n0, e.n1))-\(max(e.n0, e.n1))", default: []].append(k) }
            for ks in same.values where ks.count > 1 {
                for k in ks {
                    let mates = ks.filter { abs(net.edges[$0].length - net.edges[k].length) <= 0.1 * max(net.edges[k].length, 20) }
                    em[k] = mates.reduce(em[k]) { $0 | em[$1] }
                    if mates.contains(where: { en[$0] }) { en[k] = true }
                    // walked on the copy the name gives, so the card and the checks see that trail
                    if named[net.edges[k].line] == nil, let m = mates.first(where: { named[net.edges[$0].line] != nil }) { namedMate[k] = m }
                }
            }
            var nm = [UInt32](repeating: 0, count: net.nodes.count)
            for (p, w) in goals where !(loop && ["canyon", "creek", "tank", "lake"].contains(p.kind)) {
                let r = loop ? 200 : reach(p), m = bits(w)
                for i in net.nodes.indices where abs(net.nodes[i].lat - p.coord.lat) <= r / 111_195 && Geo.distance(net.nodes[i], p.coord) <= r { nm[i] |= m }
            }
            var walkEnds = ends
            if oneWay { for (p, _) in goals { for i in net.nodes.indices where abs(net.nodes[i].lat - p.coord.lat) <= 0.005 && Geo.distance(net.nodes[i], p.coord) <= reach(p) { walkEnds.insert(i) } } }
            let input = WalkSearch.Input(adj: b.adj, length: net.edges.map(\.length), edgeMask: em, edgeNamed: en, nodeMask: nm,
                                         blocked: blocked, ends: walkEnds)
            let deadline = t0.addingTimeInterval(4 * timeLimit + 2)
            // the trailhead the web names is searched first
            let firstStarts = web?.trailhead == nil ? starts : starts.filter { st in sameTH(web!.trailhead!, st.name)
                || thNamed.contains { Geo.distance($0, net.nodes[st.node]) <= 300 } } + starts.filter { st in !(sameTH(web!.trailhead!, st.name)
                || thNamed.contains { Geo.distance($0, net.nodes[st.node]) <= 300 }) }
            // walks from a real trailhead or car park only, not from where a trail's line happens to begin
            // and only from within 500 m of where the hike was placed, or at the trailhead the web names: in the 0.7.5
            // known-answer test, walks from car parks 1 km or more away were mostly another hike
            let walkStarts = firstStarts.filter { st in !st.name.hasSuffix(" start") && (Geo.distance(net.nodes[st.node], here) <= 500
                || (web?.trailhead.map { w in sameTH(w, st.name) || thNamed.contains { Geo.distance($0, net.nodes[st.node]) <= 300 } } ?? false)) }
            // nearest to where the hike was placed first (the web's trailhead first of all)
            let ordered = walkStarts.enumerated().sorted { a, b in
                let wa = web?.trailhead.map { sameTH($0, a.element.name) } ?? false, wb = web?.trailhead.map { sameTH($0, b.element.name) } ?? false
                if wa != wb { return wa }
                let da = Geo.distance(net.nodes[a.element.node], here), db = Geo.distance(net.nodes[b.element.node], here)
                return da != db ? da < db : a.offset < b.offset
            }.map(\.element)
            for (s, sname, _) in ordered.prefix(12) {
                if Date() > deadline { break }
                for es in WalkSearch.run(input, start: s, length: L, oneWay: oneWay, maxRepeat: loop ? 0.1 : 0.2, deadline: deadline) {
                    var cur = s, r: [(k: Int, fwd: Bool)] = []
                    for k0 in es {
                        let k = namedMate[k0] ?? k0
                        let e = net.edges[k]; let f = e.n0 == cur; r.append((k, f)); cur = f ? e.n1 : e.n0
                    }
                    let st = stats(r)
                    var words = st.words
                    for (p, pw) in goals where passes(p, st.nodes) { words.formUnion(pw) }
                    let cov = Double(covered(words, page: order)) / Double(order.count)
                    cands.append(Cand(start: sname, edges: r, turn: nil, cheap: cov + 0.4 * st.namedM / max(1, st.len) - 2 * abs(st.len - L) / L,
                                      oneWay: oneWay, walk: true))
                }
            }
        }
        // 0.7.5: a title that names where the walk ends or turns ("North Kaibab to Bright Angel Trails", "South Kaibab
        // Trail to Cedar Ridge"): the direct way from the named start to the named end is built first, on the trails the
        // name gives where it can, and has the 15% length room a reached place has (Rim-to-Rim is 22.4 mi on our map
        // against 24.4 on the page; a walk padded past the end to hit the length is the wrong hike)
        var roles = titleRoles(page.name, loop: loop)
        // "A via B" where B has its own trailhead or car park on our map: the hike starts there (Flatiron via Siphon Draw),
        // and turns at A when our map has a place of that name
        if roles.start == nil, roles.end == nil,
           let m = try? NSRegularExpression(pattern: #"(?i)^(.+?)\s+via\s+(?:the\s+)?(.+)$"#).firstMatch(in: titleText, range: NSRange(titleText.startIndex..., in: titleText)),
           let ra = Range(m.range(at: 1), in: titleText), let rb = Range(m.range(at: 2), in: titleText) {
            let a = String(titleText[ra]).trimmingCharacters(in: .whitespaces), bName = String(titleText[rb]).trimmingCharacters(in: .whitespaces)
            // only a trail ("via Siphon Draw Trail"), only out and back or one way; a loop's via is a trail on the loop
            let isStart = bName.range(of: #"(?i)trail ?head|parking|\blot\b"#, options: .regularExpression) != nil
                || bName.range(of: #"(?i)\btrail\W*$"#, options: .regularExpression) == nil
                || loop || titleText.range(of: #"(?i)\bloop\b"#, options: .regularExpression) != nil
            let own = places.contains { $0.kind == "trailhead" && Geo.distance($0.coord, here) <= area && roleMatch(bName, $0.name) }
                || b.trailInfo.values.contains { $0.parking != nil && Geo.distance($0.start, here) <= area && roleMatch(bName, $0.name) }
            if !isStart, own {
                let loopish = loop || titleText.range(of: #"(?i)\bloop\b"#, options: .regularExpression) != nil
                let aPlace = places.contains { Geo.distance($0.coord, here) <= area && $0.names.contains { roleMatch(a, $0) } }
                roles = (bName, !loopish && aPlace ? a : nil)
            }
        }
        func roleAt(_ pt: LonLat, _ x: String) -> Bool {
            places.contains { Geo.distance($0.coord, pt) <= 400 && $0.names.contains { roleMatch(x, $0) } }
                || b.trailInfo.values.contains { t in Geo.distance(t.start, pt) < 30_000
                    && ([t.name] + (t.aka ?? [])).contains { roleMatch(x, $0) } && Polyline(t.coords).project(pt).distanceFromLine <= 60 }
        }
        if !loop, let y = roles.end {
            var endNodes = Set<Int>()
            for p in places where Geo.distance(p.coord, here) <= area && p.names.contains(where: { roleMatch(y, $0) }) {
                // a summit's point can sit off the trail: it is reached within its own reach (400 m for a peak)
                guard let sp = b.snap(p.coord, within: max(150, reach(p))) else { continue }
                let e = net.edges[sp.edge]
                let n = abs(sp.along - e.a0) <= abs(sp.along - e.a1) ? e.n0 : e.n1
                if !blocked.contains(n) { endNodes.insert(n) }
            }
            let from = endNodes.isEmpty ? [] : starts.filter { s in roles.start.map { roleMatch($0, s.name) || roleAt(net.nodes[s.node], $0) } ?? true }
            for (s, sname, _) in from.prefix(10) {
                let cap = L * (oneWay ? 1.2 : 0.6)
                var cost: [Int: Double] = [s: 0], walk: [Int: Double] = [s: 0], prev: [Int: (n: Int, k: Int)] = [:]
                var heap = MinHeap(); heap.push(0, s)
                while let (c, u) = heap.pop() {
                    if c > (cost[u] ?? .infinity) { continue }
                    for (v, k) in b.adj[u] where !blocked.contains(v) {
                        let e = net.edges[k], w = walk[u]! + e.length
                        guard w <= cap else { continue }
                        let nc = c + e.length * (relEdges[k] != nil ? 0.3 : named[e.line] != nil ? 0.6 : 1)
                        if nc < (cost[v] ?? .infinity) - 1e-6 { cost[v] = nc; walk[v] = w; prev[v] = (u, k); heap.push(nc, v) }
                    }
                }
                for v in endNodes.sorted() where v != s {
                    guard let w = walk[v] else { continue }
                    let T = oneWay ? w : 2 * w
                    guard abs(T - L) <= 0.15 * L else { continue }
                    var r: [(k: Int, fwd: Bool)] = [], cur = v
                    while cur != s, let p = prev[cur] { r.append((p.k, net.edges[p.k].n0 == p.n)); cur = p.n }
                    cands.append(Cand(start: sname, edges: r.reversed(), turn: oneWay ? nil : v, cheap: 10 - abs(T - L) / L, oneWay: oneWay, role: true))
                }
            }
        }
        // ties broken by start and stretches, never by memory order: the same hike gives the same routes every run
        cands.sort { (a: Cand, b: Cand) -> Bool in
            if a.cheap != b.cheap { return a.cheap > b.cheap }
            if a.start != b.start { return a.start < b.start }
            if a.edges.count != b.edges.count { return a.edges.count < b.edges.count }
            return a.edges.map(\.k).lexicographicallyPrecedes(b.edges.map(\.k))
        }
        var out: [(Built, Set<Int>)] = []
        var outWalk: [Bool] = [], outStart: [String] = [], outAllUsed: [Bool] = []     // which out entries the walk search found, and their starts
        // the same stretches from the same start (a loop and its reverse) take one place, so the 40 kept are different walks
        var seenWalks = Set<String>()
        cands = cands.filter { c in
            seenWalks.insert(c.start + "|" + c.edges.map(\.k).sorted().map(String.init).joined(separator: ",") + (c.turn.map { "|\($0)" } ?? "")).inserted
        }
        // each start's best walks get a place (6 each), so walks from the lot aren't crowded out by another start's
        var perStart: [String: Int] = [:]
        let walkCands = cands.filter(\.walk).filter { c in
            perStart[c.start, default: 0] += 1
            return perStart[c.start]! <= 6
        }
        // 0.7.5 reachable start: where someone can arrive (a trailhead, a car park or a road end of ours, or the web's
        // checked start). A trail line's own beginning doesn't count by itself, and a summit never does (Wasson Peak's
        // loop began on the summit). A loop is turned to begin at such a point on it, or joined to one by a short link
        // when the length still fits; otherwise the walk is never offered.
        var reachGrid: [Int: [(p: LonLat, name: String)]] = [:]
        func gkey(_ p: LonLat) -> Int { Int((p.lon * 200).rounded()) &* 100_003 &+ Int((p.lat * 200).rounded()) }
        func addReach(_ p: LonLat, _ name: String) { if Geo.distance(p, here) <= area + L { reachGrid[gkey(p), default: []].append((p, name)) } }
        for p in places where p.kind == "trailhead" { addReach(p.coord, p.name) }
        for t in b.trailInfo.values.sorted(by: { $0.id < $1.id }) { if let pk = t.parking { addReach(pk.coord, pk.name.isEmpty ? "the \(t.name) car park" : pk.name) } }
        for s in net.starts ?? [] where s.node < net.nodes.count {
            addReach(net.nodes[s.node], !s.name.isEmpty ? s.name : s.kind == "parking" ? "a car park" : "a road end")
        }
        if let ws = web?.start { addReach(ws, web?.trailhead ?? "the trailhead the web names") }
        func reachableAt(_ p: LonLat) -> String? {
            let x = Int((p.lon * 200).rounded()), y = Int((p.lat * 200).rounded())
            var best: (d: Double, n: String)?
            for i in -1...1 { for j in -1...1 {
                for q in reachGrid[(x + i) &* 100_003 &+ (y + j)] ?? [] {
                    let d = Geo.distance(p, q.p)
                    if d <= reachableM, best == nil || d < best!.d || (d == best!.d && q.name < best!.n) { best = (d, q.name) }
                }
            } }
            return best?.n
        }
        // the car park or trailhead itself, when it lies within 25 m of our network: a walk that begins nearby is measured
        // from it (the stretch both ways on a loop or out and back, once on a one way), unless only the walk without the
        // stretch has the page's length (pages differ on whether they count it)
        func sameStart(_ a: String, _ b: String) -> Bool {
            let pa = Set(a.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            let pb = Set(b.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            return !pa.isDisjoint(with: pb)
        }
        func generic(_ s: String) -> Bool { s.hasSuffix(" start") || s == "a car park" || s == "a road end" }
        // the places one can arrive at near a walk's first point, the start it names first, then the nearest
        func arrivals(_ p: LonLat, named start: String) -> [(d: Double, name: String, q: LonLat)] {
            let x = Int((p.lon * 200).rounded()), y = Int((p.lat * 200).rounded())
            var all: [(d: Double, name: String, q: LonLat)] = []
            for i in -1...1 { for j in -1...1 {
                for q in reachGrid[(x + i) &* 100_003 &+ (y + j)] ?? [] {
                    let d = Geo.distance(p, q.p)
                    if d <= reachableM { all.append((d, q.name, q.p)) }
                }
            } }
            return all.sorted { a, b in
                let oa = sameStart(a.name, start), ob = sameStart(b.name, start)
                if oa != ob { return oa }
                return a.d != b.d ? a.d < b.d : a.name < b.name
            }
        }
        func carPark(_ c: Cand) -> Cand {
            let ns = nodeSeq(c.edges)
            guard let s0 = ns.first else { return c }
            let arr = arrivals(net.nodes[s0], named: c.start)
            let own = arr.contains { sameStart($0.name, c.start) }
            // a start named after a trailhead or car park that isn't here keeps its name and its walk
            if !own && !generic(c.start) { return c }
            if let a0 = arr.first, a0.d < 10, own || generic(c.start) { return c }
            for r in arr {
                guard let sp = b.snap(r.q, within: 25) else { continue }
                let e = net.edges[sp.edge]
                let tgt = abs(sp.along - e.a0) <= abs(sp.along - e.a1) ? e.n0 : e.n1
                if tgt == s0 { return c }
                guard Geo.distance(net.nodes[tgt], r.q) <= 25 else { continue }
                var dist: [Int: Double] = [s0: 0], prev: [Int: (n: Int, k: Int)] = [:]
                var heap = MinHeap(); heap.push(0, s0)
                var found: Double?
                while let (d, u) = heap.pop() {
                    if d > (dist[u] ?? .infinity) { continue }
                    if u == tgt { found = d; break }
                    for (v, k) in b.adj[u] where !blocked.contains(v) {
                        let nd = d + net.edges[k].length
                        if nd <= 250, nd < (dist[v] ?? .infinity) - 1e-6 { dist[v] = nd; prev[v] = (u, k); heap.push(nd, v) }
                    }
                }
                guard let f = found else { continue }
                if f < 10 { return c }
                var path: [(k: Int, fwd: Bool)] = [], v = tgt
                while let p = prev[v] { path.append((p.k, net.edges[p.k].n0 == p.n)); v = p.n }
                path.reverse()                                   // from the walk's start out to the car park
                let toStart = path.reversed().map { (k: $0.k, fwd: !$0.fwd) }
                let base = c.edges.reduce(0.0) { $0 + net.edges[$1.k].length }
                let plainT = c.turn != nil ? 2 * base : base
                let withT = c.turn != nil ? 2 * (base + f) : c.oneWay ? base + f : base + 2 * f
                let ok = { (T: Double) in T < L ? (L - T) / L <= shortRoom : abs(T - L) / L <= 0.07 }
                if ok(plainT) && !ok(withT) { return c }
                var d = c
                d.edges = toStart + c.edges + (c.turn != nil || c.oneWay ? [] : path)
                if !own {
                    // an unnamed start takes the arrival's name, a named trailhead or car park at the same spot first
                    let named = arr.filter { !generic($0.name) && Geo.distance($0.q, r.q) <= 15 }.min { $0.d < $1.d }
                    d.start = generic(r.name) ? (named?.name ?? r.name) : r.name
                }
                return d
            }
            return c
        }
        func nodeSeq(_ r: [(k: Int, fwd: Bool)]) -> [Int] {
            guard let f = r.first else { return [] }
            var cur = f.fwd ? net.edges[f.k].n0 : net.edges[f.k].n1, ns = [cur]
            for e in r { cur = e.fwd ? net.edges[e.k].n1 : net.edges[e.k].n0; ns.append(cur) }
            return ns
        }
        func reachFix(_ c: Cand) -> Cand? {
            let ns = nodeSeq(c.edges)
            guard let s0 = ns.first else { return nil }
            if reachableAt(net.nodes[s0]) != nil { return carPark(c) }
            guard c.turn == nil, !c.oneWay else { return nil }
            // a point on the loop: the same loop, begun there
            for (i, n) in ns.dropLast().enumerated() {
                if let nm = reachableAt(net.nodes[n]) {
                    var d = c; d.edges = Array(c.edges[i...] + c.edges[..<i]); d.start = nm; return carPark(d)
                }
            }
            // a short link to one, out and back on the same stretch, when the length still fits
            var dist: [Int: Double] = [:], prev: [Int: (n: Int, k: Int)] = [:]
            var heap = MinHeap()
            for n in Set(ns).sorted() { dist[n] = 0; heap.push(0, n) }
            var found: (u: Int, d: Double, name: String)?
            while let (d, u) = heap.pop() {
                if d > (dist[u] ?? .infinity) || d > reachLinkM { continue }
                if d > 0, let nm = reachableAt(net.nodes[u]) { found = (u, d, nm); break }
                for (v, k) in b.adj[u] where !blocked.contains(v) {
                    let nd = d + net.edges[k].length
                    if nd <= reachLinkM, nd < (dist[v] ?? .infinity) - 1e-6 { dist[v] = nd; prev[v] = (u, k); heap.push(nd, v) }
                }
            }
            guard let f = found else { return nil }
            let T = c.edges.reduce(0.0) { $0 + net.edges[$1.k].length } + 2 * f.d
            guard T < L ? (L - T) / L <= shortRoom : abs(T - L) / L <= 0.07 else { return nil }
            var path: [(k: Int, fwd: Bool)] = [], v = f.u
            while let p = prev[v] { path.append((p.k, net.edges[p.k].n0 == p.n)); v = p.n }
            path.reverse()                                   // from the loop's node v out to the reachable point
            guard let j = ns.firstIndex(of: v), j < c.edges.count else { return nil }
            let rot = Array(c.edges[j...] + c.edges[..<j])
            var d = c; d.edges = path.reversed().map { ($0.k, !$0.fwd) } + rot + path; d.start = f.name
            return d
        }
        // the walk is one named trail of ours (unnamed bits under 300 m aside), 90-110% of that trail's length near here
        func oneNamedTrail(_ ks: Set<Int>, at s0: LonLat) -> Bool {
            var nameM: [String: Double] = [:], un = 0.0
            for k in ks.sorted() {
                let e = net.edges[k], m = abs(e.a1 - e.a0)
                let nm = (b.trailInfo[e.line]?.name ?? "").trimmingCharacters(in: .whitespaces).lowercased()
                if nm.isEmpty || nm.hasPrefix("(unnamed") { un += m } else { nameM[nm, default: 0] += m }
            }
            guard nameM.count == 1, un <= 300, let (nm, used) = nameM.first else { return false }
            let total = b.trailInfo.values.filter { t in t.name.trimmingCharacters(in: .whitespaces).lowercased() == nm
                && (stride(from: 0, to: t.coords.count, by: 5).map { t.coords[$0] } + t.coords.suffix(1)).contains { Geo.distance($0, s0) < 5000 } }
                .reduce(0.0) { $0 + Polyline($1.coords).length }
            return total > 0 && used >= 0.9 * total && used <= 1.1 * total
        }
        for c0 in Array(cands.filter { !$0.walk && !$0.role }.prefix(40)) + walkCands + cands.filter(\.role) {
            var c = c0, unreachable = false
            if let fixed = reachFix(c0) { c = fixed } else { unreachable = true }
            let st = stats(c.edges)
            var words = st.words
            // a trailhead's name in the title counts like a place's ("Cathedral Rock via Baldwin" from Baldwin Trailhead), and
            // so does a trailhead of ours within 300 m of the start ("Hermit's Rest" beside the Rim Trailhead)
            var thNames = c.start.hasSuffix(" start") ? [] : c.start.split(separator: ";").map(String.init)
            if let e0 = c.edges.first {
                let s0 = net.nodes[e0.fwd ? net.edges[e0.k].n0 : net.edges[e0.k].n1]
                for q in places where q.kind == "trailhead" && Geo.distance(q.coord, s0) <= 300 { thNames += q.name.split(separator: ";").map(String.init) }
            }
            for n in thNames {
                let bare = n.replacingOccurrences(of: #"(?i)\b(trail ?head|th|parking( area| lot)?|lot)\b"#, with: "", options: .regularExpression)
                if let w = accounts(bare, in: pw), w.joined().count >= 5 { words.formUnion(w) }
            }
            var place: Place?, placeWords = Set<String>()
            if let v = c.turn {
                for (p, pw) in goals where Geo.distance(net.nodes[v], p.coord) <= reach(p) {
                    words.formUnion(pw); place = p; placeWords = pw
                }
            } else {
                for (p, pw) in goals {
                    if c.oneWay, let last = st.nodes.last, Geo.distance(net.nodes[last], p.coord) <= reach(p) {
                        words.formUnion(pw); place = p; placeWords = pw
                    } else if passes(p, st.nodes) { words.formUnion(pw) }
                }
            }
            let cov = Double(covered(words, page: order)) / Double(order.count)
            // an unnamed approach to the named trails counts as theirs when the whole name is reached
            var approach = 0.0
            if cov >= 0.99 { approach = st.lead + (c.turn == nil && !c.oneWay ? st.trail : 0) }
            // other trails on the way to a place the name gives count as its approach, up to two thirds of the way, or
            // nine tenths when the whole name is that place and it's reached ("Inspiration Point")
            let reached = (place != nil || c.role) && cov >= 0.99
            // the whole name is the place itself ("Inspiration Point"): the way there may be on any trail
            let onlyPlace = reached && covered(placeWords, page: order) == order.count
            if approach > (onlyPlace ? 0.9 : place != nil ? 0.65 : 0.35) * st.len { approach = 0 }
            let share = st.namedM / max(1, st.len - approach)
            let pieces = c.edges.map { e -> RoutePiece in
                let ed = net.edges[e.k]
                return e.fwd ? RoutePiece(line: ed.line, from: ed.a0, to: ed.a1, edge: e.k) : RoutePiece(line: ed.line, from: ed.a1, to: ed.a0, edge: e.k)
            }
            guard var t = b.makeTrail(pieces, name: page.name, id: id, outAndBack: c.turn != nil) else { continue }
            let le = abs(t.lengthM - L) / L
            // a short climb reads low on a 10 m elevation model smoothed over 150 m: below 50 m the room under it is 25 m
            let climbs = { (g: Double) in G <= 0 || (g >= min(0.7 * G - 10, G - 25) && g <= 1.25 * G + 10) }
            var climbOK = climbs(t.gainM)
            // a loop can be walked either way: the page's climb may be the other direction's
            if !climbOK, c.turn == nil, !c.oneWay, climbs(t.lossM) { t = t.reversed(); climbOK = true }
            // 1,000 ft or more off the page's climb is never offered as that hike, not even as a probable route
            if G > 0, abs(t.gainM - G) * 3.28084 >= ClimbLimit.rejectFt { continue }
            // stretches walked twice on a loop or one-way walk count against it (0.7.5 ranking: few extra or repeated stretches)
            let uniqueM = Set(c.edges.map(\.k)).sorted().reduce(0.0) { $0 + net.edges[$1].length }
            let rep = c.turn == nil ? max(0, 1 - uniqueM / max(1, st.len)) : 0
            let score = cov + 0.4 * share - 2 * le - (climbOK ? 0 : 0.35) + (place != nil ? 0.3 : 0)
                - 0.5 * (1 - min(1, share)) - 0.4 * max(0, rep - 0.1)
                + webBonus(c.start, c.edges.first.map { e in net.nodes[e.fwd ? net.edges[e.k].n0 : net.edges[e.k].n1] } ?? t.start, b.namesInOrder(pieces))
            // the whole name on the route and the place it names reached: more room for distance (15%) and for
            // stretches the name doesn't give (half named); the card still says not verified and shows both distances
            // a loop that uses every named trail the name gives near the start: less of it has to be on them
            let used = Set(c.edges.map { net.edges[$0.k].line })
            let nearNamed = Set(named.keys.filter { (b.trailInfo[$0].map { Geo.distance($0.start, here) <= 15_000 }) ?? false })
            let allUsed = c.turn == nil && !c.oneWay && !nearNamed.isEmpty && nearNamed.isSubset(of: used)
            let need = reached ? 0.5 : allUsed ? 0.4 : 0.7
            // and a fair part of the whole walk on trails the name gives, unless the name is only the place
            // starting elsewhere and joining a named trail with its own trailhead later is not the page's hike
            // "A via B" doesn't start on A's own trail, walking to B and back (Cathedral Rock via Baldwin from Cathedral
            // Rock's trailhead): that's another hike, not even a probable one. A via naming a trailhead is left to startOK.
            if let r = page.name.range(of: #"\bvia\b"#, options: [.regularExpression, .caseInsensitive]) {
                let core = { (s: Substring) in Set(TrailMatcher.tokens(String(s)).filter { !["trail", "trails", "the", "loop"].contains($0) && !$0.allSatisfy(\.isNumber) }) }
                let aw = core(page.name[..<r.lowerBound]), vw = core(page.name[r.upperBound...])
                let first = Set(TrailMatcher.tokens(c.edges.lazy.compactMap { b.trailInfo[net.edges[$0.k].line]?.name }.first ?? ""))
                let viaIsStart = page.name[r.upperBound...].range(of: #"(?i)trail ?head|parking|\blot\b"#, options: .regularExpression) != nil
                if !aw.isEmpty, !vw.isEmpty, !viaIsStart,
                   aw.isSubset(of: first), !vw.isSubset(of: first) { continue }
            }
            // 0.7.5: lopsided room, since our measured lines run a little short of recorded walks (smoother drawing):
            // more room when ours is shorter than when it is longer (value chosen by test)
            let lenOK = reached ? le <= 0.15 : t.lengthM < L ? (L - t.lengthM) / L <= shortRoom : le <= 0.07
            let fits = startOK(t.start, c.start) && cov >= 0.99 && share >= need && lenOK && climbOK && (onlyPlace || st.namedM >= 0.3 * st.len)
                && LandCheck.crossings(t.coords, nearLand).isEmpty && !unreachable
            let ks = Set(c.edges.map(\.k))
            let total = ks.sorted().reduce(0.0) { $0 + net.edges[$1].length }
            // a near copy of a route already kept: skipped, unless this one fits and the kept one doesn't
            // (from a start 300 m or more away it is another choice of start, which she picks between)
            let dup = { (o: (Built, Set<Int>)) in Geo.distance(o.0.trail.start, t.start) < 300
                && o.1.intersection(ks).sorted().reduce(0.0) { $0 + net.edges[$1].length } >= 0.85 * total }
            // of two copies the one that fits wins, and of two that both fit (or both don't), the higher score:
            // never whichever came first, which can turn on a rounding difference
            let mine = fits && ownName(c.start)
            let beaten = out.indices.contains { i in
                let o = out[i]
                guard dup(o) else { return false }
                if o.0.fits != fits { return o.0.fits }
                let oMine = o.0.fits && ownName(outStart[i])
                if mine != oMine { return oMine }
                return o.0.score > score || (o.0.score == score && Geo.distance(o.0.trail.start, here) <= Geo.distance(t.start, here))
            }
            if beaten { continue }
            let keep = out.map { !dup($0) }
            outWalk = zip(outWalk, keep).filter(\.1).map(\.0)
            outStart = zip(outStart, keep).filter(\.1).map(\.0)
            outAllUsed = zip(outAllUsed, keep).filter(\.1).map(\.0)
            out.removeAll(where: dup)
            t.source = "alltrails"
            t.routeType = c.turn != nil ? .outAndBack : .loop     // a one-way route reads as point to point by its ends
            // a mapped route the name gives says more than the trail names its stretches carry
            let relM = c.edges.reduce(into: [String: Double]()) { m, e in if let n = relName[e.k] { m[n, default: 0] += net.edges[e.k].length } }
            let mainRel = relM.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }.flatMap { $0.value >= 0.3 * st.len ? $0.key : nil }
            let along = mainRel.map { "the \($0) route as mapped on OpenStreetMap" } ?? b.namesInOrder(pieces).joined(separator: " and ")
            t.subtitle = "Built to match"
            // where to drive: the trailhead or car park it starts at, when that has a road (else the card finds the nearest)
            if let pk = places.first(where: { $0.kind == "trailhead" && $0.drivable == true && Geo.distance($0.coord, t.start) <= 150 }) {
                let at = pk.driveTo ?? pk.coord
                t.parking = TrailParking(name: pk.name, coord: at, distM: Geo.distance(at, t.start))
            } else if let pk = named.keys.sorted().compactMap({ b.trailInfo[$0]?.parking }).first(where: { Geo.distance($0.coord, t.start) <= 300 }) {
                t.parking = pk
            }
            t.matchNote = "Built to match, not verified: no route of ours has this name, so Switchback built one from \(c.start)"
                + (along.isEmpty ? "" : " on \(along)") + (place.map { c.oneWay ? ", ending at \($0.name)" : ", turning around at \($0.name)" } ?? "")
                + ". Not AllTrails' own line. " + ProbableRoute.compare(page, t)
                + (unchecked.isEmpty ? "" : " The page's \(unchecked.map { "“\($0)”" }.joined(separator: " and ")) isn't checked.")
                + (partial.isEmpty ? "" : " Part of a trail's name only: \(partial.sorted().joined(separator: ", ")).")
                + (inferredNames.contains(c.start) ? " Start is our best guess: a car park or road end by the trail that no trailhead of ours marks." : "")
            outWalk.append(c.walk); outStart.append(c.start); outAllUsed.append(allUsed || c.turn != nil || c.oneWay)
            var bu = Built(trail: t, fits: fits, score: score, coverage: cov, namedShare: share)
            bu.noReachableStart = unreachable
            bu.missingNames = order.filter { covered(words, page: [$0]) == 0 }
            if unreachable, cov >= 0.99 { bu.endToEnd = oneNamedTrail(ks, at: t.start) }
            out.append((bu, ks))
        }
        // a fitting walk far behind the best fitting one isn't offered as a second choice: the clearly better one stands
        // 0.7.5 known-answer test (56 loops): the walk search is a fallback. Used only when no other walk fits,
        // from real trailheads, with at most 10% walked twice: 14 right and 7 another hike, against 14 and 15 when mixed in
        // (an old-search fit only from where a trail's line begins doesn't count: a walk from a real trailhead stays)
        // (letting a higher-scoring walk fit win instead gave more wrong hikes on the 56 known loops: 8 against 7)
        if out.indices.contains(where: { !outWalk[$0] && out[$0].0.fits && !outStart[$0].hasSuffix(" start") }) {
            for i in out.indices where outWalk[i] { out[i].0.fits = false }
        }
        // 0.7.5 inferred starts (car park, road end) only when no mapped or named start fits, and a loop from one must
        // use every trail the name gives near the hike (known loops: they added 3 other hikes when they competed)
        if !inferredNames.isEmpty {
            let real = out.indices.contains { out[$0].0.fits && !inferredNames.contains(outStart[$0]) && !outStart[$0].hasSuffix(" start") }
            for i in out.indices where inferredNames.contains(outStart[i]) && out[i].0.fits && (real || !outAllUsed[i]) { out[i].0.fits = false }
        }
        // 0.7.5 title roles (one rule for every title): "from X" and "via X Trailhead" name the start, "to X" the end or
        // turnaround, "X to Y" both (a loop's "to" only lists trails; "via X" is a trail or place on the walk, which the
        // name check already needs). A start or end of that name, a place of that name within 400 m, a trail of that name
        // within 60 m, or the web's checked start counts; otherwise it isn't a fit and the card says so.
        if roles.start != nil || roles.end != nil {
            for i in out.indices {
                let t = out[i].0.trail
                var miss: String?
                if let x = roles.start, !roleMatch(x, outStart[i]), !roleAt(t.start, x),
                   !(web?.start.map { Geo.distance($0, t.start) <= 300 } ?? false) {
                    miss = "The start isn't \(x), which the title names. Start is our best guess."
                }
                if miss == nil, let y = roles.end, let e = t.coords.last, !roleAt(e, y) {
                    miss = "The walk doesn't end or turn around at \(y), which the title names."
                }
                if let m = miss {
                    // a walk that misses a named part never ranks above one that reaches it, fit or best guess
                    out[i].0.score -= 1
                    out[i].0.missesNamedPart = true
                    out[i].0.missedRole = m
                    if out[i].0.fits { out[i].0.fits = false; out[i].0.trail.matchNote = (t.matchNote ?? "") + " " + m }
                }   // the card already gives both lengths (AllTrails and ours)
            }
        }
        // 0.7.5: a loop whose start nobody names (not the title, not the web's checked start) is one loop through these
        // trails among others; when it is the only fit it is a best guess, not the hike (on our known-loop list a single
        // such fit was another loop as often as the right one). Several fits stay a choice.
        let nameCount = titleText.replacingOccurrences(of: #"(?i)\s+loop\s*$"#, with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet(charactersIn: ",&/")).flatMap { $0.components(separatedBy: " and ") }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        if loop, roles.start == nil, web?.start == nil, nameCount >= 2 {
            for i in out.indices { out[i].0.loopStartUnknown = true }
            let fitIdx = out.indices.filter { out[$0].0.fits }
            // ...unless the loop is one closed trail of ours with every name on it (Clark Trail, Dec 28: her GPX is the
            // same walk): there is no other loop through it to choose, so it is the hike
            func oneClosed(_ i: Int) -> Bool { out[i].0.coverage >= 0.99 && oneNamedTrail(out[i].1, at: out[i].0.trail.start) }
            if fitIdx.count == 1, let i = fitIdx.first, oneClosed(i) {
                out[i].0.loopStartUnknown = false
            } else if fitIdx.count == 1, let i = fitIdx.first {
                out[i].0.fits = false
                out[i].0.trail.matchNote = (out[i].0.trail.matchNote ?? "") + " No start is named, so this is one loop through these trails, our best guess."
            }
        }
        var res: [Built] = out.map { $0.0 }
        // fits first, so the four kept always hold the fits there are
        res.sort { (a: Built, b: Built) -> Bool in
            if a.fits != b.fits { return a.fits }
            if a.score != b.score { return a.score > b.score }
            if a.trail.start.lon != b.trail.start.lon { return a.trail.start.lon < b.trail.start.lon }
            return a.trail.lengthM < b.trail.lengthM
        }
        if let top = res.first(where: \.fits)?.score {
            for i in res.indices where res[i].fits && res[i].score < top - 0.15 { res[i].fits = false }
        }
        return Array(res.prefix(4))
    }
}
