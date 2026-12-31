import Foundation

/// Trail names across whole states and countries, for search beyond the squares we built (0.7.5, Dec 30).
/// One entry per trail (its pieces of one name joined where they lie within 1 km); the same name in two places
/// is two entries, told apart by park, town and state. Built on GitHub from OpenStreetMap extracts (ci/search).
public struct TrailSearchIndex: Sendable {
    public struct Hit: Hashable, Identifiable, Sendable {
        public var name: String
        public var coord: LonLat
        public var box: [Double]          // minLon, minLat, maxLon, maxLat
        public var lengthM: Double        // all its pieces together, as mapped (not a walk)
        public var park: String
        public var town: String
        public var region: String         // a state, "Utah / Arizona" across a line, or a country
        public var isRoute: Bool          // a named hiking route (Appalachian Trail, Pennine Way)
        public var id: String { "\(name)|\(Int(coord.lon * 1e4))|\(Int(coord.lat * 1e4))" }
        /// "Zion National Park · Springdale, Utah"
        public var placeLine: String {
            let near = town.isEmpty ? region : "\(town), \(region)"
            return [park, near].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        public func contains(_ p: LonLat, padDeg: Double = 0.01) -> Bool {
            box.count == 4 && p.lon >= box[0] - padDeg && p.lon <= box[2] + padDeg && p.lat >= box[1] - padDeg && p.lat <= box[3] + padDeg
        }
    }

    public private(set) var names: [String] = []
    private var lon: [Int32] = [], lat: [Int32] = [], bw: [Int32] = [], bs: [Int32] = [], be: [Int32] = [], bn: [Int32] = [], len: [Int32] = []
    private var park: [Int32] = [], town: [Int32] = [], region: [Int32] = [], kind: [UInt8] = []
    private var parks: [String] = [], towns: [String] = [], regions: [String] = []
    private var alts: [(Int, String)] = []
    /// every word of every name (and other name), sorted, with the trails that have it: a typed word finds the
    /// words it begins in a few steps, so a keystroke never reads all the names
    private var wordList: [String] = []
    private var wordTrails: [[Int32]] = []
    public var count: Int { names.count }

    public init() {}

    /// From the file's JSON (already inflated). Several files (the US, other countries) add together.
    public mutating func add(json data: Data) throws {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let n = o["name"] as? [String] else { throw CocoaError(.fileReadCorruptFile) }
        func ints(_ k: String) -> [Int32] { (o[k] as? [NSNumber] ?? []).map { Int32(truncating: $0) } }
        let base = names.count, pBase = Int32(parks.count), tBase = Int32(towns.count), rBase = Int32(regions.count)
        let lo = ints("lon"), la = ints("lat"), b0 = ints("bw"), b1 = ints("bs"), b2 = ints("be"), b3 = ints("bn"), ll = ints("len")
        let pk = ints("park"), tw = ints("town"), rg = ints("region"), kd = ints("kind")
        guard [lo.count, la.count, b0.count, b1.count, b2.count, b3.count, ll.count, pk.count, tw.count, rg.count, kd.count].allSatisfy({ $0 == n.count })
        else { throw CocoaError(.fileReadCorruptFile) }
        names += n
        lon += lo; lat += la; bw += b0; bs += b1; be += b2; bn += b3; len += ll
        park += pk.map { $0 + pBase }; town += tw.map { $0 + tBase }; region += rg.map { $0 + rBase }; kind += kd.map { UInt8($0) }
        parks += o["parks"] as? [String] ?? []; towns += o["towns"] as? [String] ?? []; regions += o["regions"] as? [String] ?? []
        for a in o["alt"] as? [[Any]] ?? [] {
            if a.count == 2, let i = (a[0] as? NSNumber)?.intValue, let s = a[1] as? String { alts.append((base + i, s)) }
        }
        var byWord: [String: [Int32]] = [:]
        for (w, ids) in zip(wordList, wordTrails) { byWord[w] = ids }
        func addWords(_ text: String, _ i: Int) {
            for w in Search.fold(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where !Search.joining.contains(String(w)) {
                byWord[String(w), default: []].append(Int32(i))
            }
        }
        for i in base..<names.count { addWords(names[i], i) }
        for (i, a) in alts where i >= base { addWords(a, i) }
        wordList = byWord.keys.sorted()
        wordTrails = wordList.map { byWord[$0]! }
    }

    /// The trails with a word that begins with `w`.
    private func trails(withWordStarting w: String) -> Set<Int32> {
        var lo = 0, hi = wordList.count
        while lo < hi { let m = (lo + hi) / 2; if wordList[m] < w { lo = m + 1 } else { hi = m } }
        var out = Set<Int32>()
        var k = lo
        while k < wordList.count, wordList[k].hasPrefix(w) { out.formUnion(wordTrails[k]); k += 1 }
        return out
    }

    public func hit(_ i: Int) -> Hit {
        let c = LonLat(Double(lon[i]) / 1e5, Double(lat[i]) / 1e5)
        // the box is kept as distances from the point, rounded up
        let box = [c.lon - Double(bw[i]) / 1e4, c.lat - Double(bs[i]) / 1e4, c.lon + Double(be[i]) / 1e4, c.lat + Double(bn[i]) / 1e4]
        func s(_ a: [String], _ k: Int32) -> String { Int(k) < a.count ? a[Int(k)] : "" }
        return Hit(name: names[i], coord: c, box: box, lengthM: Double(len[i]), park: s(parks, park[i]), town: s(towns, town[i]),
                   region: s(regions, region[i]), isRoute: kind[i] == 1)
    }

    /// Best first, by the same score as search on our own trails: the exact name first wherever it is, then trails
    /// within 50 km of `near`, then the better match, then the nearer. A name needs every word of the query
    /// (joining words like "trail" and "to" aside). With no such name, the trails in a park whose name has them.
    public func search(_ query: String, near: LonLat, limit: Int = 40, hiding own: OwnTrails? = nil) -> [Hit] {
        let all = Search.fold(query).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                // a query of joining words alone ("trail") would list every trail: it finds nothing here
        let words = all.filter { !Search.joining.contains($0) }
        guard let first = words.max(by: { $0.count < $1.count }), first.count >= 3 || words.joined().count >= 4 else { return [] }
        var cand = trails(withWordStarting: first)
        for w in words where w != first && cand.count > 2000 { cand.formIntersection(trails(withWordStarting: w)) }
        let altOf = Dictionary(alts.filter { cand.contains(Int32($0.0)) }.map { ($0.0, [$0.1]) }, uniquingKeysWith: +)
        var found: [(Int, Int)] = []
        for c in cand {
            let i = Int(c)
            let s = Search.score(query, name: names[i], place: "")
            if s > 0 { found.append((i, s)); continue }
            if let a = altOf[i]?.map({ Search.score(query, name: $0, place: "") }).max(), a > 0 { found.append((i, a - 1)) }
        }
        // no trail with those words: the trails in a park with them ("Starved Rock", "Hocking Hills"), ranked after names
        if found.isEmpty {
            let hitParks = Set(parks.indices.filter { Search.score(query, name: "", place: parks[$0]) > 0 }.map { Int32($0) })
            if !hitParks.isEmpty {
                for i in park.indices where hitParks.contains(park[i]) && !parks[Int(park[i])].isEmpty { found.append((i, 1)) }
            }
        }
        let ranked = found.map { (i, s) -> (Int, Int, Double) in
            (i, s, Geo.distance(near, LonLat(Double(lon[i]) / 1e5, Double(lat[i]) / 1e5)))
        }.sorted { a, b in
            let ea = a.1 >= 100, eb = b.1 >= 100
            if ea != eb { return ea }
            let na = a.2 < 50_000, nb = b.2 < 50_000
            if na != nb { return na }
            if a.1 != b.1 { return a.1 > b.1 }
            return a.2 < b.2
        }
        // trails our own data has there are hidden here (our card answers for them), before the limit, so a common
        // word near a built area still shows trails elsewhere
        var out: [Hit] = []
        for r in ranked where out.count < limit {
            let h = hit(r.0)
            if let own, own.has(h) { continue }
            out.append(h)
        }
        return out
    }
}

/// The trails in Switchback's own data (built squares and regions), by name and place: a search result is hidden
/// only where our data has a trail of that name at that place, never for being inside a square's box (a square is a
/// rectangle filled from one state, so the next state's side of it, and trails our data lacks, would vanish).
public struct OwnTrails: Sendable {
    private var byKey: [String: [LonLat]] = [:]
    public init(_ items: [(name: String, at: LonLat)]) {
        for (n, p) in items { let k = Self.key(n); if !k.isEmpty { byKey[k, default: []].append(p) } }
    }
    /// "Peralta Trail #102" and "Peralta Trail" read the same: case, accents, "trail", "the" and trail numbers aside.
    public static func key(_ name: String) -> String {
        Search.fold(name).split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { !["trail", "trails", "the", "tr", "trl"].contains($0) && !$0.allSatisfy(\.isNumber) }
            .joined(separator: " ")
    }
    /// Ours has it: a trail of the same name within 3 km of the result's point, or inside its box widened by 1 km.
    public func has(_ h: TrailSearchIndex.Hit) -> Bool {
        guard let ps = byKey[Self.key(h.name)] else { return false }
        return ps.contains { Geo.distance($0, h.coord) <= 3000 || h.contains($0, padDeg: 0.01) }
    }
}
