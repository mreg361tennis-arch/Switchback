import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Protected Planet boundaries (WDPCA, UNEP-WCMC and IUCN): region queries, checks and phone storage.
// Kept apart from the trail data on purpose. The data may not be redistributed, so nothing here exports or
// shares it, no WDPCA data is in this repository, and the tests use made-up shapes.

/// The dataset's monthly release. Not the same thing as the day a region was downloaded.
public struct PPRelease: Codable, Hashable, Comparable, Sendable {
    public var year: Int
    public var month: Int
    public init(year: Int, month: Int) { self.year = year; self.month = month }

    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    public var label: String { "\(Self.months[month - 1]) \(year)" }
    public static func < (a: PPRelease, b: PPRelease) -> Bool { (a.year, a.month) < (b.year, b.month) }

    /// "December 2026"
    public init?(_ text: String) {
        let w = text.split(separator: " ")
        guard w.count == 2, let m = Self.months.firstIndex(of: String(w[0])), let y = Int(w[1]), (2010...2100).contains(y) else { return nil }
        self.init(year: y, month: m + 1)
    }

    /// The release in the service's item information: "Version: December 2026" in its summary and
    /// "[December 2026]" in its citation. When the two disagree the release is unknown, never a guess.
    /// (The service's document information still said October 2026 on Dec 27, 2026, so it isn't used.)
    public static func find(itemInfo data: Data) -> PPRelease? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let month = "(" + months.joined(separator: "|") + ") 20[0-9]{2}"
        func first(_ key: String, before: String) -> PPRelease? {
            guard let s = o[key] as? String, let r = s.range(of: before + month, options: .regularExpression),
                  let d = s[r].range(of: month, options: .regularExpression) else { return nil }
            return PPRelease(String(s[d]))
        }
        let version = first("snippet", before: "Version: ") ?? first("summary", before: "Version: ")
        let cited = first("accessInformation", before: "\\[")
        if let version, let cited { return version == cited ? version : nil }
        return version ?? cited
    }
}

public enum PPError: Error, Equatable {
    case offline, service(Int), badAnswer, empty, tooMany(Int), incomplete(got: Int, of: Int), badShape, wrongPlace
    case changedMidway, olderRelease, unknownRelease, shrunk(from: Int, to: Int), storage

    public var message: String {
        switch self {
        case .offline: return "No connection to Protected Planet. Try again when you're online."
        case .service: return "Protected Planet's service isn't answering right now. Try again later."
        case .badAnswer: return "Protected Planet sent an answer Switchback couldn't read."
        case .empty: return "Protected Planet lists no protected areas here."
        case .tooMany(let n): return "\(n) protected areas are too many for one download. Zoom in and save a smaller area."
        case .incomplete(let g, let n): return "Only \(g) of \(n) protected areas arrived, so nothing was saved."
        case .badShape: return "A boundary arrived damaged, so nothing was saved."
        case .wrongPlace: return "The answer was for another place, so nothing was saved."
        case .changedMidway: return "Protected Planet changed its data during the download. Try again."
        case .olderRelease: return "The service has an older release than your copy."
        case .unknownRelease: return "The service doesn't say which release this is."
        case .shrunk(let a, let b): return "The new release lists \(b) areas here instead of \(a), which looks incomplete."
        case .storage: return "Switchback couldn't write the file. Check the phone's free space."
        }
    }
}

/// west, south, east, north
public struct PPBox: Codable, Hashable, Sendable {
    public var w, s, e, n: Double
    public init(_ w: Double, _ s: Double, _ e: Double, _ n: Double) { self.w = w; self.s = s; self.e = e; self.n = n }
    public init?(_ b: [Double]) {
        guard b.count == 4, b.allSatisfy(\.isFinite), b[0] < b[2], b[1] < b[3], b[0] >= -180, b[2] <= 180, b[1] >= -90, b[3] <= 90 else { return nil }
        self.init(b[0], b[1], b[2], b[3])
    }
    public func contains(_ o: PPBox) -> Bool { w <= o.w && s <= o.s && e >= o.e && n >= o.n }
    public func meets(_ o: PPBox) -> Bool { w <= o.e && e >= o.w && s <= o.n && n >= o.s }
    public func grown(_ f: Double) -> PPBox {
        let dx = (e - w) * f, dy = (n - s) * f
        return PPBox(max(-180, w - dx), max(-90, s - dy), min(180, e + dx), min(90, n + dy))
    }
}

/// The questions asked of the service. Forms are sent as name=value pairs to the polygon layer's /query.
public enum PPQuery {
    /// Only what the map shows about a site.
    static let fields = "objectid,site_id,name_eng,name,desig_eng,iucn_cat,status_yr,mang_auth"
    public static let batch = 200
    /// One download's most sites. Southern Germany, 4 by 2.5 degrees, has 3,468 (5 MB sent, Dec 27, 2026).
    public static let maxSites = 5_000
    /// About 5 m: finer than the phone's GPS, and a third of the size of the full lines.
    public static let savedTolerance = 0.00005

    static func area(_ b: PPBox) -> [String: String] {
        ["where": "1=1", "geometry": "\(b.w),\(b.s),\(b.e),\(b.n)", "geometryType": "esriGeometryEnvelope",
         "inSR": "4326", "spatialRel": "esriSpatialRelIntersects"]
    }
    public static func count(_ b: PPBox) -> [String: String] { area(b).merging(["returnCountOnly": "true", "f": "json"]) { $1 } }
    public static func ids(_ b: PPBox) -> [String: String] { area(b).merging(["returnIdsOnly": "true", "f": "json"]) { $1 } }
    static func shapes(_ tolerance: Double) -> [String: String] {
        var q = ["outFields": fields, "outSR": "4326", "f": "geojson", "geometryPrecision": "5"]
        if tolerance > 0 { q["maxAllowableOffset"] = String(format: "%.5f", tolerance) }
        return q
    }
    public static func sites(_ ids: [Int], tolerance: Double) -> [String: String] {
        shapes(tolerance).merging(["objectIds": ids.map(String.init).joined(separator: ",")]) { $1 }
    }
    /// A page may hold fewer sites than asked for and still not be the last, so the next one starts at
    /// `offset + pageSize`, never at the number received (that repeats sites; checked Dec 27, 2026).
    public static let pageSize = 2_000
    public static func page(_ b: PPBox, tolerance: Double, offset: Int) -> [String: String] {
        area(b).merging(shapes(tolerance)) { $1 }
            .merging(["orderByFields": "objectid", "resultOffset": "\(offset)", "resultRecordCount": "\(pageSize)"]) { $1 }
    }
}

/// What to fetch for the map on screen: a box a little larger than it, with lines simplified for that zoom.
public struct PPView: Hashable, Sendable {
    public static let minZoom = 8.0
    public var box: PPBox
    public var level: Int
    public var tolerance: Double { [0.003, 0.0007, 0.0002, 0.00005][level] }

    /// nil when zoomed out too far: a whole country's boundaries are not a sensible request.
    public init?(visible: PPBox, zoom: Double) {
        guard zoom >= Self.minZoom else { return nil }
        level = min(3, Int(zoom - Self.minZoom) / 2)
        box = visible.grown(0.25)
    }
}

/// One answer's sites, checked and ready for the map.
public struct PPSites {
    public private(set) var features: [[String: Any]] = []
    public private(set) var ids: Set<Int> = []
    public private(set) var points = 0
    /// Sites that came without a usable outline (too small for the simplification asked for).
    public private(set) var shapeless: Set<Int> = []
    public var more = false

    public init() {}

    /// Reads a GeoJSON answer. The service reports its own errors inside a normal 200 answer.
    public init(answer data: Data) throws {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PPError.badAnswer }
        if let e = o["error"] as? [String: Any] { throw PPError.service((e["code"] as? NSNumber)?.intValue ?? 0) }
        guard o["type"] as? String == "FeatureCollection", let list = o["features"] as? [[String: Any]] else { throw PPError.badAnswer }
        more = (o["exceededTransferLimit"] as? NSNumber)?.boolValue
            ?? ((o["properties"] as? [String: Any])?["exceededTransferLimit"] as? NSNumber)?.boolValue ?? false
        for f in list {
            let p = f["properties"] as? [String: Any] ?? [:]
            guard let id = ((f["id"] ?? p["objectid"]) as? NSNumber)?.intValue else { throw PPError.badAnswer }
            guard let g = f["geometry"] as? [String: Any] else { shapeless.insert(id); continue }
            guard let n = Self.check(g) else { throw PPError.badShape }
            guard ids.insert(id).inserted else { continue }
            points += n
            var q: [String: Any] = ["objectid": id]
            for k in ["site_id", "desig_eng", "iucn_cat", "status_yr", "mang_auth"] { if let v = p[k], !(v is NSNull) { q[k] = v } }
            let name = [p["name_eng"], p["name"]].compactMap { $0 as? String }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            q["title"] = name ?? "Protected area"
            features.append(["type": "Feature", "id": id, "geometry": g, "properties": q])
        }
        shapeless.subtract(ids)
    }

    public mutating func add(_ o: PPSites) {
        for f in o.features {
            guard let id = (f["id"] as? NSNumber)?.intValue ?? f["id"] as? Int, ids.insert(id).inserted else { continue }
            features.append(f)
        }
        points += o.points
        shapeless.formUnion(o.shapeless)
        shapeless.subtract(ids)
        more = o.more
    }

    public func geoJSON() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features], options: [.sortedKeys])
    }

    /// Number of points when every ring is a closed ring of real coordinates, otherwise nil.
    static func check(_ g: [String: Any]) -> Int? {
        guard let polys = polygons(g), !polys.isEmpty else { return nil }
        var n = 0
        for rings in polys {
            guard !rings.isEmpty else { return nil }
            for r in rings {
                guard r.count >= 4, let a = r.first, let z = r.last, a == z else { return nil }
                for c in r {
                    guard c.count >= 2, c[0].isFinite, c[1].isFinite, abs(c[0]) <= 180.001, abs(c[1]) <= 90.001 else { return nil }
                }
                n += r.count
            }
        }
        return n
    }

    static func polygons(_ g: [String: Any]) -> [[[[Double]]]]? {
        switch g["type"] as? String {
        case "Polygon": return (g["coordinates"] as? [[[Double]]]).map { [$0] }
        case "MultiPolygon": return g["coordinates"] as? [[[[Double]]]]
        default: return nil
        }
    }

    static func box(_ g: [String: Any]) -> PPBox? {
        guard let polys = polygons(g) else { return nil }
        var b = PPBox(.infinity, .infinity, -.infinity, -.infinity)
        for c in polys.joined().joined() where c.count >= 2 {
            b.w = min(b.w, c[0]); b.e = max(b.e, c[0]); b.s = min(b.s, c[1]); b.n = max(b.n, c[1])
        }
        return b.w <= b.e ? b : nil
    }

    /// Every site's outline must reach the box that was asked for (a small margin allows for simplified lines).
    func allMeet(_ b: PPBox) -> Bool {
        let wide = PPBox(b.w - 0.01, b.s - 0.01, b.e + 0.01, b.n + 0.01)
        return features.allSatisfy { f in (f["geometry"] as? [String: Any]).flatMap(Self.box)?.meets(wide) ?? false }
    }
}

/// How the two kinds of answers are fetched; the tests use a made-up service.
public protocol PPService: Sendable {
    func query(_ q: [String: String]) async throws -> Data
    func itemInfo() async throws -> Data
}

/// Tries again when the service is busy, waiting longer each time. A cancelled request stops at once.
public enum PPRetry {
    public static func run<T>(tries: Int = 3, wait: Double = 1.5, _ f: () async throws -> T) async throws -> T {
        var k = 0
        while true {
            do { return try await f() } catch {
                k += 1
                let again: Bool
                switch error {
                case PPError.service(let c): again = c == 0 || c == 429 || c >= 500
                case PPError.offline: again = true
                default: again = false
                }
                guard again, k < tries else { throw error }
                try await Task.sleep(nanoseconds: UInt64(wait * pow(2, Double(k - 1)) * 1_000_000_000))
            }
        }
    }
}

/// What is known about one saved region. `release` is the dataset's, `downloaded` is the phone's clock.
public struct PPRegion: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var box: PPBox
    public var release: PPRelease?
    public var downloaded: Date
    public var sites: Int
    public var points: Int
    public var tolerance: Double
    public var bytes: Int = 0          // on the phone, set when read from the file

    public init(id: String, name: String, box: PPBox, release: PPRelease?, downloaded: Date, sites: Int, points: Int, tolerance: Double) {
        self.id = id; self.name = name; self.box = box; self.release = release; self.downloaded = downloaded
        self.sites = sites; self.points = points; self.tolerance = tolerance
    }

    public enum Status: Equatable { case current, outdated(PPRelease), unknown }
    public func status(latest: PPRelease?) -> Status {
        guard let latest, let release else { return .unknown }
        return release < latest ? .outdated(latest) : .current
    }
}

public enum PPDownload {
    static func number(_ d: Data, _ key: String) throws -> Any {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw PPError.badAnswer }
        if let e = o["error"] as? [String: Any] { throw PPError.service((e["code"] as? NSNumber)?.intValue ?? 0) }
        guard let v = o[key] else { throw PPError.badAnswer }
        return v
    }

    public static func count(_ b: PPBox, _ s: PPService) async throws -> Int {
        let d = try await s.query(PPQuery.count(b))
        guard let n = try (number(d, "count") as? NSNumber)?.intValue else { throw PPError.badAnswer }
        return n
    }

    /// A whole region, or an error: the list of site numbers comes first, then the shapes in batches, and every
    /// listed site must arrive. A cut-off answer is never returned as complete.
    public static func region(id: String, name: String, box: PPBox, service s: PPService, now: Date = Date(), wait: Double = 1.5,
                              progress: @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> (PPRegion, Data) {
        let release = PPRelease.find(itemInfo: try await PPRetry.run(wait: wait) { try await s.itemInfo() })
        let total = try await PPRetry.run(wait: wait) { try await count(box, s) }
        guard total > 0 else { throw PPError.empty }
        guard total <= PPQuery.maxSites else { throw PPError.tooMany(total) }
        let listed = try await PPRetry.run(wait: wait) { try number(try await s.query(PPQuery.ids(box)), "objectIds") }
        guard let raw = listed as? [NSNumber] else { throw PPError.badAnswer }
        let ids = Array(Set(raw.map(\.intValue))).sorted()
        guard ids.count == total else { throw PPError.incomplete(got: ids.count, of: total) }

        var all = PPSites()
        var k = 0
        while k < ids.count {
            try Task.checkCancellation()
            let part = Array(ids[k..<min(k + PPQuery.batch, ids.count)])
            var got = try await PPRetry.run(wait: wait) { try PPSites(answer: try await s.query(PPQuery.sites(part, tolerance: PPQuery.savedTolerance))) }
            // sites too small for the simplified lines are asked for again with their full lines
            let small = got.shapeless.sorted()
            if !small.isEmpty { got.add(try await PPRetry.run(wait: wait) { try PPSites(answer: try await s.query(PPQuery.sites(small, tolerance: 0))) }) }
            guard got.ids == Set(part) else { throw PPError.incomplete(got: all.ids.count + got.ids.intersection(part).count, of: total) }
            all.add(got)
            k += part.count
            progress(k, ids.count)
        }
        guard all.ids.count == total else { throw PPError.incomplete(got: all.ids.count, of: total) }
        guard all.allMeet(box) else { throw PPError.wrongPlace }
        // the monthly release can land while a region downloads: then its two halves wouldn't belong together
        let after = PPRelease.find(itemInfo: try await PPRetry.run(wait: wait) { try await s.itemInfo() })
        let recount = try await PPRetry.run(wait: wait) { try await count(box, s) }
        guard after == release, recount == total else { throw PPError.changedMidway }
        let meta = PPRegion(id: id, name: name, box: box, release: release, downloaded: now, sites: total, points: all.points, tolerance: PPQuery.savedTolerance)
        return (meta, try all.geoJSON())
    }

    /// Whether a fresh copy may replace the saved one.
    public static func mayReplace(_ old: PPRegion, with new: PPRegion) throws {
        guard let r = new.release else { throw PPError.unknownRelease }
        if let o = old.release, r < o { throw PPError.olderRelease }
        guard new.box == old.box else { throw PPError.wrongPlace }
        guard new.sites * 2 >= old.sites else { throw PPError.shrunk(from: old.sites, to: new.sites) }
    }

    /// Downloads a region again and swaps it in only when every check passes. On any error the old file is untouched.
    public static func update(_ old: PPRegion, store: PPStore, service: PPService, now: Date = Date(), wait: Double = 1.5,
                              progress: @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> PPRegion {
        let (new, data) = try await region(id: old.id, name: old.name, box: old.box, service: service, now: now, wait: wait, progress: progress)
        try mayReplace(old, with: new)
        return try store.save(new, geoJSON: data)
    }
}

/// Atomic on the same disk: readers see the old file or the new one.
private func swapFile(_ a: String, _ b: String) -> Bool { rename(a, b) == 0 }

/// Saved regions, one file each: a line of details, then the packed GeoJSON. One file means one rename swaps
/// both, so a crash leaves either the old region or the new one, never a mix.
public struct PPStore: Sendable {
    public let folder: URL
    let pack: @Sendable (Data) throws -> Data
    let unpack: @Sendable (Data) throws -> Data

    public init(folder: URL, pack: @escaping @Sendable (Data) throws -> Data = { $0 }, unpack: @escaping @Sendable (Data) throws -> Data = { $0 }) throws {
        self.folder = folder; self.pack = pack; self.unpack = unpack
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // a download that was cut off by the app closing
        for u in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "part" {
            try? FileManager.default.removeItem(at: u)
        }
    }

    private func file(_ id: String) -> URL { folder.appendingPathComponent(id.filter { $0.isLetter || $0.isNumber || $0 == "-" } + ".ppregion") }

    private func read(_ u: URL) throws -> (PPRegion, Data) {
        guard let d = try? Data(contentsOf: u, options: .mappedIfSafe), let nl = d.firstIndex(of: 10) else { throw PPError.storage }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard var m = try? dec.decode(PPRegion.self, from: d[d.startIndex..<nl]) else { throw PPError.storage }
        m.bytes = d.count
        return (m, Data(d[(nl + 1)...]))
    }

    public func regions() -> [PPRegion] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "ppregion" }.compactMap { try? read($0).0 }.sorted { $0.downloaded > $1.downloaded }
    }

    public func geoJSON(_ id: String) throws -> Data { try unpack(try read(file(id)).1) }

    /// Writes beside the old file, reads that back, then renames it over the old one.
    @discardableResult
    public func save(_ m: PPRegion, geoJSON: Data) throws -> PPRegion {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.sortedKeys]
        let to = file(m.id), tmp = to.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            var d = try enc.encode(m); d.append(10); d.append(try pack(geoJSON))
            try d.write(to: tmp)
        } catch { throw PPError.storage }
        let (back, packed) = try read(tmp)
        guard back.id == m.id, (try? unpack(packed)) == geoJSON, try PPSites(answer: geoJSON).ids.count == m.sites else { throw PPError.storage }
        guard swapFile(tmp.path, to.path) else { throw PPError.storage }
        return back
    }

    public func rename(_ id: String, to name: String) throws {
        let (old, packed) = try read(file(id))
        var m = old
        m.name = name
        try save(m, geoJSON: try unpack(packed))
    }

    public func delete(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }
}
