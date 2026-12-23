import Foundation

// MARK: - TrailSplits (trails outside our own data)

/// Results from TrailSplits' trail search and area lookup (GeoJSON features with
/// properties.osm_relation_id, name, distance_m, ascent_m). Parsed loosely: fields may be missing.
public struct ExternalTrailHit: Hashable, Sendable, Identifiable {
    public var relationId: Int
    public var name: String
    public var distanceM: Double?
    public var ascentM: Double?
    public var point: LonLat?
    public var bbox: [Double]?
    public var id: Int { relationId }
    /// Long-distance routes (the Arizona Trail is 1,300 km) are too big to load as one trail.
    public var tooLong: Bool {
        guard let b = bbox, b.count == 4 else { return false }
        return Geo.distance(LonLat(b[0], b[1]), LonLat(b[2], b[3])) > 60_000
    }
}

public enum TrailSplits {
    public static let credit = "Trail from TrailSplits, © OpenStreetMap contributors"

    public static func hits(_ data: Data) -> [ExternalTrailHit] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let feats = obj["features"] as? [[String: Any]] ?? []
        return feats.compactMap { f in
            let p = f["properties"] as? [String: Any] ?? [:]
            guard let rid = (p["osm_relation_id"] as? NSNumber)?.intValue ?? (p["osm_id"] as? NSNumber)?.intValue ?? (f["id"] as? NSNumber)?.intValue,
                  let name = p["name"] as? String, !name.isEmpty else { return nil }
            var pt: LonLat?
            if let g = f["geometry"] as? [String: Any], g["type"] as? String == "Point", let c = g["coordinates"] as? [Double], c.count >= 2 {
                pt = LonLat(c[0], c[1])
            } else if let b = p["bbox"] as? [Double], b.count == 4 {
                pt = LonLat((b[0] + b[2]) / 2, (b[1] + b[3]) / 2)
            }
            return ExternalTrailHit(relationId: rid, name: name, distanceM: (p["distance_m"] as? NSNumber)?.doubleValue,
                                    ascentM: (p["ascent_m"] as? NSNumber)?.doubleValue, point: pt,
                                    bbox: (p["bbox"] as? [NSNumber])?.map(\.doubleValue))
        }
    }

    /// The relation's line parts. Part order is not walking order, so `chain` joins them.
    public static func parts(_ data: Data) -> [[LonLat]] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let g = obj["geometry"] as? [String: Any] else { return [] }
        func line(_ a: Any) -> [LonLat] { (a as? [[Double]] ?? []).compactMap { $0.count >= 2 ? LonLat($0[0], $0[1]) : nil } }
        switch g["type"] as? String {
        case "LineString": return [line(g["coordinates"] as Any)].filter { $0.count > 1 }
        case "MultiLineString": return (g["coordinates"] as? [Any] ?? []).map(line).filter { $0.count > 1 }
        default: return []
        }
    }

    /// Joins parts end to end, nearest end first, flipping parts as needed; starts from the longest part's
    /// free end. Gaps over 200 m are bridged straight (the line still shows; navigation treats it as route).
    public static func chain(_ parts: [[LonLat]]) -> [LonLat] {
        guard var rest = Optional(parts.filter { $0.count > 1 }), !rest.isEmpty else { return [] }
        rest.sort { Geo.length($0) > Geo.length($1) }
        var line = rest.removeFirst()
        // start at the end that is farther from every other part
        func nearest(_ p: LonLat) -> Double { rest.flatMap { [$0.first!, $0.last!] }.map { Geo.distance(p, $0) }.min() ?? .infinity }
        if nearest(line.first!) < nearest(line.last!) { line.reverse() }
        while !rest.isEmpty {
            let tail = line.last!
            var best = 0, flip = false, bestD = Double.infinity
            for (i, p) in rest.enumerated() {
                let a = Geo.distance(tail, p.first!), b = Geo.distance(tail, p.last!)
                if a < bestD { bestD = a; best = i; flip = false }
                if b < bestD { bestD = b; best = i; flip = true }
            }
            var p = rest.remove(at: best)
            if flip { p.reverse() }
            line += bestD < 1 ? Array(p.dropFirst()) : p
        }
        return line
    }

    /// A Trail for the app's pages and navigation. Without a profile: Naismith time, Shenandoah difficulty.
    public static func trail(hit: ExternalTrailHit, line: [LonLat], ascent: Double?) -> Trail? {
        guard line.count > 1 else { return nil }
        let len = Geo.length(line)
        let closed = Geo.distance(line.first!, line.last!) < 60
        let rtype: RouteType = closed ? .loop : .outAndBack
        let hike = rtype == .loop ? len : len * 2
        let gain = max(0, ascent ?? 0) * (rtype == .loop ? 1 : 2)
        let rating = (gain * 3.28084 * 2 * hike / 1609.344).squareRoot()
        let diff: Difficulty = rating < 50 ? .easy : rating <= 100 ? .moderate : .hard
        let minutes = HikingPace.minutes(lengthM: hike, gainM: gain)
        let lons = line.map(\.lon), lats = line.map(\.lat)
        return Trail(id: "ts-\(hit.relationId)", name: hit.name, subtitle: "From TrailSplits", source: "trailsplits",
                     parkId: nil, parkName: nil, areas: [], locality: nil, start: line[0], routeKind: "relation",
                     lengthM: hike, oneWayM: len, gainM: gain, lossM: gain, difficulty: diff, minutes: minutes,
                     routeType: rtype, maxEleM: 0, minEleM: 0, startEleM: 0, coords: line, display: [line], profile: [],
                     bbox: [lons.min()!, lats.min()!, lons.max()!, lats.max()!], downloadBytes: nil, junctions: nil,
                     landmarks: nil, parking: nil, external: "trailsplits")
    }
}

// MARK: - busyness estimate

/// A labelled estimate, never live data: how busy a popular trail tends to be by hour, from the day of the
/// week, holidays and school breaks, daylight and rain chance. Popularity 0...1 scales the whole curve.
public enum Busyness {
    public enum Level: Int, Comparable, Sendable { case quiet = 0, moderate, busy
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
        public var label: String { ["Quiet", "Moderate", "Busy"][rawValue] }
    }
    public struct Hour: Equatable, Sendable { public var hour: Int; public var level: Level; public var score: Double }

    /// US federal holidays (observed) and the Christmas–New Year and mid-March school breaks.
    public static func isHolidayOrBreak(_ d: Date, calendar: Calendar) -> Bool {
        let c = calendar.dateComponents([.year, .month, .day, .weekday], from: d)
        guard let y = c.year, let m = c.month, let day = c.day, let wd = c.weekday else { return false }
        if (m == 12 && day >= 20) || (m == 1 && day <= 3) { return true }
        if m == 3 && (8...22).contains(day) { return true }  // spring break weeks (varies by district)
        func nth(_ n: Int, _ weekday: Int, _ month: Int) -> Int {  // nth weekday (1=Sun) of month
            let first = calendar.date(from: DateComponents(year: y, month: month, day: 1))!
            let fw = calendar.component(.weekday, from: first)
            return 1 + (weekday - fw + 7) % 7 + (n - 1) * 7
        }
        func last(_ weekday: Int, _ month: Int) -> Int {
            let days = calendar.range(of: .day, in: .month, for: calendar.date(from: DateComponents(year: y, month: month, day: 1))!)!.count
            let lastDay = calendar.date(from: DateComponents(year: y, month: month, day: days))!
            let lw = calendar.component(.weekday, from: lastDay)
            return days - (lw - weekday + 7) % 7
        }
        let fixed: [(Int, Int)] = [(1, 1), (6, 19), (7, 4), (11, 11), (12, 25)]
        for (fm, fd) in fixed where fm == m {
            if day == fd { return true }
            if wd == 6 && day == fd - 1 { return true }   // Friday before a Saturday holiday
            if wd == 2 && day == fd + 1 { return true }   // Monday after a Sunday holiday
        }
        let floating = [(1, nth(3, 2, 1)), (2, nth(3, 2, 2)), (5, last(2, 5)), (9, nth(1, 2, 9)), (10, nth(2, 2, 10)), (11, nth(4, 5, 11))]
        for (fm, fd) in floating where fm == m {
            if day == fd { return true }
            if m == 11 && day == fd + 1 { return true }   // day after Thanksgiving
            if m != 11 && wd == 1 && day == fd - 1 { return true }  // Sunday of a long weekend
            if m != 11 && wd == 7 && day == fd - 2 { return true }  // Saturday of a long weekend
        }
        return false
    }

    /// Hours from sunrise to sunset. rain: chance 0...1 by hour of day, if known.
    public static func estimate(day: Date, calendar: Calendar, sunrise: Date?, sunset: Date?, popularity: Double,
                                rain: [Int: Double] = [:]) -> [Hour] {
        let wd = calendar.component(.weekday, from: day)
        let weekend = wd == 1 || wd == 7
        let holiday = isHolidayOrBreak(day, calendar: calendar)
        let dayFactor = holiday ? 1.0 : weekend ? 0.9 : (wd == 6 ? 0.6 : 0.45)
        let riseH = sunrise.map { Double(calendar.component(.hour, from: $0)) + Double(calendar.component(.minute, from: $0)) / 60 } ?? 6.5
        let setH = sunset.map { Double(calendar.component(.hour, from: $0)) + Double(calendar.component(.minute, from: $0)) / 60 } ?? 18
        var out: [Hour] = []
        for h in Int(riseH.rounded(.down))...max(Int(riseH), Int(setH.rounded(.down))) {
            let mid = Double(h) + 0.5
            // trailhead arrivals peak mid-morning; a smaller bump before sunset
            let morning = exp(-pow((mid - (riseH + 3.5)) / 2.0, 2))
            let evening = 0.45 * exp(-pow((mid - (setH - 1.5)) / 1.2, 2))
            var s = max(morning, evening) * dayFactor * (0.4 + 0.6 * max(0, min(1, popularity)))
            if let r = rain[h] { s *= 1 - 0.7 * max(0, min(1, r)) }
            let level: Level = s >= 0.55 ? .busy : s >= 0.3 ? .moderate : .quiet
            out.append(Hour(hour: h, level: level, score: s))
        }
        return out
    }

    /// A rough popularity score from what the data shows: a named public lot, a Wikipedia article,
    /// shuttle service, landmarks and length. Labelled as a guess in the app.
    public static func popularity(trail: Trail, hasWikipedia: Bool, shuttle: Bool) -> Double {
        var p = 0.25
        if let park = trail.parking, !park.name.isEmpty { p += 0.15 }
        if hasWikipedia { p += 0.2 }
        if shuttle { p += 0.3 }
        p += min(0.15, Double(trail.landmarks?.count ?? 0) * 0.05)
        if trail.lengthM < 8000 { p += 0.05 }
        return min(1, p)
    }
}

// MARK: - Sedona Shuttle

public enum SedonaShuttle {
    /// Trailheads on the free Trailhead Routes (City of Sedona release, Feb 12 2026).
    public static let trailheads = ["Cathedral Rock", "Little Horse", "Soldier Pass", "Soldiers Pass", "Dry Creek Vista", "Mescal"]
    public static let source = "City of Sedona, Feb 12 2026"
    public static let url = URL(string: "https://www.sedonashuttle.com")!

    /// The shuttle stop that serves this trail, from the names of its trail, nearest parking or trailhead.
    public static func stop(names: [String]) -> String? {
        for n in names {
            let l = n.lowercased()
            if let t = trailheads.first(where: { l.contains($0.lowercased()) }) { return t == "Soldiers Pass" ? "Soldier Pass" : t }
        }
        return nil
    }
}

// MARK: - text my hike

public enum HikeMessage {
    /// One message with the plan and a single location. Not live tracking, and it says so.
    public static func text(trail: String, start: Date, backBy: Date?, location: LonLat?, trailhead: LonLat,
                            timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.timeZone = timeZone
        f.dateFormat = "h:mm a"
        var s = "I'm hiking \(trail). Started \(f.string(from: start))"
        if let b = backBy { s += ", expect to be back by about \(f.string(from: b))" }
        s += ".\nTrailhead: https://maps.apple.com/?ll=\(fmt(trailhead.lat)),\(fmt(trailhead.lon))"
        if let l = location { s += "\nWhere I am now: https://maps.apple.com/?ll=\(fmt(l.lat)),\(fmt(l.lon))" }
        s += "\n(One location sent from Switchback, not live tracking.)"
        return s
    }
    private static func fmt(_ v: Double) -> String { String(format: "%.5f", v) }
}

// MARK: - trail description written from our own data

public enum TrailDescription {
    /// A short plain description from the trail's own numbers: length and kind, where the climb is,
    /// the steepest stretch, landmarks and the trails it meets. Everything in it comes from the map data.
    public static func make(_ t: Trail) -> String {
        var out: [String] = []
        let miles = Units.miles(t.lengthM) + (t.routeType == .outAndBack ? " (\(Units.miles(t.oneWayM)) each way)" : "")
        let kind: String
        if t.isCombo { kind = "loop joining " + list((t.combo?.parts ?? []).map(short)) }
        else if t.isCustom { kind = t.routeLabel.lowercased() + (t.id.hasPrefix("dir-") ? " route" : " route you drew") }
        else { kind = t.routeType == .outAndBack ? "out-and-back" : "loop" }
        var where_ = ""
        if let p = t.parkName, !p.isEmpty { where_ = " in \(p)" }
        if !t.cityState.isEmpty { where_ += (where_.isEmpty ? " near " : ", near ") + t.cityState }
        out.append("A \(miles) \(kind)\(where_), with \(Units.feet(t.gainM)) of climbing (\(t.difficulty.label.lowercased()), about \(Units.duration(minutes: t.minutes))).")

        let d = t.profile.map(\.distance), e = t.profile.map(\.elevation)
        if d.count > 4, let total = d.last, total > 0 {
            // where the climbing happens, by thirds of the hike as walked (out-and-back: the way out)
            var gains = [0.0, 0.0, 0.0]
            for i in 1..<d.count where e[i] > e[i - 1] {
                gains[min(2, Int(d[i] / total * 3))] += e[i] - e[i - 1]
            }
            let sum = gains.reduce(0, +)
            if sum > 15, let top = gains.indices.max(by: { gains[$0] < gains[$1] }), gains[top] / sum >= 0.5 {
                let part = ["first", "middle", "last"][top]
                let way = t.routeType == .outAndBack ? " of the way out" : ""
                out.append("Most of the climb is in the \(part) third\(way).")
            } else if sum > 15 {
                out.append("The climbing is spread through the hike.")
            } else {
                out.append("It's nearly flat.")
            }
            let g = TrailStats.maxSustainedGrade(d, e)
            if g >= 0.08 { out.append("Steepest stretch: about \(Int((g * 100).rounded()))% over 500 ft.") }
            let hi = e.max() ?? 0
            out.append("High point \(Units.feet(hi)).")
        }
        if let marks = t.landmarks, !marks.isEmpty {
            let named = marks.filter { !$0.name.isEmpty }.map(\.name)
            let unnamed = marks.filter { $0.name.isEmpty }.map { $0.kind }
            var bits = Array(named.prefix(4))
            if bits.isEmpty, let k = unnamed.first { bits = [k == "viewpoint" ? "a viewpoint" : "a \(k)"] }
            if !bits.isEmpty { out.append("Along the way: \(list(bits)).") }
        }
        let met = Array(Set((t.junctions ?? []).flatMap { j -> [String] in
            j.names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }.filter { !$0.isEmpty && $0 != t.name && !(t.combo?.parts ?? []).contains($0) })).sorted()
        if !met.isEmpty { out.append("Meets \(list(Array(met.prefix(4)).map(short)))\(met.count > 4 ? " and \(met.count - 4) more" : "").") }
        return out.joined(separator: " ")
    }

    static func short(_ s: String) -> String { s.replacingOccurrences(of: " Trail", with: "") }

    static func list(_ xs: [String]) -> String {
        switch xs.count {
        case 0: return ""
        case 1: return xs[0]
        case 2: return "\(xs[0]) and \(xs[1])"
        default: return xs.dropLast().joined(separator: ", ") + " and " + xs.last!
        }
    }
}

// MARK: - star rating read from a review page's own text

public enum PageRatingText {
    /// Google: "4.9" then the count in brackets, "(20)". AllTrails: "4.7" near "6,395 reviews"
    /// (with stars or a line break in between). nil when the page doesn't show both.
    public static func read(_ text: String) -> (rating: Double, count: Int)? {
        let patterns = [
            #"\b([1-5][.,]\d)\s*(?:stars?)?\s*\n?\s*\(([\d,.]+)\)"#,
            #"\b([1-5][.,]\d)\b[^\d]{0,60}?\b(\d{1,3}(?:,\d{3})*|\d+)\s+reviews?\b"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text),
                  let rating = Double(text[r1].replacingOccurrences(of: ",", with: ".")),
                  let count = Int(text[r2].replacingOccurrences(of: ",", with: "").replacingOccurrences(of: ".", with: ""))
            else { continue }
            return (rating, count)
        }
        return nil
    }
}

/// Decides whether a geotagged Commons photo shows the trail or its landscape. A nearby photo of a lichen,
/// a bird or a museum case is worse than no photo, so a photo has to earn its place: the trail's, park's or a
/// landmark's name, or landscape words, in its title, categories or description. Species shots (the
/// "Genus species 123456789.jpg" files iNaturalist uploads) and close-ups never pass.
public enum PhotoPick {
    static let excluded = ["lichen", "fungi", "fungus", "mushroom", "moss", "insect", "beetle", "butterfly", "moth",
                           "dragonfly", "spider", "arachnid", "bird", "aves", "lizard", "snake", "reptile", "mammal",
                           "squirrel", "rodent", "plant", "flower", "flora", "fauna", "wildflower", "taxon", "species",
                           "inaturalist", "specimen", "herbarium", "macro", "close-up", "closeup", "close up", "map of",
                           "logo", "diagram", "locator", "seal of", "flag of", "coat of arms", "museum", "interior",
                           "artifact", "pottery", "sherd", "portrait", "selfie", "car ", "vehicle", "license plate"]
    static let landscape = ["trail", "trailhead", "canyon", "mesa", "butte", "rock", "red rock", "wilderness", "view",
                            "vista", "hike", "hiking", "landscape", "mountain", "peak", "summit", "ridge", "panorama",
                            "national monument", "national forest", "national park", "sunset", "sunrise", "cliff",
                            "overlook", "desert", "creek", "valley", "spire", "arch", "cave", "pool", "pass", "formation",
                            "scenery", "sedona", "coconino", "flagstaff", "cliff dwelling", "pueblo", "ruins"]

    /// nil when the photo should not be shown; otherwise a score, higher for a better match.
    public static func score(title: String, categories: String, description: String, names: Set<String>) -> Int? {
        let bare = title.replacingOccurrences(of: "File:", with: "")
        let text = (bare + " | " + categories + " | " + description).lowercased()
        if excluded.contains(where: { text.contains($0) }) { return nil }
        // "Rusavskia elegans 263872241.jpg": two Latin-looking words and a long number
        if bare.range(of: #"^[A-Z][a-z]+ [a-z]{3,}( [a-z]+)? \d{5,}\.(jpe?g|png)$"#, options: .regularExpression) != nil { return nil }
        let lower = bare.lowercased()
        guard lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".png") else { return nil }
        let cleaned: [Character] = text.map { (ch: Character) -> Character in ch.isLetter || ch.isNumber ? ch : " " }
        let words: Set<String> = Set(String(cleaned).split(separator: " ").map { String($0) })
        var s = 0
        if !names.isEmpty && !names.isDisjoint(with: words) { s += 3 }
        if landscape.contains(where: { text.contains($0) }) { s += 2 }
        return s >= 2 ? s : nil
    }
}
