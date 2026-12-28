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
    /// An area square, kept in a GitHub release and loaded only when she looks at it or searches for it.
    var onDemand: Bool? = nil
    var bundleBytes: Int? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, bbox, bundle
        case bundleSha1 = "bundle_sha1", trailCount = "trail_count", builtAt = "built_at"
        case onDemand = "on_demand", bundleBytes = "bundle_bytes"
    }
    var bundleURL: URL { bundle.hasPrefix("https://") ? URL(string: bundle)! : Config.siteURL.appendingPathComponent(bundle) }
    func overlaps(_ b: [Double]) -> Bool {
        bbox.count == 4 && b.count == 4 && bbox[0] <= b[2] && b[0] <= bbox[2] && bbox[1] <= b[3] && b[1] <= bbox[3]
    }
    func contains(_ p: LonLat) -> Bool {
        bbox.count == 4 && p.lon >= bbox[0] && p.lon <= bbox[2] && p.lat >= bbox[1] && p.lat <= bbox[3]
    }
}

/// A trail or place name in an area square, for search before the square is loaded.
struct AreaName: Identifiable, Hashable {
    var name: String
    var kind: String          // trail, loop, via, or a place kind (peak, viewpoint, trailhead…)
    var coord: LonLat
    var areaId: String
    var trailId: String       // "" for a place
    var subtitle: String
    var id: String { trailId.isEmpty ? "\(areaId)|\(name)|\(coord.lon)" : trailId }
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
    /// cards whose web check is still running behind them
    @Published var webChecking: Set<String> = []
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
    /// Routes opened from .gpx files (AllTrails exports and others), newest first. Kept on the phone only.
    @Published private(set) var imports: [Trail] = []
    /// Her own versions of our trails (a GPX file's line, her name), by trail id.
    @Published private(set) var overrides: [String: Trail] = [:]
    /// Builds routes on the trail network shipped with the data (nil until the data has a network): the
    /// first region's. Use routeBuilder(at:) for the region or square a route is in.
    private(set) var routeBuilder: RouteBuilder?
    private var builders: [(RegionInfo, RouteBuilder)] = []
    private var builderCache: [String: RouteBuilder] = [:]
    /// For building hikes to an AllTrails page: the same network cut at named places, made when first needed.
    private var matchSources: [String: (key: String, net: TrailNetwork, trails: [Trail], routes: [OsmRoute], places: [Place])] = [:]
    private var matchCache: [String: RouteBuilder] = [:]
    func matchBuilder(at p: LonLat) -> RouteBuilder? {
        guard let r = builders.first(where: { r, _ in r.bbox.count == 4 && p.lon >= r.bbox[0] && p.lon <= r.bbox[2] && p.lat >= r.bbox[1] && p.lat <= r.bbox[3] })?.0
                ?? builders.min(by: { a, b in
                    Geo.distance(p, LonLat((a.0.bbox[0] + a.0.bbox[2]) / 2, (a.0.bbox[1] + a.0.bbox[3]) / 2))
                        < Geo.distance(p, LonLat((b.0.bbox[0] + b.0.bbox[2]) / 2, (b.0.bbox[1] + b.0.bbox[3]) / 2)) })?.0,
              let src = matchSources[r.id] else { return routeBuilder(at: p) }
        if let b = matchCache[src.key] { return b }
        let b = RouteBuilder(network: src.net, trails: src.trails, routes: src.routes, places: src.places)
        matchCache = [src.key: b]
        return b
    }
    /// 0.7.5: for a trip between two points, the loaded squares around both (0.15 degrees past them) joined into one
    /// builder when there are several, and the squares there that aren't on the phone yet. Each stretch is kept from
    /// the square it lies in and squares meet only at a junction both hold at the same point (JoinedNetwork).
    private var tripCache: (key: String, builder: RouteBuilder)?
    func tripBuilder(from a: LonLat?, to b: LonLat?) -> (builder: RouteBuilder?, missing: [RegionIndexEntry]) {
        let pts = [a, b].compactMap { $0 }
        guard !pts.isEmpty else { return (nil, []) }
        let box = [pts.map(\.lon).min()! - 0.15, pts.map(\.lat).min()! - 0.15, pts.map(\.lon).max()! + 0.15, pts.map(\.lat).max()! + 0.15]
        let squareIds = Set(areas.map(\.id))
        let parts = builders.map(\.0).filter { r in squareIds.contains(r.id) && r.bbox.count == 4
            && r.bbox[0] < box[2] && r.bbox[2] > box[0] && r.bbox[1] < box[3] && r.bbox[3] > box[1] }
            .sorted { $0.id < $1.id }
        let loaded = Set(builders.map(\.0.id))
        let missing = areas.filter { $0.overlaps(box) && !loaded.contains($0.id) }
        guard parts.count >= 2 else { return (nil, missing) }
        let srcs = parts.compactMap { r in matchSources[r.id].map { (r, $0) } }
        guard srcs.count == parts.count else { return (nil, missing) }
        let key = srcs.map(\.1.key).joined(separator: "+")
        if let c = tripCache, c.key == key { return (c.builder, missing) }
        let net = JoinedNetwork.join(srcs.map { r, src in
            JoinedNetwork.Part(network: src.net, bbox: r.bbox,
                               trailLines: Dictionary(src.trails.filter { !$0.isCombo && !$0.isCustom && !$0.isVia }.map { ($0.id, $0.coords) },
                                                      uniquingKeysWith: { a, _ in a }))
        })
        let rb = RouteBuilder(network: net, trails: srcs.flatMap(\.1.trails), routes: srcs.flatMap(\.1.routes))
        tripCache = (key, rb)
        return (rb, missing)
    }
    /// Opens squares a trip needs (Directions), at most four, and reloads.
    func openAreas(_ ids: [String]) async {
        for id in ids.prefix(4) {
            guard let e = areas.first(where: { $0.id == id }) else { continue }
            openedAreaIds.removeAll { $0 == id }
            openedAreaIds.insert(id, at: 0)
            if !fm.fileExists(atPath: areaFile(id).path) { _ = await fetchArea(e) }
        }
        if openedAreaIds.count > 6 { openedAreaIds.removeLast(openedAreaIds.count - 6) }
        await reloadBundles()
    }
    /// The route builder for the region or square holding this point (the first region's when none does).
    func routeBuilder(at p: LonLat?) -> RouteBuilder? {
        guard let p else { return routeBuilder }
        return builders.first { r, _ in r.bbox.count == 4 && p.lon >= r.bbox[0] && p.lon <= r.bbox[2] && p.lat >= r.bbox[1] && p.lat <= r.bbox[3] }?.1
            ?? builders.min { a, b in
                Geo.distance(p, LonLat((a.0.bbox[0] + a.0.bbox[2]) / 2, (a.0.bbox[1] + a.0.bbox[3]) / 2))
                    < Geo.distance(p, LonLat((b.0.bbox[0] + b.0.bbox[2]) / 2, (b.0.bbox[1] + b.0.bbox[3]) / 2)) }?.1
            ?? routeBuilder
    }
    /// Named peaks, viewpoints, springs, waterfalls, arches and trailheads from the trail data.
    @Published private(set) var places: [Place] = []
    /// Forest Service fee, pass and permit notes near trail starts.
    private(set) var feeSites: [FeeSite] = []
    /// Tribal land and land closed to the public (PAD-US), for warnings and to keep built routes out.
    private(set) var landAreas: [LandArea] = []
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
        if let d = try? Data(contentsOf: importsURL), let r = try? JSONDecoder().decode([Trail].self, from: d) { imports = r }
        if let d = try? Data(contentsOf: overridesURL), let r = try? JSONDecoder().decode([String: Trail].self, from: d) { overrides = r }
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
        if let o = overrides[id] { return o }
        return trailById[id] ?? aliases[id].flatMap { trailById[$0] } ?? external[id]?.trail ?? savedCopies[id]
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
    var savedTrails: [Trail] {
        let loaded = trails.filter { savedIds.contains($0.id) }
        let ids = Set(loaded.map(\.id))
        return loaded + external.values.map(\.trail).filter { savedIds.contains($0.id) }
            + savedCopies.values.filter { savedIds.contains($0.id) && !ids.contains($0.id) && external[$0.id] == nil }.sorted { $0.name < $1.name }
    }

    func isSaved(_ t: Trail) -> Bool { savedIds.contains(t.id) }
    func toggleSaved(_ t: Trail) {
        if savedIds.contains(t.id) { savedIds.remove(t.id); savedCopies[t.id] = nil }
        else { savedIds.insert(t.id); if !t.isCustom { savedCopies[t.id] = t } }
        saveCopies()
    }

    // MARK: loading

    func load() async {
        if let d = try? Data(contentsOf: savedCopiesURL), let c = try? JSONDecoder().decode([String: Trail].self, from: d) { savedCopies = c }
        loadAreaLists()
        loadLocal()
        await refresh()
        await refreshAreas()
    }

    /// Cached copies first (works offline), then the copies shipped inside the app. Area squares are read
    /// only for the part of the map she's looking at, off the main thread.
    private func loadLocal() { Task { @MainActor in await reloadBundles() } }

    private var decoded: [String: RegionBundle] = [:]     // by file path and date, so a new download is read again
    private var reloading = false, reloadAgain = false

    /// The region and area files to hold in memory now, in order.
    private func wantedFiles() -> [(url: URL, deflated: Bool, key: String)] {
        let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        func key(_ u: URL) -> String {
            let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return u.path + "|\(d.timeIntervalSince1970)"
        }
        var out: [(url: URL, deflated: Bool, key: String)] = []
        for u in files where u.lastPathComponent.hasPrefix("region-") && u.pathExtension == "json" { out.append((u, false, key(u))) }
        if out.isEmpty, let shipped = Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil) {
            for u in shipped where u.lastPathComponent.hasPrefix("region-") { out.append((u, false, key(u))) }
        }
        let active = activeAreaIds()
        for id in active {
            let u = areaFile(id)
            if fm.fileExists(atPath: u.path) { out.append((u, true, key(u))) }
        }
        return out
    }

    private func reloadBundles() async {
        if reloading { reloadAgain = true; return }
        reloading = true
        defer { reloading = false }
        repeat {
            reloadAgain = false
            let want = wantedFiles()
            let missing = want.filter { decoded[$0.key] == nil }
            if !missing.isEmpty {
                let got: [(String, RegionBundle)] = await Task.detached(priority: .userInitiated) {
                    missing.compactMap { w -> (String, RegionBundle)? in
                        guard var d = try? Data(contentsOf: w.url) else { return nil }
                        if w.deflated {
                            guard let i = try? (d as NSData).decompressed(using: .zlib) as Data else { return nil }
                            d = i
                        }
                        return (try? RegionBundle.decode(d)).map { (w.key, $0) }
                    }
                }.value
                for (k, b) in got { decoded[k] = b }
            }
            let keys = Set(want.map(\.key))
            decoded = decoded.filter { keys.contains($0.key) }
            apply(want.compactMap { decoded[$0.key] })
        } while reloadAgain
    }

    // MARK: area squares (loaded by what's on screen)

    /// Every area square that can be loaded, from the release's list (kept on the phone for offline use).
    @Published private(set) var areas: [RegionIndexEntry] = []
    /// Trail and place names in all squares, for search.
    @Published private(set) var areaNames: [AreaName] = []
    @Published private(set) var loadingAreas: Set<String> = []
    /// What happened with her private trail data (nil when there's no key or nothing to say).
    @Published private(set) var privateDataStatus: String?
    /// Squares published in her private trail data, by id, with their checksum.
    private var privateSquares: [String: String] = UserDefaults.standard.dictionary(forKey: "privateSquares") as? [String: String] ?? [:]
    /// The copy a square should have: her private one when there is one, else the public one.
    private func wantedSha(_ e: RegionIndexEntry) -> String { privateSquares[e.id].map { "private-" + $0 } ?? e.bundleSha1 }
    /// The map she's looking at, widened: the squares there stay loaded.
    private var activeBox: [Double]? = UserDefaults.standard.array(forKey: "lastVisibleBox") as? [Double]
    /// Squares opened from search or a saved trail, kept loaded too (newest first).
    private var openedAreaIds: [String] = []

    /// The middle of the map she last looked at.
    var lastCenter: LonLat? { activeBox.flatMap { $0.count == 4 ? LonLat(($0[0] + $0[2]) / 2, ($0[1] + $0[3]) / 2) : nil } }

    func areaFile(_ id: String) -> URL { dir.appendingPathComponent("area-\(id).deflate") }
    private var areasIndexFile: URL { dir.appendingPathComponent("areas.json") }
    private var namesFile: URL { dir.appendingPathComponent("area-names.deflate") }

    /// The squares to hold in memory: those on screen (at most 9, nearest the middle first) and those opened.
    private func activeAreaIds() -> [String] {
        var ids: [String] = []
        if let b = activeBox, b.count == 4 {
            let c = LonLat((b[0] + b[2]) / 2, (b[1] + b[3]) / 2)
            let wide = [b[0] - 0.25, b[1] - 0.25, b[2] + 0.25, b[3] + 0.25]
            ids = areas.filter { $0.overlaps(wide) }
                .sorted { Geo.distance(c, center($0)) < Geo.distance(c, center($1)) }
                .prefix(9).map(\.id)
        }
        for id in openedAreaIds where !ids.contains(id) { ids.append(id) }
        return ids
    }
    private func center(_ e: RegionIndexEntry) -> LonLat { LonLat((e.bbox[0] + e.bbox[2]) / 2, (e.bbox[1] + e.bbox[3]) / 2) }

    private func loadAreaLists() {
        if areas.isEmpty, let d = try? Data(contentsOf: areasIndexFile), let i = try? JSONDecoder().decode(RegionIndex.self, from: d) {
            areas = i.regions
        }
        if areaNames.isEmpty, let d = try? Data(contentsOf: namesFile) {
            Task { @MainActor in
                let names = await Task.detached(priority: .utility) { () -> [AreaName] in
                    guard let raw = try? (d as NSData).decompressed(using: .zlib) as Data,
                          let rows = try? JSONSerialization.jsonObject(with: raw) as? [[Any]] else { return [] }
                    return rows.compactMap { r -> AreaName? in
                        guard r.count >= 7, let n = r[0] as? String, let k = r[1] as? String,
                              let lon = (r[2] as? NSNumber)?.doubleValue, let lat = (r[3] as? NSNumber)?.doubleValue,
                              let a = r[4] as? String else { return nil }
                        return AreaName(name: n, kind: k, coord: LonLat(lon, lat), areaId: a, trailId: r[5] as? String ?? "",
                                        subtitle: r[6] as? String ?? "")
                    }
                }.value
                self.areaNames = names
            }
        }
    }

    /// Fetch the list of squares and the names in them; update squares already on the phone that changed.
    private func refreshAreas() async {
        if Config.isOfflineTest { return }
        var req = URLRequest(url: Config.areasIndexURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let index = try? JSONDecoder().decode(RegionIndex.self, from: data) else { return }
        let changedNames = UserDefaults.standard.string(forKey: "areasIndexSha") != Self.sha(data)
        try? data.write(to: areasIndexFile, options: .atomic)
        UserDefaults.standard.set(Self.sha(data), forKey: "areasIndexSha")
        areas = index.regions
        if changedNames || !fm.fileExists(atPath: namesFile.path) {
            var nreq = URLRequest(url: Config.areaNamesURL, timeoutInterval: 60)
            nreq.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
            if let (nd, nr) = try? await URLSession.shared.data(for: nreq), (nr as? HTTPURLResponse)?.statusCode == 200 {
                try? nd.write(to: namesFile, options: .atomic)
                areaNames = []
            }
        }
        loadAreaLists()
        // squares on the phone that were rebuilt: fetch the new copy
        await loadPrivateIndex()
        let stale = areas.filter { fm.fileExists(atPath: areaFile($0.id).path)
            && UserDefaults.standard.string(forKey: "bundleSha1-\($0.id)") != wantedSha($0) }
        for e in stale { _ = await fetchArea(e) }
        cleanOldAreas()
        loadLocal()
    }

    private static func sha(_ d: Data) -> String { String(d.count) + "-" + String(d.prefix(64).hashValue) + String(d.suffix(64).hashValue) }

    /// Downloads one square. Returns whether it's on the phone now.
    @discardableResult
    private func fetchArea(_ e: RegionIndexEntry) async -> Bool {
        if loadingAreas.contains(e.id) { return false }
        loadingAreas.insert(e.id)
        defer { loadingAreas.remove(e.id) }
        // her private copy first (the public square plus her approved trails); the public one if that fails
        if let sha = privateSquares[e.id] {
            if case .got(let d) = await PrivateData.fetch("squares/\(e.id).json.deflate"),
               (try? (d as NSData).decompressed(using: .zlib)) != nil {
                try? d.write(to: areaFile(e.id), options: .atomic)
                UserDefaults.standard.set("private-" + sha, forKey: "bundleSha1-\(e.id)")
                return true
            }
        }
        var req = URLRequest(url: e.bundleURL, timeoutInterval: 120)
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              (try? (d as NSData).decompressed(using: .zlib)) != nil else { return false }
        try? d.write(to: areaFile(e.id), options: .atomic)
        UserDefaults.standard.set(e.bundleSha1, forKey: "bundleSha1-\(e.id)")
        return true
    }

    /// Which squares her private trail data has. Offline it keeps the last list; a missing, refused or
    /// expired key empties it, so the public squares come back.
    private func loadPrivateIndex() async {
        let (sq, status) = await PrivateData.index()
        if let sq {
            privateSquares = sq
            UserDefaults.standard.set(sq, forKey: "privateSquares")
        }
        if sq != nil || status != nil { privateDataStatus = status }
    }

    /// The key was saved or deleted: read the list again and swap the squares on the phone to the right copy.
    func refreshPrivateData() async {
        if Config.isOfflineTest { return }
        await loadPrivateIndex()
        let swap = areas.filter { fm.fileExists(atPath: areaFile($0.id).path)
            && UserDefaults.standard.string(forKey: "bundleSha1-\($0.id)") != wantedSha($0) }
        for e in swap { _ = await fetchArea(e) }
        if !swap.isEmpty { loadLocal() }
    }

    /// The map moved: keep the squares on screen loaded, and download the ones she hasn't got.
    /// Nothing is downloaded when zoomed far out (a whole state at once), only what's already on the phone shown.
    func showArea(_ box: [Double], zoom: Double) {
        guard box.count == 4, !areas.isEmpty else { return }
        let before = activeAreaIds()
        activeBox = box
        UserDefaults.standard.set(box, forKey: "lastVisibleBox")
        let hits = areas.filter { $0.overlaps(box) }
        let now = Date()
        for e in hits { UserDefaults.standard.set(now, forKey: "areaOpened-\(e.id)") }
        let need = zoom >= 8.5 ? hits.filter { !fm.fileExists(atPath: areaFile($0.id).path) } : []
        if !need.isEmpty {
            Task { @MainActor in
                // nearest first, each shown as soon as it arrives
                let c = LonLat((box[0] + box[2]) / 2, (box[1] + box[3]) / 2)
                for e in need.sorted(by: { Geo.distance(c, center($0)) < Geo.distance(c, center($1)) }).prefix(4) {
                    if await fetchArea(e) { await reloadBundles() }
                }
            }
        } else if activeAreaIds() != before {
            loadLocal()
        }
    }

    /// Opens one square (a search result or saved trail there) and keeps it loaded.
    func openArea(_ id: String) async {
        guard let e = areas.first(where: { $0.id == id }) else { return }
        UserDefaults.standard.set(Date(), forKey: "areaOpened-\(id)")
        openedAreaIds.removeAll { $0 == id }
        openedAreaIds.insert(id, at: 0)
        if openedAreaIds.count > 3 { openedAreaIds.removeLast() }
        if !fm.fileExists(atPath: areaFile(id).path) { await fetchArea(e) }
        await reloadBundles()
    }

    /// The square a point is in, if any.
    func area(at p: LonLat) -> RegionIndexEntry? { areas.first { $0.contains(p) } }

    /// Squares not opened in 60 days are removed from the phone; ones holding a saved trail stay.
    private func cleanOldAreas() {
        let cutoff = Date().addingTimeInterval(-60 * 86_400)
        let keep = Set(savedCopies.values.compactMap { area(at: $0.start)?.id })
        for e in areas where fm.fileExists(atPath: areaFile(e.id).path) && !keep.contains(e.id) {
            let opened = UserDefaults.standard.object(forKey: "areaOpened-\(e.id)") as? Date ?? .distantPast
            if opened < cutoff { try? fm.removeItem(at: areaFile(e.id)) }
        }
    }

    /// Names in squares not loaded now, best first: exact start, then nearest.
    func searchAreaNames(_ q: String, near: LonLat) -> [AreaName] {
        let k = q.lowercased().trimmingCharacters(in: .whitespaces)
        guard k.count >= 3 else { return [] }
        let loaded = Set(activeAreaIds().filter { fm.fileExists(atPath: areaFile($0).path) })
        // every word but joining words, in any order
        let ws = k.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let need = ws.allSatisfy { Search.joining.contains($0) } ? ws : ws.filter { !Search.joining.contains($0) }
        let hits = areaNames.filter { a in
            let n = a.name.lowercased()
            return !a.areaId.isEmpty && !loaded.contains(a.areaId) && need.allSatisfy { n.contains($0) }   // empty: an older region the app always holds
        }
        return hits.sorted { a, b in
            let pa = a.name.lowercased().hasPrefix(k), pb = b.name.lowercased().hasPrefix(k)
            if pa != pb { return pa }
            return Geo.distance(near, a.coord) < Geo.distance(near, b.coord)
        }
    }

    // MARK: saved trails kept whole, so they open even when their square isn't loaded

    private var savedCopiesURL: URL { dir.appendingPathComponent("saved-trails.json") }
    private(set) var savedCopies: [String: Trail] = [:]
    private func saveCopies() { try? JSONEncoder().encode(savedCopies).write(to: savedCopiesURL, options: .atomic) }

    private func apply(_ bundles: [RegionBundle]) {
        var ts: [Trail] = [], ps: [Park] = []
        for b in bundles { ts += b.trails; ps += b.parks; tileStats = b.tiles ?? tileStats }
        // a loop's title without its connector or access stretch ("Dogwood Loop", not "White Connector 1 to Dogwood Loop")
        ts = ts.map { t in guard t.isCombo else { return t }; var c = t; c.name = TrailMatcher.cleanName(t); return c }
        // her own version of a trail (a GPX file's line, her name for it) replaces ours everywhere
        if !overrides.isEmpty { ts = ts.map { overrides[$0.id] ?? $0 } }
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
        feeSites = bundles.flatMap { $0.fees ?? [] }
        landAreas = bundles.flatMap { $0.landAreas ?? [] }
        // one route builder for each region or square, made once per copy of its data
        var made: [(RegionInfo, RouteBuilder)] = []
        for bd in bundles {
            guard let net = bd.network else { continue }
            let k = bd.region.id + "|" + bd.builtAt
            let rb = builderCache[k] ?? RouteBuilder(network: net, trails: bd.trails.filter { !$0.isVia }, routes: bd.routes ?? [])
            builderCache[k] = rb
            made.append((bd.region, rb))
            matchSources[bd.region.id] = (k, net, bd.trails.filter { !$0.isVia }, bd.routes ?? [], bd.places ?? [])
        }
        let live = Set(bundles.map { $0.region.id + "|" + $0.builtAt })
        builderCache = builderCache.filter { live.contains($0.key) }
        builders = made
        routeBuilder = made.first?.1
        ts += myRoutes + imports
        trails = ts.sorted { $0.name < $1.name }
        parks = ps.sorted { $0.trailIds.count > $1.trailIds.count }
        trailById = Dictionary((ts + vias).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        parkById = Dictionary(ps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        aliases = bundles.reduce(into: [:]) { m, b in for (k, v) in b.aliases ?? [:] { m[k] = v } }
        // a whole copy of each saved trail, so it opens when its square isn't loaded
        var added = false
        for id in savedIds where savedCopies[id] == nil { if let t = trailById[id], !t.isCustom { savedCopies[id] = t; added = true } }
        if added { saveCopies() }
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
        for r in index.regions where r.onDemand != true {
            let local = dir.appendingPathComponent("region-\(r.id).json")
            let shaKey = "bundleSha1-\(r.id)"
            if fm.fileExists(atPath: local.path), UserDefaults.standard.string(forKey: shaKey) == r.bundleSha1 { continue }
            var breq = URLRequest(url: r.bundleURL, timeoutInterval: 120)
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
        var ts = bundleTrails + myRoutes + imports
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
    /// Routes opened from .gpx files (AllTrails exports and others).
    var imports: [Trail]? = nil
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
                           saved: Array(savedIds), recent: recentIds, external: external, settings: settings, photos: photos,
                           imports: imports)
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
        let newImports = (b.imports ?? []).filter { r in !imports.contains { $0.id == r.id } }
        hikes = (hikes + newHikes).sorted { $0.start > $1.start }
        writeHikes()
        pins += newPins; savePins()
        myRoutes += newRoutes
        imports += newImports
        if let d = try? JSONEncoder().encode(imports) { try? d.write(to: importsURL, options: .atomic) }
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
            + "\(newRoutes.count + newImports.count) route\(newRoutes.count + newImports.count == 1 ? "" : "s") and \(newPins.count) pin\(newPins.count == 1 ? "" : "s")."
    }
}


// MARK: routes opened from .gpx files

extension DataStore {
    var importsURL: URL { dir.appendingPathComponent("imports.json") }

    enum ImportResult { case opened(Trail, isNew: Bool), routeOnly(Int), unreadable }

    /// Opens a .gpx file as a full trail: its own line, climb, chart, turns where it follows trails we know.
    /// The same file opened again opens the same trail. Every import is kept in Saved > Imported; the heart is hers to set.
    func importGPX(_ data: Data) async -> ImportResult {
        guard let f = GPXFile.parse(data) else { return .unreadable }
        // a few route points rather than the walked line: drawing straight lines between them would mislead
        if f.isRouteOnly && f.points.count < 100 { return .routeOnly(f.points.count) }
        let id = Self.importId(f)
        if let t = imports.first(where: { $0.id == id }) { return .opened(t, isNew: false) }
        // load the trails where it starts, for turn names and the park
        if let a = area(at: f.points[0]) { await openArea(a.id) }
        guard var t = GPXImport.makeTrail(f, id: id, builder: routeBuilder(at: f.points[0])) else { return .unreadable }
        if t.parkName == nil { t.subtitle = f.fromAllTrails ? "Imported from AllTrails" : "Imported" }
        imports.insert(t, at: 0)
        saveImports()
        return .opened(t, isNew: true)
    }

    /// Removes an imported route and its offline map; her reviews and recorded hikes stay.
    func deleteImport(_ t: Trail) {
        imports.removeAll { $0.id == t.id }
        savedIds.remove(t.id)
        savedCopies[t.id] = nil
        saveCopies()
        saveImports()
    }

    private func saveImports() {
        if let d = try? JSONEncoder().encode(imports) { try? d.write(to: importsURL, options: .atomic) }
        persistRoutes()
    }

    /// Same file, same id: the creator, the point count and the rounded ends and length.
    static func importId(_ f: GPXFile) -> String {
        let a = f.points[0], b = f.points[f.points.count - 1]
        var len = 0.0
        for i in 1..<f.points.count { len += Geo.distance(f.points[i - 1], f.points[i]) }
        let key = String(format: "%@|%d|%.4f,%.4f|%.4f,%.4f|%.0f", f.creator, f.points.count, a.lon, a.lat, b.lon, b.lat, len)
        var h: UInt64 = 1469598103934665603
        for c in key.utf8 { h = (h ^ UInt64(c)) &* 1099511628211 }
        return "import-" + String(h, radix: 36)
    }
}

// MARK: cards made from an AllTrails page (Open in Switchback)

extension DataStore {
    /// Adds or replaces a card made from an AllTrails page. Kept with the imports (Saved > Imported from AllTrails).
    /// The heart stays as she left it: only her tap saves a card.
    func putCard(_ t: Trail) {
        imports.removeAll { $0.id == t.id }
        imports.insert(t, at: 0)
        saveImports()
    }

    /// Cards whose photos and extras are kept: her hearts and every imported card.
    var keptIds: Set<String> { savedIds.union(imports.map(\.id)) }

    /// A GPX file's route on a card that came from an AllTrails page. Returns a message when the file can't be used.
    func attachRoute(_ data: Data, to card: Trail) async -> String? {
        guard let f = GPXFile.parse(data) else { return "Switchback couldn't find a route in this file." }
        if f.isRouteOnly && f.points.count < 100 {
            return "This file has only \(f.points.count) route points, not the walked line. Export it again as a GPX track."
        }
        if let a = area(at: f.points[0]) { await openArea(a.id) }
        guard let t = ProbableRoute.attach(f, to: card, builder: routeBuilder(at: f.points[0])) else {
            return "Switchback couldn't read a route in this file."
        }
        putCard(t)
        return nil
    }

    /// Our own trails that can match a page: everything loaded except the cards made from pages.
    func matchPool(near p: LonLat?, within m: Double = 40_000) -> [Trail] {
        trailById.values.filter { t in !t.isImported && !t.isCustom && (p.map { c in Geo.distance(c, t.start) <= m } ?? true) }
    }

    /// The note shown on one of our trails opened from an AllTrails page ("Matched to AllTrails' ...").
    func matchNote(_ t: Trail) -> String? {
        t.matchNote ?? (UserDefaults.standard.dictionary(forKey: "allTrailsMatchNotes") as? [String: String])?[baseId(t)]
    }
    /// The AllTrails page one of our trails was opened from, when its distance differs (for "Make a 5.0 mi version").
    private func baseId(_ t: Trail) -> String { t.isReversed ? String(t.id.dropLast(Trail.reverseSuffix.count)) : t.id }
    func matchPage(_ t: Trail) -> AllTrailsPage? {
        (UserDefaults.standard.dictionary(forKey: "allTrailsMatchPages") as? [String: Data])?[baseId(t)]
            .flatMap { try? JSONDecoder().decode(AllTrailsPage.self, from: $0) }
    }
    func setMatchPage(_ page: AllTrailsPage, for id: String) {
        var d = UserDefaults.standard.dictionary(forKey: "allTrailsMatchPages") as? [String: Data] ?? [:]
        d[id] = try? JSONEncoder().encode(page)
        UserDefaults.standard.set(d, forKey: "allTrailsMatchPages")
    }
    /// A web check that disagreed after the card opened: shown at the top of the card, and Navigate asks before starting.
    func webNotice(_ t: Trail) -> String? {
        (UserDefaults.standard.dictionary(forKey: "allTrailsWebNotices") as? [String: String])?[baseId(t)]
    }
    func setWebNotice(_ note: String?, for id: String) {
        var d = UserDefaults.standard.dictionary(forKey: "allTrailsWebNotices") as? [String: String] ?? [:]
        d[id] = note
        UserDefaults.standard.set(d, forKey: "allTrailsWebNotices")
        objectWillChange.send()
    }
    func setMatchNote(_ note: String, for id: String) {
        var d = UserDefaults.standard.dictionary(forKey: "allTrailsMatchNotes") as? [String: String] ?? [:]
        d[id] = note
        UserDefaults.standard.set(d, forKey: "allTrailsMatchNotes")
    }
}

// MARK: her own version of one of our trails: a GPX file's line, her name for it. On the phone only; kept across
// data updates (trails keep their ids); "Back to our route" removes it.

extension DataStore {
    var overridesURL: URL { dir.appendingPathComponent("trail-overrides.json") }

    func hasOwnVersion(_ t: Trail) -> Bool { overrides[t.id] != nil }

    private func saveOverrides() {
        if let d = try? JSONEncoder().encode(overrides) { try? d.write(to: overridesURL, options: .atomic) }
        loadLocal()
    }

    /// A GPX file's route on any card. Cards made from an AllTrails page take it as their route; our own trails
    /// keep their name, reviews, photos and saved state, with the file's line, length, climb, chart and time.
    func useGPX(_ data: Data, for t: Trail) async -> String? {
        if t.isImported { return await attachRoute(data, to: t) }
        guard let f = GPXFile.parse(data) else { return "Switchback couldn't find a route in this file." }
        if f.isRouteOnly && f.points.count < 100 {
            return "This file has only \(f.points.count) route points, not the walked line. Export it again as a GPX track."
        }
        guard var n = GPXImport.makeTrail(f, id: t.id, builder: routeBuilder(at: f.points[0])) else {
            return "Switchback couldn't read a route in this file."
        }
        let base = overrides[t.id] ?? t
        n.name = base.name
        n.subtitle = base.subtitle
        // same kind of card; a loop's network stretches no longer describe the line, so they go
        n.routeKind = t.routeKind
        n.combo = t.combo.map { var c = $0; c.edges = nil; c.reverseJunctions = nil; return c }
        n.viaTo = t.viaTo
        n.parkId = t.parkId; n.parkName = t.parkName; n.areas = t.areas; n.locality = t.locality
        n.city = t.city; n.state = t.state; n.scenic = t.scenic; n.info = t.info; n.aka = t.aka
        n.matchNote = "Route from your GPX file (\(f.name)). Back to our route puts ours back."
        overrides[t.id] = n
        saveOverrides()
        if let page = matchPage(t) { linkExport(page.url, to: t.id) }
        return nil
    }

    // MARK: her AllTrails exports, remembered (on this phone only)

    /// An AllTrails page address without its query or fragment, so the same page always reads the same.
    static func pageKey(_ url: String) -> String? {
        guard var c = URLComponents(string: url), c.host?.hasSuffix("alltrails.com") == true, c.path.contains("/trail/") else { return nil }
        c.query = nil; c.fragment = nil
        return c.string.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }
    private var exportLinks: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "allTrailsExportLinks") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "allTrailsExportLinks"); objectWillChange.send() }
    }
    /// Links her imported route (or a card she put her GPX on) to an AllTrails page: opening that page later
    /// brings up this route. One route per page; a new import for the page replaces the old link.
    func linkExport(_ url: String, to trailId: String) {
        guard let k = Self.pageKey(url) else { return }
        var d = exportLinks
        d[k] = trailId
        exportLinks = d
    }
    func exportRoute(for url: String) -> Trail? {
        guard let k = Self.pageKey(url), let id = exportLinks[k] else { return nil }
        return trail(id)
    }
    func linkedPage(of t: Trail) -> String? { exportLinks.first { $0.value == t.id }?.key }
    func unlinkExport(_ t: Trail) { exportLinks = exportLinks.filter { $0.value != t.id } }
    /// Her imports that fit a page by name and distance (for imports made before linking existed, or shared
    /// files with no page known).
    func importsFitting(_ page: AllTrailsPage, near p: LonLat?) -> [Trail] {
        imports.filter { t in
            guard t.noRoute != true, t.coords.count > 1 else { return false }
            if let p, Geo.distance(p, t.start) > 60_000 { return false }
            let named = TrailMatcher.nameScore(page.name, t.name) >= 0.85 || TrailMatcher.contained(page.name, t.name)
            let lenOK = page.lengthM.map { abs(t.lengthM - $0) / max($0, 1) <= 0.1 } ?? true
            return named && lenOK
        }
    }

    /// Her name for a trail.
    func rename(_ t: Trail, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if t.isImported, let i = imports.firstIndex(where: { $0.id == t.id }) {
            imports[i].name = name
            putCard(imports[i])
            return
        }
        var o = overrides[t.id] ?? t
        o.name = name
        overrides[t.id] = o
        saveOverrides()
    }

    /// Our own route and name again.
    func backToOurRoute(_ t: Trail) {
        overrides[t.id] = nil
        saveOverrides()
    }
}
