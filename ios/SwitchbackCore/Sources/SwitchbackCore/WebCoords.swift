import Foundation

/// Coordinates printed in web results, as a source for placing a hike (0.7.6). Only numbers that stand in a result's own
/// text count; AllTrails' pages never do. A spot is trusted when two independent sites print points within about 300 m of
/// each other, or one site's point is within about 2 km of a place our own name list or map gives for the hike. Copies of
/// one site (the same host, or the same words around the numbers) count once. The point only places the hike; any line
/// still comes from OpenStreetMap.
public enum WebCoords {
    /// One site's point.
    public struct Sighting: Equatable, Sendable {
        public var host: String
        public var point: LonLat
        /// the page's words around the point say it's the start (trailhead, parking, start, in several languages)
        public var atStart: Bool = false
        public init(host: String, point: LonLat, atStart: Bool = false) { self.host = host; self.point = point; self.atStart = atStart }
    }

    /// How the printed points came out, for the card and the message.
    public enum Verdict: Equatable, Sendable {
        /// two or more sites agree (their hosts), or one agrees with our list or map ("one site, near our list")
        case agreed(LonLat, sites: [String])
        /// points were printed, but no two sites and nothing of ours agree
        case disagreed(count: Int)
        /// none of the results printed a usable point
        case none
    }

    static let pairMaxM = 300.0, anchorMaxM = 2_000.0

    /// Latitude and longitude pairs in a text: "51.32684, -116.1834", "51.3266° N, 116.1834° W", "N 51.32664 W 116.18344",
    /// "N 36° 14.123' W 112° 3.456'", "51°19'36.6\"N 116°11'00.4\"W". Each number needs at least three decimals (or
    /// seconds), so years and distances aren't read as places.
    public static func extract(_ raw: String) -> [LonLat] { extractNear(raw).map(\.0) }

    /// Words that say a printed point is where the walk starts, in the languages hikes are written up in.
    static let startWords = try! NSRegularExpression(pattern:
        #"trail ?head|parking|car ?park|park(ing)? lot|start(ing)? (point|location)|starts (at|from)|start here|begins (at|from)|"#
        + #"access point|départ du sentier|point de départ|stationnement|aparcamiento|estacionamiento|punto de partida|"#
        + #"inicio del (sendero|camino|ruta|recorrido)|partenza|parcheggio|parkplatz|ausgangspunkt|startpunkt|parkeerplaats|"#
        + #"parkering|駐車場|登山口|停车场|주차장|들머리"#, options: [.caseInsensitive])

    /// Words that say a printed point is where the walk goes, not where it starts.
    static let goalWords = try! NSRegularExpression(pattern:
        #"summit|peak|top\b|viewpoint|lookout|overlook|vista|lake\b|lac\b|lago\b|laguna|tarn|hut\b|refuge|refugio|rifugio|"#
        + #"hütte|falls|waterfall|pass\b|col\b|glacier|mirador|sommet|cima\b|cumbre|gipfel|山頂|頂上|展望台"#, options: [.caseInsensitive])
    /// Accessibility notes on map place cards ("No wheelchair-accessible car park") say nothing about a start.
    static let notAStart = try! NSRegularExpression(pattern: #"accessible (car ?park|parking)|parking (is )?(not )?available"#, options: [.caseInsensitive])

    /// Each printed point, and whether the words around it (about a sentence either side) say it is the start: a start
    /// word there, and none of the words that name where a walk goes nearer to the point than it (0.7.7).
    public static func extractNear(_ raw: String) -> [(LonLat, Bool)] {
        var out: [LonLat] = []
        var atStart: [Bool] = []
        var cur = NSRange(location: 0, length: 0)
        // links print pairs as "45.49585%2C-121.82248"; typeset pages use curly quotes for minutes and seconds
        let text = raw.replacingOccurrences(of: "%2C", with: ",", options: .caseInsensitive).replacingOccurrences(of: "%20", with: " ")
            .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201D}", with: "\"").replacingOccurrences(of: "\u{201C}", with: "\"")
        let ns = text as NSString
        func d(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        func add(_ lat: Double, _ lon: Double) {
            guard abs(lat) <= 90, abs(lon) <= 180, !(lat == 0 && lon == 0) else { return }
            let p = LonLat(lon, lat)
            let lo = max(0, cur.location - 160), hi = min(ns.length, cur.location + cur.length + 160)
            let win = NSRange(location: lo, length: hi - lo)
            func gap(_ r: NSRange) -> Int {
                r.location + r.length <= cur.location ? cur.location - (r.location + r.length) : max(0, r.location - (cur.location + cur.length))
            }
            let skip = notAStart.matches(in: text, range: win).map(\.range)
            let starts = startWords.matches(in: text, range: win).map(\.range)
                .filter { r in !skip.contains { NSIntersectionRange($0, r).length > 0 } }.map(gap)
            let goals = goalWords.matches(in: text, range: win).map { gap($0.range) }
            let near = (starts.min() ?? .max) < (goals.min() ?? .max)
            if let i = out.firstIndex(where: { Geo.distance($0, p) < 5 }) { atStart[i] = atStart[i] || near }
            else { out.append(p); atStart.append(near) }
        }
        func sign(_ v: Double, _ h: String?) -> Double {
            guard let h = h?.uppercased() else { return v }
            return (h == "S" || h == "W") ? -abs(v) : abs(v)
        }
        let num = #"(-?\d{1,3}\.\d{3,})"#
        // degrees, minutes and seconds
        let dms = #"(\d{1,2})\s*°\s*(\d{1,2})\s*['′]\s*(\d{1,2}(?:\.\d+)?)\s*(?:"|″|'')?\s*([NS])[\s,;/]*(\d{1,3})\s*°\s*(\d{1,2})\s*['′]\s*(\d{1,2}(?:\.\d+)?)\s*(?:"|″|'')?\s*([EW])"#
        for m in (try? NSRegularExpression(pattern: dms, options: [.caseInsensitive]))?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            cur = m.range
            guard let a = d(m, 1).flatMap(Double.init), let b = d(m, 2).flatMap(Double.init), let c = d(m, 3).flatMap(Double.init),
                  let e = d(m, 5).flatMap(Double.init), let f = d(m, 6).flatMap(Double.init), let g = d(m, 7).flatMap(Double.init) else { continue }
            add(sign(a + b / 60 + c / 3600, d(m, 4)), sign(e + f / 60 + g / 3600, d(m, 8)))
        }
        // hemisphere first, degrees and decimal minutes: "N 36° 14.123' W 112° 03.456'"
        let ddm = #"([NS])\s*(\d{1,2})\s*°\s*(\d{1,2}\.\d{2,})\s*['′]?[\s,;/]*([EW])\s*(\d{1,3})\s*°\s*(\d{1,2}\.\d{2,})\s*['′]?"#
        for m in (try? NSRegularExpression(pattern: ddm, options: [.caseInsensitive]))?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            cur = m.range
            guard let a = d(m, 2).flatMap(Double.init), let b = d(m, 3).flatMap(Double.init),
                  let e = d(m, 5).flatMap(Double.init), let f = d(m, 6).flatMap(Double.init) else { continue }
            add(sign(a + b / 60, d(m, 1)), sign(e + f / 60, d(m, 4)))
        }
        // hemisphere first, decimal degrees: "N 51.32664 W 116.18344"
        let hd = #"\b([NS])\s*(\d{1,2}\.\d{3,})\s*°?[\s,;/]*([EW])\s*(\d{1,3}\.\d{3,})"#
        for m in (try? NSRegularExpression(pattern: hd, options: [.caseInsensitive]))?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            cur = m.range
            guard let a = d(m, 2).flatMap(Double.init), let b = d(m, 4).flatMap(Double.init) else { continue }
            add(sign(a, d(m, 1)), sign(b, d(m, 3)))
        }
        // map links: "lat=40.3119&lon=-105.6457", "!3d37.7349161!4d-119.5665017"
        let kv = #"\blat(?:itude)?=(-?\d{1,2}\.\d{3,})&(?:amp;)?(?:lon|lng|long|longitude)=(-?\d{1,3}\.\d{3,})|!3d(-?\d{1,2}\.\d{3,})!4d(-?\d{1,3}\.\d{3,})"#
        for m in (try? NSRegularExpression(pattern: kv, options: [.caseInsensitive]))?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            cur = m.range
            if let a = d(m, 1).flatMap(Double.init), let b = d(m, 2).flatMap(Double.init) { add(a, b) }
            if let a = d(m, 3).flatMap(Double.init), let b = d(m, 4).flatMap(Double.init) { add(a, b) }
        }
        // decimal degrees, hemisphere after or a sign: "51.3266° N, 116.1834° W", "51.32684, -116.1834"
        let dd = num + #"\s*°?\s*([NS])?\s*[,;/ ]\s*"# + num + #"\s*°?\s*([EW])?"#
        for m in (try? NSRegularExpression(pattern: dd, options: [.caseInsensitive]))?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            cur = m.range
            guard let a = d(m, 1).flatMap(Double.init), let b = d(m, 3).flatMap(Double.init) else { continue }
            // the one before a comma with no hemisphere is the latitude, as maps print it
            add(sign(a, d(m, 2)), sign(b, d(m, 4)))
        }
        return Array(zip(out, atStart))
    }

    /// The site a result comes from: "www.parkwolf.app/x" -> "parkwolf.app", "www.pc.gc.ca" -> "pc.gc.ca".
    public static func site(_ url: String) -> String {
        let h = (URL(string: url)?.host ?? url).lowercased()
        var parts = h.split(separator: ".").map(String.init)
        if parts.first == "www" || parts.first == "m" { parts.removeFirst() }
        guard parts.count > 2 else { return parts.joined(separator: ".") }
        // a country's second level (co.uk, com.au, gc.ca, govt.nz) keeps three labels
        let second = ["co", "com", "org", "net", "gov", "govt", "ac", "gc", "gob", "gouv", "edu"]
        let keep = (parts[parts.count - 1].count == 2 && second.contains(parts[parts.count - 2])) ? 3 : 2
        return parts.suffix(keep).joined(separator: ".")
    }

    /// Every site's points, each site once; AllTrails never counts, and two results with the same words around their
    /// numbers count as one site.
    public static func sightings(_ results: [WebResult]) -> [Sighting] {
        var out: [Sighting] = []
        var seenText: [String: String] = [:]      // the words around a point -> the site that had them first
        for r in results {
            let s = site(r.url)
            guard !s.isEmpty, !s.contains("alltrails") else { continue }
            let key = r.text.lowercased().filter { $0.isLetter }.prefix(400)
            var host = s
            if let first = seenText[String(key)], !key.isEmpty { host = first } else { seenText[String(key)] = s }
            for (p, st) in extractNear(r.text) {
                if let i = out.firstIndex(where: { $0.host == host && Geo.distance($0.point, p) <= pairMaxM }) { out[i].atStart = out[i].atStart || st }
                else { out.append(Sighting(host: host, point: p, atStart: st)) }
            }
        }
        return out
    }

    /// Where the printed points agree. `keep` says whether a point lies where the page says the hike is (its state or
    /// country); `anchors` are the places our list or map gives for the hike's name. One site alone counts only where
    /// those places are all one spot: with a common name ("Lost Lake Trail", found all over a state) one site's point
    /// lands near one of them by chance, so two sites must agree.
    public static func verdict(_ sightings: [Sighting], anchors: [LonLat], keep: (LonLat) -> Bool = { _ in true }) -> [Verdict] {
        let s = sightings.filter { keep($0.point) }
        let oneSpot = !anchors.isEmpty && anchors.allSatisfy { Geo.distance($0, anchors[0]) <= 5_000 }
        guard !s.isEmpty else { return [.none] }
        // every spot that two sites print, or one site beside the names on the map; then the best supported first,
        // so a page of several places (a brochure's visitor centre, campground and trailhead, copied by two sites) can't
        // let its first pair hide the spot more sites print (Jan 2 2027). Ties go to the spot nearest the title's names
        // on the map, then to the spot those pages print alone rather than among other places.
        var cands: [(p: LonLat, sites: [String])] = []
        for a in s {
            let others = s.filter { $0.host != a.host && Geo.distance($0.point, a.point) <= pairMaxM }
            if !others.isEmpty {
                let all = [a] + others
                let c = LonLat(all.map(\.point.lon).reduce(0, +) / Double(all.count), all.map(\.point.lat).reduce(0, +) / Double(all.count))
                cands.append((c, Array(Set(all.map(\.host))).sorted()))
            } else if oneSpot, anchors.contains(where: { Geo.distance($0, a.point) <= anchorMaxM }) {
                cands.append((a.point, [a.host]))
            }
        }
        func nearest(_ p: LonLat) -> Double { anchors.map { Geo.distance($0, p) }.min() ?? .infinity }
        // how many other spots the same sites print within 5 km: a list of places, not this one alone
        func crowd(_ c: (p: LonLat, sites: [String])) -> Int {
            s.filter { c.sites.contains($0.host) && Geo.distance($0.point, c.p) > pairMaxM && Geo.distance($0.point, c.p) <= 5_000 }.count
        }
        let ranked = cands.enumerated().sorted { x, y in
            let a = x.element, b = y.element
            if a.sites.count != b.sites.count { return a.sites.count > b.sites.count }
            let na = nearest(a.p) <= anchorMaxM, nb = nearest(b.p) <= anchorMaxM
            if na != nb { return na }
            if na && nb && abs(nearest(a.p) - nearest(b.p)) > pairMaxM { return nearest(a.p) < nearest(b.p) }
            let ca = crowd(a), cb = crowd(b)
            if ca != cb { return ca < cb }
            return x.offset < y.offset
        }.map(\.element)
        var found: [Verdict] = []
        for c in ranked where !found.contains(where: { if case .agreed(let q, _) = $0 { return Geo.distance(c.p, q) <= 5_000 }; return false }) {
            found.append(.agreed(c.p, sites: c.sites))
        }
        return found.isEmpty ? [.disagreed(count: s.count)] : found
    }
}

/// Whether a place from the name list lies where the page says the hike is: its US state, or its country (a page's
/// province or region is read as its country for the countries in the list).
public enum PlaceRegion {
    static let countryOf: [String: String] = {
        var m: [String: String] = [:]
        let lists: [(String, [String])] = [
            ("Canada", ["alberta", "british columbia", "manitoba", "new brunswick", "newfoundland and labrador", "nova scotia", "ontario",
                        "prince edward island", "quebec", "québec", "saskatchewan", "yukon", "northwest territories", "nunavut", "canada"]),
            ("United Kingdom", ["england", "scotland", "wales", "northern ireland", "united kingdom", "uk"]),
            ("New Zealand", ["northland", "auckland", "waikato", "bay of plenty", "gisborne", "hawke's bay", "taranaki", "manawatu-whanganui",
                             "manawatū-whanganui", "wellington", "tasman", "nelson", "marlborough", "west coast", "canterbury", "otago",
                             "southland", "new zealand"]),
            ("France", ["auvergne-rhône-alpes", "auvergne-rhone-alpes", "bourgogne-franche-comté", "bretagne", "brittany", "centre-val de loire",
                        "corse", "corsica", "grand est", "hauts-de-france", "île-de-france", "ile-de-france", "normandie", "normandy",
                        "nouvelle-aquitaine", "occitanie", "pays de la loire", "provence-alpes-côte d'azur", "provence-alpes-cote d'azur", "france"]),
            ("Spain", ["andalucía", "andalusia", "aragón", "aragon", "asturias", "balearic islands", "illes balears", "canary islands",
                       "canarias", "cantabria", "castilla y león", "castile and león", "castilla-la mancha", "castile-la mancha", "catalonia",
                       "cataluña", "catalunya", "extremadura", "galicia", "la rioja", "madrid", "community of madrid", "murcia",
                       "region of murcia", "navarra", "navarre", "basque country", "país vasco", "valencia", "valencian community", "spain"]),
            ("Sweden", ["stockholm", "uppsala", "södermanland", "östergötland", "jönköping", "kronoberg", "kalmar", "gotland", "blekinge",
                        "skåne", "halland", "västra götaland", "värmland", "örebro", "västmanland", "dalarna", "gävleborg",
                        "västernorrland", "jämtland", "västerbotten", "norrbotten", "sweden"])]
        for (c, names) in lists { for n in names { m[n] = c } }
        return m
    }()

    /// The country a page's province, region or country name belongs to, for the countries in the list; nil otherwise.
    public static func country(ofPage page: String?) -> String? {
        guard let p = page?.trimmingCharacters(in: .whitespaces).lowercased(), !p.isEmpty else { return nil }
        return countryOf[p] ?? countryOf[p.components(separatedBy: " county").first ?? p]
    }

    /// The page's region (a state, province, region or country) and a place's region from the name list.
    public static func matches(page: String?, place: String) -> Bool {
        guard let page = page?.trimmingCharacters(in: .whitespaces).lowercased(), !page.isEmpty else { return true }
        let place = place.lowercased()
        if let code = USState.code(page) {
            // "Utah / Arizona" across a state line
            return place.split(separator: "/").contains { USState.code($0.trimmingCharacters(in: .whitespaces)) == code }
        }
        if let c = countryOf[page] ?? countryOf[page.components(separatedBy: " county").first ?? page] { return c.lowercased() == place }
        return place == page
    }
}

/// What one web source did for a look-up (0.7.6), so the message and the card say which sources really answered.
public enum WebAnswer: Equatable, Sendable {
    case noKey
    /// the service turned the key down (401/403) or the account is out of credit (402/429)
    case refused(Int)
    /// no answer before the look-up's time ran out, or no connection
    case late
    /// answered with an error
    case failed(Int)
    /// answered: how many results, how many points printed in them
    case results(Int)

    /// What an HTTP answer means: nil for a good answer (200); `error` is a timeout or no connection.
    public static func from(status: Int?, error: Bool) -> WebAnswer? {
        if error { return .late }
        let c = status ?? 0
        if c == 200 { return nil }
        if [401, 402, 403, 429, 432, 433].contains(c) { return .refused(c) }
        return .failed(c)
    }

    /// "Tavily: your key was refused"
    public func said(_ src: String) -> String {
        switch self {
        case .noKey: return "\(src): no key saved"
        case .refused(let c): return [402, 429, 432, 433].contains(c) ? "\(src): out of searches on that key (error \(c))" : "\(src): the key was refused (error \(c))"
        case .late: return "\(src): no answer in time"
        case .failed(let c): return "\(src): the search failed (error \(c))"
        case .results(let n): return n == 0 ? "\(src): searched, no results" : "\(src): searched, \(n) result\(n == 1 ? "" : "s")"
        }
    }
}

/// The plain sentence on what the look-up used, for the message and the card: whether the web was searched at all,
/// and what each source gave.
public enum PlaceReport {
    public static func web(_ answers: [(String, WebAnswer)], coords: WebCoords.Verdict?, namesPlaced: Bool?) -> String {
        guard !answers.isEmpty else { return "The web wasn't searched." }
        if answers.allSatisfy({ $0.1 == .noKey }) { return "The web wasn't searched: no Tavily or Exa key is saved." }
        let searched = answers.contains { if case .results = $0.1 { return true }; return false }
        var s = (searched ? "The web was searched (" : "The web wasn't searched (") + answers.map { $0.1.said($0.0) }.joined(separator: "; ") + ")."
        guard searched else { return s }
        switch coords {
        case .agreed(_, let sites)?: s += " Coordinates printed on " + (sites.count == 1 ? "\(sites[0]) agree with the name list." : sites.joined(separator: " and ") + " agree.")
        case .disagreed(let n)?: s += " \(n) printed point\(n == 1 ? "" : "s") didn't agree with each other or with the name list."
        case .none?, nil: s += " No coordinates were printed in the results."
        }
        if namesPlaced == false { s += " None of the names the results gave were found on the map there." }
        return s
    }
}

/// The web step of placing a hike (0.7.6), apart from Apple's map so it can be tested with made-up answers.
public enum WebPlacing {
    public enum Outcome: Equatable, Sendable {
        /// printed coordinates agree at one spot
        case byCoords(LonLat, sites: [String])
        /// printed coordinates agree at more than one spot: hers to choose
        case several([LonLat])
        /// the spot the map or the name list gave is where the names in the results are
        case confirmed(LonLat)
        /// nothing from the web settles it: the look-up goes on with what it had (unconfirmed, a choice or nothing)
        case unsettled
    }

    /// `agreed`: the coordinate verdict's agreed spots already kept to the page's state or country. `namePoints`:
    /// where the names the results gave are on the map or the name list. `pending`: a spot found by name that still
    /// needs a second source. `within`: how near a name must be to confirm it.
    public static func decide(agreed: [(LonLat, [String])], namePoints: [LonLat], pending: LonLat?, within: Double = 5_000) -> Outcome {
        if agreed.count == 1 { return .byCoords(agreed[0].0, sites: agreed[0].1) }
        if agreed.count > 1 { return .several(agreed.map(\.0)) }
        if let p = pending, HikeLocator.agrees(p, namePoints, within: within) { return .confirmed(p) }
        return .unsettled
    }
}

/// A map search's answer that is only a town, a county or a state (its name is the place's own locality or region)
/// says nothing about where a trail is: it never counts as a source agreeing (0.7.6, the Lake Louise town case).
public enum PlaceKind {
    public static func isOnlyAPlace(name: String?, locality: String?, subArea: String?, area: String?, country: String?) -> Bool {
        guard let n = name?.lowercased().trimmingCharacters(in: .whitespaces), !n.isEmpty else { return true }
        return [locality, subArea, area, country].contains { $0?.lowercased() == n }
    }
}

/// Whether sources agree enough to trust a spot found by name (0.7.6), and which did, in words for the card.
/// Our map and the trail-name list both come from OpenStreetMap, so together they are one source.
public enum PlaceAgreement {
    public static let osm = "OpenStreetMap (your map or the trail-name list)"
    public static let apple = "Apple's map search"
    public static let web = "the web"
    public static let description = "names in the page's description"

    /// The sources that agree at the spot when they are enough, else nil: two independent sources; or one, with a
    /// title that names two or more places found together there; or one, with the description's names near it.
    public static func trusted(osm o: Bool, apple a: Bool, web w: Bool, described: Bool, titleParts: Int) -> [String]? {
        let agreed = [(o, osm), (a, apple), (w, web)].filter(\.0).map(\.1)
        if agreed.count >= 2 { return agreed }
        if agreed.count == 1 && titleParts >= 2 { return agreed + ["every name in the title, found together there"] }
        if agreed.count == 1 && described { return agreed + [description] }
        return nil
    }

    /// "OpenStreetMap (your map or the trail-name list) and Apple's map search"
    public static func said(_ sources: [String]) -> String {
        sources.count <= 1 ? (sources.first ?? "") : sources.dropLast().joined(separator: ", ") + " and " + sources.last!
    }
}

/// Several places fit a hike's name (0.7.6): each is offered as a card at that place, labeled with its town, for her
/// to pick; the pick opens as "Place not verified".
public enum PlaceChoice {
    public static let shown = 3

    public static func card(_ page: AllTrailsPage, at p: LonLat, town: String, index: Int, id: String) -> Trail {
        var t = ProbableRoute.noRouteCard(page, at: p, id: id + "-place\(index)")
        t.subtitle = "Place not verified"
        t.locality = town
        return t
    }

    public static func note(_ page: AllTrailsPage, count: Int) -> String {
        count <= shown ? "\(count) places fit its name, best supported first. Pick the one you mean; it opens as not verified."
            : "\(count) places fit its name; these are the \(shown) with the most sources agreeing. Pick the one you mean; it opens as not verified."
    }

    public static func picked(_ t: Trail, page: AllTrailsPage, of n: Int, by: String, webSaid: String) -> Trail {
        var c = t
        c.matchNote = "Place not verified: you picked this place near \(t.locality ?? "here") from \(n) places that fit \(page.name)"
            + (by.isEmpty ? "" : ", found by \(by)") + ". " + webSaid
            + " The distance and climb are AllTrails' figures, and there is no route line. Use GPX puts AllTrails' exact route on this card."
        return c
    }
}

/// The page's description as support for a spot (0.7.6): names of trails, lakes or parks near the spot that the text
/// mentions as whole words. Only names with a specific word count (not "River Trail" or "Summit"), names also found
/// at the hike's other candidate places don't, and it takes two different ones to support a spot. The text is read on
/// the phone only, never shown, kept or sent.
public enum DescriptionSupport {
    static let generic: Set<String> = ["trail", "trails", "trailhead", "loop", "path", "the", "of", "and", "to", "a", "at",
        "lake", "lakes", "river", "creek", "canyon", "peak", "mountain", "mount", "mt", "summit", "park", "spring", "springs",
        "falls", "fall", "ridge", "road", "rd", "north", "south", "east", "west", "upper", "lower", "middle", "big", "little",
        "old", "new", "main", "nature", "view", "vista", "point", "overlook", "area", "state", "national", "forest", "wash",
        "pass", "basin", "valley", "hill", "hills", "rock", "rocks", "pond", "meadow", "meadows", "cave", "spur", "connector",
        "access", "rim", "shore", "lakeshore", "campground", "picnic", "visitor", "center", "parking", "lot", "wilderness"]

    /// A name's specific words: longer than 3 letters, not generic, not in the hike's own title.
    static func specific(_ name: String, title: Set<String>) -> [String] {
        TrailMatcher.tokens(name).filter { $0.count > 3 && !generic.contains($0) && !title.contains($0) && !$0.allSatisfy(\.isNumber) }
    }

    /// The names near the spot that the text mentions, as whole words, with a specific word, and not near the other
    /// candidate places; one per specific word.
    public static func names(in text: String, near: [String], elsewhere: [String], title: String) -> [String] {
        let t = Set(TrailMatcher.tokens(title))
        let all = plain(text)
        let words = Set(all)
        let low = " " + all.joined(separator: " ") + " "
        let away = Set(elsewhere.flatMap { specific($0, title: t) })
        var seen = Set<String>(), out: [String] = []
        for n in near {
            let sp = specific(n, title: t)
            guard !sp.isEmpty, sp.allSatisfy(words.contains), !sp.contains(where: away.contains) else { continue }
            // the whole name, as words in order ("Bridal Veil Falls"), not its pieces scattered
            let phrase = " " + plain(n).filter { !["trail", "trails"].contains($0) }.joined(separator: " ") + " "
            guard low.contains(phrase), let key = sp.sorted().first, !seen.contains(key) else { continue }
            seen.insert(key); out.append(n)
        }
        return out
    }

    /// Every word of a text in order, lower case, apostrophes dropped: whole-word matching.
    static func plain(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
            .split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// Enough to support a spot: two different specific names.
    public static func supports(_ text: String, near: [String], elsewhere: [String], title: String) -> Bool {
        names(in: text, near: near, elsewhere: elsewhere, title: title).count >= 2
    }
}

public extension PlaceChoice {
    /// What a card opened at a place she picked says about it.
    static func pickedNote(town: String?, of n: Int, page: AllTrailsPage, by: String) -> String {
        "You picked this place near \(town ?? "here") from \(n) places that fit \(page.name)" + (by.isEmpty ? "." : ", found by \(by).")
    }
}




public extension WebCoords {
    /// Whether an agreed spot is tied to the walk's start: a page that prints a point there calls it the trailhead,
    /// parking or start (0.7.7). Printed coordinates of a lake, summit or viewpoint otherwise may be the destination.
    static func tiedToStart(_ p: LonLat, _ sightings: [Sighting]) -> Bool {
        sightings.contains { $0.atStart && Geo.distance($0.point, p) <= pairMaxM }
    }
    /// Start and destination are about one place: a walk of 2 km or less one way.
    static let shortOneWayM = 2_000.0
    static func isShort(_ page: AllTrailsPage) -> Bool {
        guard let mi = page.miles else { return false }
        return mi * 1_609.344 / (page.routeType == "Point to point" ? 1 : 2) <= shortOneWayM
    }
}
