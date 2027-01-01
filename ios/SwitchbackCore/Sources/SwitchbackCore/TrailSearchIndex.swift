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
        /// A named place people hike to (Canyon, Peak, Viewpoint, Waterfall, Arch, Rock, Lake…), not a trail: it has no line.
        public var placeKind: String? = nil
        public var id: String { "\(name)|\(Int(coord.lon * 1e4))|\(Int(coord.lat * 1e4))" }
        /// "Zion National Park · Springdale, Utah", with "Canyon · " first for a place
        public var placeLine: String {
            let near = town.isEmpty ? region : "\(town), \(region)"
            return [placeKind ?? "", park, near].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        public func contains(_ p: LonLat, padDeg: Double = 0.01) -> Bool {
            box.count == 4 && p.lon >= box[0] - padDeg && p.lon <= box[2] + padDeg && p.lat >= box[1] - padDeg && p.lat <= box[3] + padDeg
        }
    }

    public private(set) var names: [String] = []
    private var lon: [Int32] = [], lat: [Int32] = [], bw: [Int32] = [], bs: [Int32] = [], be: [Int32] = [], bn: [Int32] = [], len: [Int32] = []
    private var park: [Int32] = [], town: [Int32] = [], region: [Int32] = [], kind: [UInt8] = []
    private var parks: [String] = [], towns: [String] = [], regions: [String] = [], placeKinds: [String] = []
    private var pkind: [Int32] = []
    private var foldedParks: [String] = [], foldedTowns: [String] = []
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
        let pkBase = Int32(placeKinds.count)
        var pkd = ints("pkind"); if pkd.count != n.count { pkd = [Int32](repeating: -1, count: n.count) }
        guard [lo.count, la.count, b0.count, b1.count, b2.count, b3.count, ll.count, pk.count, tw.count, rg.count, kd.count].allSatisfy({ $0 == n.count })
        else { throw CocoaError(.fileReadCorruptFile) }
        names += n
        lon += lo; lat += la; bw += b0; bs += b1; be += b2; bn += b3; len += ll
        park += pk.map { $0 + pBase }; town += tw.map { $0 + tBase }; region += rg.map { $0 + rBase }; kind += kd.map { UInt8($0) }
        pkind += pkd.map { $0 < 0 ? -1 : $0 + pkBase }; placeKinds += o["pkinds"] as? [String] ?? []
        parks += o["parks"] as? [String] ?? []; towns += o["towns"] as? [String] ?? []; regions += o["regions"] as? [String] ?? []
        foldedParks = parks.map(Search.fold); foldedTowns = towns.map(Search.fold)
        for a in o["alt"] as? [[Any]] ?? [] {
            if a.count == 2, let i = (a[0] as? NSNumber)?.intValue, let s = a[1] as? String { alts.append((base + i, s)) }
        }
        addParks(from: base)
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

    /// Words that say what kind of park it is, not which one ("State Park", "National Monument").
    static let parkWords: Set<String> = ["state", "national", "park", "parks", "monument", "recreation", "area", "preserve",
        "reserve", "forest", "wilderness", "conservation", "natural", "nature", "historic", "historical", "site", "county",
        "regional", "city", "memorial", "scenic", "wildlife", "refuge", "management", "provincial", "of", "the", "and", "de"]
    private var parkTrails: [Int: Int] = [:]      // a park's own entry: how many trails lie in it

    /// A park is a place people hike to as well ("Tent Rocks" is Kasha-Katuwe Tent Rocks National Monument, whose trails
    /// don't carry that name): one entry for each park with 2 or more trails, at the trail nearest the middle of them.
    private mutating func addParks(from base: Int) {
        let end = names.count
        var members: [Int32: [Int]] = [:]
        for i in base..<end where kind[i] != 2 && Int(park[i]) < parks.count && !parks[Int(park[i])].isEmpty {
            members[park[i], default: []].append(i)
        }
        var pk = Int32(placeKinds.firstIndex(of: "Park") ?? -1)
        if pk < 0 { placeKinds.append("Park"); pk = Int32(placeKinds.count - 1) }
        for (p, ms) in members.sorted(by: { $0.key < $1.key }) where ms.count >= 2 {
            let xs = ms.map { Double(lon[$0]) }, ys = ms.map { Double(lat[$0]) }
            let cx = xs.reduce(0, +) / Double(ms.count), cy = ys.reduce(0, +) / Double(ms.count)
            let i0 = ms.min { a, b in pow(Double(lon[a]) - cx, 2) + pow(Double(lat[a]) - cy, 2) < pow(Double(lon[b]) - cx, 2) + pow(Double(lat[b]) - cy, 2) }!
            // the box of all its trails, as distances from the entry's point (1e-4 degree; lon and lat are 1e-5)
            let w = ms.map { Double(lon[$0]) / 10 - Double(bw[$0]) }.min()!, e = ms.map { Double(lon[$0]) / 10 + Double(be[$0]) }.max()!
            let so = ms.map { Double(lat[$0]) / 10 - Double(bs[$0]) }.min()!, n = ms.map { Double(lat[$0]) / 10 + Double(bn[$0]) }.max()!
            let x0 = Double(lon[i0]) / 10, y0 = Double(lat[i0]) / 10
            func most(_ a: [Int32]) -> Int32 {
                var count: [Int32: Int] = [:]
                for k in a { count[k, default: 0] += 1 }
                var best: Int32 = a[0], n = 0
                for (k, c) in count where c > n || (c == n && k < best) { best = k; n = c }
                return best
            }
            parkTrails[names.count] = ms.count
            names.append(parks[Int(p)]); lon.append(lon[i0]); lat.append(lat[i0])
            bw.append(Int32((x0 - w).rounded(.up))); be.append(Int32((e - x0).rounded(.up)))
            bs.append(Int32((y0 - so).rounded(.up))); bn.append(Int32((n - y0).rounded(.up)))
            len.append(0); park.append(p); town.append(most(ms.map { town[$0] })); region.append(most(ms.map { region[$0] }))
            kind.append(2); pkind.append(pk)
        }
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
                   region: s(regions, region[i]), isRoute: kind[i] == 1,
                   placeKind: kind[i] == 2 ? (pkind[i] >= 0 ? s(placeKinds, pkind[i]) : "Place") : nil)
    }

    /// Places in the list (trails, named places and parks) whose name or other name has every word of `part`, in the
    /// page's state or country: a source for placing a hike (0.7.6). Park or town words alone never count.
    public func named(_ part: String, region: String?, limit: Int = 60) -> [Hit] {
        let words = Search.fold(part).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { !Search.joining.contains($0) && !$0.allSatisfy(\.isNumber) }
        guard let w0 = words.max(by: { $0.count < $1.count }), w0.count >= 3 else { return [] }
        var cand = trails(withWordStarting: w0)
        for w in words where w != w0 { cand.formIntersection(trails(withWordStarting: w)) }
        let altOf = Dictionary(alts.filter { cand.contains(Int32($0.0)) }.map { ($0.0, [$0.1]) }, uniquingKeysWith: +)
        var out: [Hit] = []
        for c in cand.sorted() {
            let i = Int(c)
            guard ([names[i]] + (altOf[i] ?? [])).contains(where: { HikeLocator.fits(part, $0) }) else { continue }
            let h = hit(i)
            guard PlaceRegion.matches(page: region, place: h.region) else { continue }
            out.append(h)
            if out.count >= limit { break }
        }
        return out
    }

    /// Trails (not places) within `m` metres of a point, nearest first: what's near a tapped place.
    public func trailsNear(_ p: LonLat, within m: Double = 3000, limit: Int = 12) -> [Hit] {
        let dLat = m / 111_000, dLon = m / (111_000 * max(0.2, cos(p.lat * .pi / 180)))
        var out: [(Int, Double)] = []
        for i in names.indices where kind[i] != 2 {
            let x = Double(lon[i]) / 1e5, y = Double(lat[i]) / 1e5
            // inside its box widened by m, then the distance to its point
            guard x + Double(be[i]) / 1e4 >= p.lon - dLon, x - Double(bw[i]) / 1e4 <= p.lon + dLon,
                  y + Double(bn[i]) / 1e4 >= p.lat - dLat, y - Double(bs[i]) / 1e4 <= p.lat + dLat else { continue }
            out.append((i, Geo.distance(p, LonLat(x, y))))
        }
        return out.sorted { $0.1 < $1.1 }.prefix(limit).map { hit($0.0) }
    }

    /// Best first, by the same score as search on our own trails: the exact name first wherever it is, then trails
    /// within 50 km of `near`, then the better match, then the nearer. A name needs every word of the query
    /// (joining words like "trail" and "to" aside). With no such name, the trails in a park whose name has them.
    public func search(_ query: String, near: LonLat, limit: Int = 40, hiding own: OwnTrails? = nil) -> [Hit] {
        let all = Search.fold(query).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                // a query of joining words alone ("trail") would list every trail: it finds nothing here
        let words = all.filter { !Search.joining.contains($0) }
        guard let first = words.max(by: { $0.count < $1.count }), first.count >= 3 || words.joined().count >= 4 else { return [] }
        // a trail whose name has a word that a query word begins; the other words may be in its park or town
        // ("Manitou Incline" is The Incline in Manitou Springs), but at least one is in its name
        let byWord = Dictionary(Set(words).map { ($0, trails(withWordStarting: $0)) }, uniquingKeysWith: { a, _ in a })
        // for each word, the parks and towns that have it (their names folded once, when the file was read)
        func having(_ list: [String], _ w: String) -> Set<Int32> {
            Set(list.indices.filter { !list[$0].isEmpty && list[$0].contains(w) }.map { Int32($0) })
        }
        let parksWith = Dictionary(Set(words).map { ($0, having(foldedParks, $0)) }, uniquingKeysWith: { a, _ in a })
        let townsWith = Dictionary(Set(words).map { ($0, having(foldedTowns, $0)) }, uniquingKeysWith: { a, _ in a })
        func inPlace(_ w: String, _ i: Int) -> Bool { parksWith[w]!.contains(park[i]) || townsWith[w]!.contains(town[i]) }
        // words no park or town has must be on the name: the candidates are the trails with all of those
        let mustName = Set(words).filter { parksWith[$0]!.isEmpty && townsWith[$0]!.isEmpty }
        var cand: Set<Int32>
        if let w0 = mustName.min(by: { byWord[$0]!.count < byWord[$1]!.count }) {
            cand = byWord[w0]!
            for w in mustName where w != w0 { cand.formIntersection(byWord[w]!) }
        } else {
            cand = []; for (_, t) in byWord { cand.formUnion(t) }
        }
        let altOf = Dictionary(alts.filter { cand.contains(Int32($0.0)) }.map { ($0.0, [$0.1]) }, uniquingKeysWith: +)
        func s(_ a: [String], _ k: Int32) -> String { Int(k) < a.count && k >= 0 ? a[Int(k)] : "" }
        var found: [(Int, Int)] = []
        for c in cand {
            let i = Int(c)
            // every word on a name, or in this trail's park or town (cheap checks before any scoring)
            let missing = words.filter { !byWord[$0]!.contains(c) }
            if !missing.allSatisfy({ inPlace($0, i) }) { continue }
            let place = s(parks, park[i]) + " " + s(towns, town[i])
            var nameScore = Search.score(query, name: names[i], place: "")
            // a park's own entry: as exact as a trail's full name when the words typed are half or more of what
            // names it ("tent rocks" for Kasha-Katuwe Tent Rocks National Monument)
            if parkTrails[i] != nil, nameScore > 0, nameScore < 100 {
                let own = Search.fold(names[i]).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                    .filter { !Self.parkWords.contains($0) }
                if words.allSatisfy({ w in own.contains { $0.hasPrefix(w) } }), 2 * words.count >= own.count {
                    nameScore = Search.score(query, name: words.joined(separator: " "), place: "")
                }
            }
            if nameScore > 0 { found.append((i, nameScore)); continue }
            let alt = altOf[i]?.map({ Search.score(query, name: $0, place: "") }).max() ?? 0
            if alt > 0 { found.append((i, alt - 1)); continue }
            // with its place: ranked below any full name match, each word on the name still counting for the order
            let withPlace = ([names[i]] + (altOf[i] ?? [])).filter { n in let f = Search.fold(n); return words.contains { f.contains($0) } }
                .map { Search.score(query, name: $0, place: place) }.max() ?? 0
            if withPlace > 0 { found.append((i, max(2, min(withPlace, 99) - 60))) }
        }
        // no trail with those words: the trails in a park with them ("Starved Rock", "Hocking Hills"), ranked after names
        if found.isEmpty {
            let hitParks = Set(parks.indices.filter { Search.score(query, name: "", place: parks[$0]) > 0 }.map { Int32($0) })
            if !hitParks.isEmpty {
                for i in park.indices where hitParks.contains(park[i]) && !parks[Int(park[i])].isEmpty { found.append((i, 1)) }
            }
        }
        // among the same name far away, the one other trails and places nearby are named after first: Zion's The Narrows
        // has The Narrows Day Hike Section and the Zion Narrows routes beside it; a saddle called The Narrows has none
        let near50 = 50_000.0
        let dist = Dictionary(found.map { ($0.0, Geo.distance(near, LonLat(Double(lon[$0.0]) / 1e5, Double(lat[$0.0]) / 1e5))) },
                              uniquingKeysWith: { a, _ in a })
        let candPts = cand.map { (Int($0), Double(lon[Int($0)]) / 1e5, Double(lat[Int($0)]) / 1e5) }
        var fame: [Int: Int] = [:]
        // (nearby: within about 5 km of it, along its whole length for a long trail)
        for (i, sc) in found where sc >= 100 && dist[i]! >= near50 {
            let x = Double(lon[i]) / 1e5, y = Double(lat[i]) / 1e5, dy = 0.045, dx = 0.045 / max(0.2, cos(y * .pi / 180))
            let w = x - Double(bw[i]) / 1e4 - dx, e = x + Double(be[i]) / 1e4 + dx
            let s = y - Double(bs[i]) / 1e4 - dy, n = y + Double(bn[i]) / 1e4 + dy
            fame[i] = parkTrails[i] ?? candPts.reduce(0) { k, p in p.0 != i && p.1 >= w && p.1 <= e && p.2 >= s && p.2 <= n ? k + 1 : k }
        }
        let ranked = found.map { (i, s) -> (Int, Int, Double) in (i, s, dist[i]!) }.sorted { a, b in
            let ea = a.1 >= 100, eb = b.1 >= 100
            if ea != eb { return ea }
            let na = a.2 < near50, nb = b.2 < near50
            if na != nb { return na }
            if a.1 != b.1 { return a.1 > b.1 }
            let fa = fame[a.0] ?? 0, fb = fame[b.0] ?? 0
            if fa != fb { return fa > fb }
            return a.2 < b.2
        }
        // trails our own data has there are hidden here (our card answers for them), before the limit, so a common
        // word near a built area still shows trails elsewhere
        // places at most a third of the list, so they never crowd out trails
        var out: [Hit] = [], places = 0
        for r in ranked where out.count < limit {
            let h = hit(r.0)
            if let own, own.has(h) { continue }
            if h.placeKind != nil { if places >= max(3, limit / 3) { continue }; places += 1 }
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
