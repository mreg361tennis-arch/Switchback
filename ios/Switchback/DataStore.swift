import Foundation
import SwiftUI
import SwitchbackCore

struct RegionIndexEntry: Codable, Hashable {
    var id: String
    var name: String
    var bbox: [Double]
    var bundle: String
    var bundleSha1: String
    var trailCount: Int
    var builtAt: String

    enum CodingKeys: String, CodingKey {
        case id, name, bbox, bundle
        case bundleSha1 = "bundle_sha1", trailCount = "trail_count", builtAt = "built_at"
    }
}

struct RegionIndex: Codable { var schema: Int; var regions: [RegionIndexEntry] }

struct RecordedHike: Codable, Identifiable, Hashable {
    var id: UUID
    var trailId: String?
    var name: String
    var start: Date
    var end: Date
    var distanceM: Double
    var movingSeconds: Double
    var gainM: Double
    var lossM: Double
    var path: [LonLat]
    var offRouteAlerts: Int? = nil
    /// Battery level (0 to 1) when the hike started and finished, to check real drain after a walk.
    var batteryStart: Float? = nil
    var batteryEnd: Float? = nil
}

enum PinKind: String, Codable, CaseIterable {
    case car, water, steep, photo, note
    var symbol: String {
        switch self {
        case .car: return "car.fill"
        case .water: return "drop.fill"
        case .steep: return "exclamationmark.triangle.fill"
        case .photo: return "camera.fill"
        case .note: return "note.text"
        }
    }
    var label: String {
        switch self {
        case .car: return "Car parked here"
        case .water: return "Water"
        case .steep: return "Steep spot"
        case .photo: return "Photo spot"
        case .note: return "Note"
        }
    }
}

/// A pin dropped during a hike. Kept on the phone and shown on every map, online or off.
struct UserPin: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: PinKind
    var note: String
    var coord: LonLat
    var created: Date
    var trailId: String?
}

/// The user's own review of a trail, kept only on the phone.
struct MyReview: Codable, Identifiable, Hashable {
    var id = UUID()
    var trailId: String
    var date: Date
    var stars: Int
    var notes: String
    var photos: [String] = []   // file names in the review-photos folder
}

/// A trail from TrailSplits, kept at most 30 days (their caching terms).
struct ExternalTrail: Codable {
    var trail: Trail
    var fetched: Date
}

@MainActor
final class DataStore: ObservableObject {
    @Published private(set) var trails: [Trail] = []
    @Published private(set) var parks: [Park] = []
    @Published private(set) var regions: [RegionIndexEntry] = []
    @Published private(set) var tileStats: TileStats?
    @Published private(set) var regionInfos: [RegionInfo] = []
    @Published private(set) var status: String = "Loading trails…"
    @Published var savedIds: Set<String> = [] { didSet { saveSaved() } }
    @Published private(set) var hikes: [RecordedHike] = []
    @Published private(set) var pins: [UserPin] = []
    @Published private(set) var myReviews: [MyReview] = []
    @Published private(set) var external: [String: ExternalTrail] = [:]
    /// Trails opened most recently, newest first (at most 30).
    @Published private(set) var recentIds: [String] = []
    /// Routes drawn or extended on the phone. Kept on the phone, work offline.
    @Published private(set) var myRoutes: [Trail] = []
    /// Builds routes on the trail network shipped with the data (nil until the data has a network).
    private(set) var routeBuilder: RouteBuilder?
    /// Named peaks, viewpoints, springs, waterfalls, arches and trailheads from the trail data.
    @Published private(set) var places: [Place] = []
    /// The user's pins, as places to get directions to or from.
    var savedPlaces: [Place] {
        pins.map { Place(name: $0.note.isEmpty ? $0.kind.label : $0.note, kind: "saved", coord: $0.coord) }
    }
    private var bundleTrails: [Trail] = []
    /// Suggested out-and-backs to landmarks ("Cathedral Rock via Baldwin"): open by id, listed in Directions
    /// and map taps, never in Explore's list or the trail count.
    private(set) var vias: [Trail] = []

    private(set) var trailById: [String: Trail] = [:]
    private(set) var parkById: [String: Park] = [:]
    private let fm = FileManager.default

    private var dir: URL {
        let d = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Switchback", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    init() {
        savedIds = Set(UserDefaults.standard.stringArray(forKey: "savedTrailIds") ?? [])
        recentIds = UserDefaults.standard.stringArray(forKey: "recentTrailIds") ?? []
        if let d = try? Data(contentsOf: pinsURL), let p = try? JSONDecoder().decode([UserPin].self, from: d) { pins = p }
        if let d = try? Data(contentsOf: routesURL), let r = try? JSONDecoder().decode([Trail].self, from: d) { myRoutes = r }
        loadHikes()
        // a hike that was being recorded when the app last closed (crash, battery, iOS): keep what was walked
        if var cut = HikeCheckpoint.load() {
            if !hikes.contains(where: { $0.id == cut.id }) {
                cut.name += " (stopped early)"
                hikes.insert(cut, at: 0)
                writeHikes()
            }
            HikeCheckpoint.clear()
        }
        if let d = try? Data(contentsOf: reviewsURL), let r = try? JSONDecoder().decode([MyReview].self, from: d) { myReviews = r }
        if let d = try? Data(contentsOf: externalURL), let e = try? JSONDecoder().decode([String: ExternalTrail].self, from: d) {
            external = e.filter { Date().timeIntervalSince($0.value.fetched) < 30 * 86_400 }
            if external.count != e.count { saveExternal() }
        }
    }

    private func saveSaved() { UserDefaults.standard.set(Array(savedIds), forKey: "savedTrailIds") }

    /// Old ids of merged duplicate listings point to the trail kept.
    private(set) var aliases: [String: String] = [:]
    func trail(_ id: String) -> Trail? {
        if id.hasSuffix(Trail.reverseSuffix) { return trail(String(id.dropLast(Trail.reverseSuffix.count)))?.reversed() }
        return trailById[id] ?? aliases[id].flatMap { trailById[$0] } ?? external[id]?.trail
    }
    var loops: [Trail] { bundleTrails.filter(\.isCombo) }
    /// The suggested hikes to a landmark, best first as the data lists them.
    func vias(to name: String) -> [Trail] { vias.filter { $0.viaTo == name } }

    /// The trails a loop is made of (up to three), for their photos and ratings.
    func parts(of t: Trail) -> [Trail] {
        (t.combo?.parts ?? []).prefix(3).compactMap { n in trails.first { $0.name == n && !$0.isCombo && !$0.isCustom } }
    }
    func park(_ id: String) -> Park? { parkById[id] }
    func trails(in park: Park) -> [Trail] { park.trailIds.compactMap { trailById[$0] } }
    func viewed(_ t: Trail) {
        recentIds.removeAll { $0 == t.id }
        recentIds.insert(t.id, at: 0)
        if recentIds.count > 30 { recentIds.removeLast(recentIds.count - 30) }
        UserDefaults.standard.set(recentIds, forKey: "recentTrailIds")
    }
    var recentTrails: [Trail] { recentIds.compactMap { trail($0) } }
    var savedTrails: [Trail] { trails.filter { savedIds.contains($0.id) } + external.values.map(\.trail).filter { savedIds.contains($0.id) } }

    func isSaved(_ t: Trail) -> Bool { savedIds.contains(t.id) }
    func toggleSaved(_ t: Trail) { if savedIds.contains(t.id) { savedIds.remove(t.id) } else { savedIds.insert(t.id) } }

    // MARK: loading

    func load() async {
        loadLocal()
        await refresh()
    }

    /// Cached copies first (works offline), then the copies shipped inside the app.
    private func loadLocal() {
        var bundles: [RegionBundle] = []
        let cached = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for url in cached where url.lastPathComponent.hasPrefix("region-") && url.pathExtension == "json" {
            if let d = try? Data(contentsOf: url), let b = try? RegionBundle.decode(d) { bundles.append(b) }
        }
        if bundles.isEmpty, let shipped = Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil) {
            for url in shipped where url.lastPathComponent.hasPrefix("region-") {
                if let d = try? Data(contentsOf: url), let b = try? RegionBundle.decode(d) { bundles.append(b) }
            }
        }
        apply(bundles)
    }

    private func apply(_ bundles: [RegionBundle]) {
        var ts: [Trail] = [], ps: [Park] = []
        for b in bundles { ts += b.trails; ps += b.parks; tileStats = b.tiles ?? tileStats }
        regionInfos = bundles.map(\.region)
        vias = ts.filter(\.isVia)
        ts.removeAll(where: \.isVia)
        bundleTrails = ts
        let named: [Place] = bundles.flatMap { (b: RegionBundle) -> [Place] in b.places ?? [] }
        var heads: [Place] = []
        for b in bundles {
            for th in b.trailheads {
                guard let n = th.name else { continue }
                if !named.contains(where: { $0.name == n && $0.kind == "trailhead" }) {
                    heads.append(Place(name: n, kind: "trailhead", coord: th.coord))
                }
            }
        }
        places = named + heads
        if let net = bundles.first(where: { $0.network != nil })?.network {
            routeBuilder = RouteBuilder(network: net, trails: ts)
        }
        ts += myRoutes
        trails = ts.sorted { $0.name < $1.name }
        parks = ps.sorted { $0.trailIds.count > $1.trailIds.count }
        trailById = Dictionary((ts + vias).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        parkById = Dictionary(ps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        aliases = bundles.reduce(into: [:]) { m, b in for (k, v) in b.aliases ?? [:] { m[k] = v } }
        // anything saved or viewed under a merged listing moves to the trail kept
        if savedIds.contains(where: { aliases[$0] != nil }) { savedIds = Set(savedIds.map { aliases[$0] ?? $0 }) }
        if recentIds.contains(where: { aliases[$0] != nil }) {
            var seen = Set<String>()
            recentIds = recentIds.map { aliases[$0] ?? $0 }.filter { seen.insert($0).inserted }
        }
        // and so do her own reviews, recorded hikes and the AllTrails figures kept for it
        if myReviews.contains(where: { aliases[$0.trailId] != nil }) {
            for i in myReviews.indices { if let n = aliases[myReviews[i].trailId] { myReviews[i].trailId = n } }
            saveReviews()
        }
        if hikes.contains(where: { $0.trailId.flatMap { aliases[$0] } != nil }) {
            for i in hikes.indices { if let t = hikes[i].trailId, let n = aliases[t] { hikes[i].trailId = n } }
            writeHikes()
        }
        let d = UserDefaults.standard
        for key in d.dictionaryRepresentation().keys {
            var id = "", head = "", tail = ""
            if key.hasPrefix("alltrailsFigures-") { head = "alltrailsFigures-"; id = String(key.dropFirst(head.count)) }
            else if key.hasPrefix("summary-"), let dash = key.lastIndex(of: "-"), dash > key.index(key.startIndex, offsetBy: 8) {
                head = "summary-"; id = String(key[key.index(key.startIndex, offsetBy: 8)..<dash]); tail = String(key[dash...])
            }
            if let n = aliases[id], d.object(forKey: head + n + tail) == nil { d.set(d.object(forKey: key), forKey: head + n + tail) }
        }
        status = trails.isEmpty ? "No trail data yet. Connect to the internet once to load it." : "\(trails.count) trails"
    }

    /// Fetch the region list and any bundle that changed.
    func refresh() async {
        if Config.isOfflineTest { return }
        var req = URLRequest(url: Config.regionsIndexURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let index = try? JSONDecoder().decode(RegionIndex.self, from: data) else { return }
        regions = index.regions
        var changed = false
        for r in index.regions {
            let local = dir.appendingPathComponent("region-\(r.id).json")
            let shaKey = "bundleSha1-\(r.id)"
            if fm.fileExists(atPath: local.path), UserDefaults.standard.string(forKey: shaKey) == r.bundleSha1 { continue }
            var breq = URLRequest(url: Config.siteURL.appendingPathComponent(r.bundle), timeoutInterval: 120)
            breq.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
            guard let (bd, br) = try? await URLSession.shared.data(for: breq),
                  (br as? HTTPURLResponse)?.statusCode == 200,
                  (try? RegionBundle.decode(bd)) != nil else { continue }
            try? bd.write(to: local, options: .atomic)
            UserDefaults.standard.set(r.bundleSha1, forKey: shaKey)
            changed = true
        }
        if changed || trails.isEmpty { loadLocal() }
    }

    // MARK: my routes

    private var routesURL: URL { dir.appendingPathComponent("routes.json") }

    func saveRoute(_ t: Trail) {
        myRoutes.removeAll { $0.id == t.id }
        myRoutes.insert(t, at: 0)
        persistRoutes()
    }

    func deleteRoute(_ t: Trail) {
        let id = t.isReversed ? String(t.id.dropLast(Trail.reverseSuffix.count)) : t.id
        myRoutes.removeAll { $0.id == id }
        savedIds.remove(id)
        persistRoutes()
    }

    private func persistRoutes() {
        if let d = try? JSONEncoder().encode(myRoutes) { try? d.write(to: routesURL, options: .atomic) }
        var ts = bundleTrails + myRoutes
        ts.sort { $0.name < $1.name }
        trails = ts
        trailById = Dictionary((ts + vias).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Spreadsheet of every ready-made loop, to share or keep.
    func loopsCSV() -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var rows = ["Name,Miles,Gain (ft),Difficulty,Est. time (min),Trails,Start latitude,Start longitude"]
        for t in loops.sorted(by: { $0.name < $1.name }) {
            rows.append([q(t.name), String(format: "%.1f", t.lengthM / 1609.344), String(format: "%.0f", t.gainM * 3.28084),
                         t.difficulty.label, "\(t.minutes)", q((t.combo?.parts ?? []).joined(separator: "; ")),
                         String(format: "%.5f", t.start.lat), String(format: "%.5f", t.start.lon)].joined(separator: ","))
        }
        return rows.joined(separator: "\n")
    }

    // MARK: pins

    private var pinsURL: URL { dir.appendingPathComponent("pins.json") }
    func addPin(_ p: UserPin) { pins.append(p); savePins() }
    func deletePin(_ p: UserPin) { pins.removeAll { $0.id == p.id }; savePins() }
    private func savePins() { try? JSONEncoder().encode(pins).write(to: pinsURL, options: .atomic) }

    // MARK: recorded hikes

    private var hikesURL: URL { dir.appendingPathComponent("hikes.json") }

    /// false when hikes.json exists but couldn't be read: nothing is written over it then (a copy is kept
    /// beside it), so one bad read can't wipe every recorded hike.
    private var hikesReadable = true

    private func loadHikes() {
        guard let d = try? Data(contentsOf: hikesURL) else { return }
        if let h = try? JSONDecoder().decode([RecordedHike].self, from: d) {
            hikes = h.sorted { $0.start > $1.start }
        } else {
            hikesReadable = false
            let keep = dir.appendingPathComponent("hikes-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? fm.copyItem(at: hikesURL, to: keep)
        }
    }

    private func writeHikes() {
        guard let d = try? JSONEncoder().encode(hikes) else { return }
        if !hikesReadable {
            // the old file is kept as a copy; from now on the list on screen is what's saved
            hikesReadable = true
        }
        try? d.write(to: hikesURL, options: .atomic)
    }

    func addHike(_ h: RecordedHike) {
        hikes.removeAll { $0.id == h.id }
        hikes.insert(h, at: 0)
        writeHikes()
        HikeCheckpoint.clear()
    }

    // MARK: a hike in progress, saved as it goes



    func deleteHike(_ h: RecordedHike) {
        hikes.removeAll { $0.id == h.id }
        writeHikes()
    }

    // MARK: my reviews

    private var reviewsURL: URL { dir.appendingPathComponent("my-reviews.json") }
    var reviewPhotosDir: URL {
        let d = dir.appendingPathComponent("review-photos", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func reviews(for trailId: String) -> [MyReview] { myReviews.filter { $0.trailId == trailId }.sorted { $0.date > $1.date } }
    func addReview(_ r: MyReview) { myReviews.append(r); saveReviews() }
    func deleteReview(_ r: MyReview) {
        for f in r.photos { try? fm.removeItem(at: reviewPhotosDir.appendingPathComponent(f)) }
        myReviews.removeAll { $0.id == r.id }
        saveReviews()
    }
    private func saveReviews() { try? JSONEncoder().encode(myReviews).write(to: reviewsURL, options: .atomic) }

    // MARK: TrailSplits trails

    private var externalURL: URL { dir.appendingPathComponent("external-trails.json") }
    func addExternal(_ t: Trail) { external[t.id] = ExternalTrail(trail: t, fetched: Date()); saveExternal() }
    private func saveExternal() { try? JSONEncoder().encode(external).write(to: externalURL, options: .atomic) }
}


/// The hike being recorded, written to disk every 20 seconds and at each pause, so a crash, a dead battery or
/// iOS closing the app doesn't lose it. Cleared when the hike is finished or discarded.
enum HikeCheckpoint {
    static var url: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Switchback", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("hike-in-progress.json")
    }
    static func save(_ h: RecordedHike) {
        if let d = try? JSONEncoder().encode(h) { try? d.write(to: url, options: .atomic) }
    }
    static func load() -> RecordedHike? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(RecordedHike.self, from: $0) }
    }
    static func clear() { try? FileManager.default.removeItem(at: url) }
}

// MARK: backup of everything she made, in one file

struct BackupFile: Codable {
    var version = 1
    var made: Date
    var hikes: [RecordedHike]
    var pins: [UserPin]
    var routes: [Trail]
    var reviews: [MyReview]
    var saved: [String]
    var recent: [String]
    var external: [String: ExternalTrail]
    /// The app's settings and per-trail notes (AllTrails figures, summaries), as a property list. Keys in the
    /// Keychain (OpenRouter, NPS) are not in it.
    var settings: Data?
    /// Review photos, by file name.
    var photos: [String: Data]
}

extension DataStore {
    /// Writes everything to one file to keep in Files, iCloud Drive or a message to herself.
    func makeBackup() throws -> URL {
        var photos: [String: Data] = [:]
        for r in myReviews { for f in r.photos { photos[f] = try? Data(contentsOf: reviewPhotosDir.appendingPathComponent(f)) } }
        var settings: Data? = nil
        if let id = Bundle.main.bundleIdentifier, let d = UserDefaults.standard.persistentDomain(forName: id) {
            settings = try? PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0)
        }
        let b = BackupFile(made: Date(), hikes: hikes, pins: pins, routes: myRoutes, reviews: myReviews,
                           saved: Array(savedIds), recent: recentIds, external: external, settings: settings, photos: photos)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Switchback backup \(f.string(from: Date())).json")
        try JSONEncoder().encode(b).write(to: url, options: .atomic)
        return url
    }

    /// Adds what a backup holds to what's on the phone. Nothing on the phone is replaced or removed.
    /// Returns a line saying what was added.
    func restore(from url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let b = try JSONDecoder().decode(BackupFile.self, from: Data(contentsOf: url))
        let newHikes = b.hikes.filter { h in !hikes.contains { $0.id == h.id } }
        let newPins = b.pins.filter { p in !pins.contains { $0.id == p.id } }
        let newRoutes = b.routes.filter { r in !myRoutes.contains { $0.id == r.id } }
        let newReviews = b.reviews.filter { r in !myReviews.contains { $0.id == r.id } }
        hikes = (hikes + newHikes).sorted { $0.start > $1.start }
        writeHikes()
        pins += newPins; savePins()
        myRoutes += newRoutes
        persistRoutes()
        try? fm.createDirectory(at: reviewPhotosDir, withIntermediateDirectories: true)
        for (name, data) in b.photos where !fm.fileExists(atPath: reviewPhotosDir.appendingPathComponent(name).path) {
            try? data.write(to: reviewPhotosDir.appendingPathComponent(name))
        }
        myReviews += newReviews; saveReviews()
        savedIds.formUnion(b.saved)
        for (k, v) in b.external where external[k] == nil { external[k] = v }
        saveExternal()
        if let s = b.settings, let d = try? PropertyListSerialization.propertyList(from: s, format: nil) as? [String: Any] {
            let ud = UserDefaults.standard
            for (k, v) in d where ud.object(forKey: k) == nil { ud.set(v, forKey: k) }
        }
        return "Added \(newHikes.count) hike\(newHikes.count == 1 ? "" : "s"), \(newReviews.count) review\(newReviews.count == 1 ? "" : "s"), "
            + "\(newRoutes.count) route\(newRoutes.count == 1 ? "" : "s") and \(newPins.count) pin\(newPins.count == 1 ? "" : "s")."
    }
}
