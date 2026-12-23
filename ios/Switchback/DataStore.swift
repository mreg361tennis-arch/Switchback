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
    /// Trails opened most recently, newest first (at most 30).
    @Published private(set) var recentIds: [String] = []
    /// Routes drawn or extended on the phone. Kept on the phone, work offline.
    @Published private(set) var myRoutes: [Trail] = []
    /// Builds routes on the trail network shipped with the data (nil until the data has a network).
    private(set) var routeBuilder: RouteBuilder?
    private var bundleTrails: [Trail] = []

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
    }

    private func saveSaved() { UserDefaults.standard.set(Array(savedIds), forKey: "savedTrailIds") }

    /// Old ids of merged duplicate listings point to the trail kept.
    private(set) var aliases: [String: String] = [:]
    func trail(_ id: String) -> Trail? {
        if id.hasSuffix(Trail.reverseSuffix) { return trail(String(id.dropLast(Trail.reverseSuffix.count)))?.reversed() }
        return trailById[id] ?? aliases[id].flatMap { trailById[$0] }
    }
    var loops: [Trail] { bundleTrails.filter(\.isCombo) }
    func park(_ id: String) -> Park? { parkById[id] }
    func trails(in park: Park) -> [Trail] { park.trailIds.compactMap { trailById[$0] } }
    func viewed(_ t: Trail) {
        recentIds.removeAll { $0 == t.id }
        recentIds.insert(t.id, at: 0)
        if recentIds.count > 30 { recentIds.removeLast(recentIds.count - 30) }
        UserDefaults.standard.set(recentIds, forKey: "recentTrailIds")
    }
    var recentTrails: [Trail] { recentIds.compactMap { trail($0) } }
    var savedTrails: [Trail] { trails.filter { savedIds.contains($0.id) } }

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
        bundleTrails = ts
        if let net = bundles.first(where: { $0.network != nil })?.network {
            routeBuilder = RouteBuilder(network: net, trails: ts)
        }
        ts += myRoutes
        trails = ts.sorted { $0.name < $1.name }
        parks = ps.sorted { $0.trailIds.count > $1.trailIds.count }
        trailById = Dictionary(ts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        parkById = Dictionary(ps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        aliases = bundles.reduce(into: [:]) { m, b in for (k, v) in b.aliases ?? [:] { m[k] = v } }
        // anything saved or viewed under a merged listing moves to the trail kept
        if savedIds.contains(where: { aliases[$0] != nil }) { savedIds = Set(savedIds.map { aliases[$0] ?? $0 }) }
        if recentIds.contains(where: { aliases[$0] != nil }) {
            var seen = Set<String>()
            recentIds = recentIds.map { aliases[$0] ?? $0 }.filter { seen.insert($0).inserted }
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
        trailById = Dictionary(ts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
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

    private func loadHikes() {
        if let d = try? Data(contentsOf: hikesURL), let h = try? JSONDecoder().decode([RecordedHike].self, from: d) {
            hikes = h.sorted { $0.start > $1.start }
        }
    }

    func addHike(_ h: RecordedHike) {
        hikes.insert(h, at: 0)
        if let d = try? JSONEncoder().encode(hikes) { try? d.write(to: hikesURL, options: .atomic) }
    }

    func deleteHike(_ h: RecordedHike) {
        hikes.removeAll { $0.id == h.id }
        if let d = try? JSONEncoder().encode(hikes) { try? d.write(to: hikesURL, options: .atomic) }
    }
}
