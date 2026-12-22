import Foundation
import MapLibre
import SwitchbackCore

/// What a download covers. Stored as the pack's context.
struct DownloadInfo: Codable, Hashable {
    enum Kind: String, Codable { case trail, park, area, style }
    /// Which part of the map a pack holds. Version 3 packs have none: they hold everything.
    enum Layer: String, Codable, CaseIterable { case base, terrain, contours
        var label: String { self == .base ? "Base map" : self == .terrain ? "Terrain shading" : "Contour lines" }
    }
    var kind: Kind
    var id: String
    var name: String
    var created: Date
    var layer: Layer? = nil
}

struct DownloadItem: Identifiable {
    let pack: MLNOfflinePack
    let info: DownloadInfo
    var id: String { "\(info.kind.rawValue)-\(info.id)-\(info.layer?.rawValue ?? "all")" }
    var bytes: UInt64 { pack.progress.countOfBytesCompleted }
    var completed: UInt64 { pack.progress.countOfResourcesCompleted }
    var expected: UInt64 { pack.progress.countOfResourcesExpected }
    var isComplete: Bool { pack.state == .complete }
    var fraction: Double { expected > 0 ? Double(completed) / Double(expected) : 0 }
}

/// One downloaded trail, park or area with its parts.
struct DownloadGroup: Identifiable {
    var kind: DownloadInfo.Kind
    var id: String
    var name: String
    var created: Date
    var parts: [DownloadItem]
    var bytes: UInt64 { parts.reduce(0) { $0 + $1.bytes } }
    var isComplete: Bool { parts.allSatisfy(\.isComplete) }
    var fraction: Double {
        let e = parts.reduce(0) { $0 + $1.expected }, c = parts.reduce(0) { $0 + $1.completed }
        return e > 0 ? Double(c) / Double(e) : 0
    }
    var isLegacy: Bool { parts.contains { $0.info.layer == nil } }
    func part(_ l: DownloadInfo.Layer) -> DownloadItem? { parts.first { $0.info.layer == l } }
    func has(_ l: DownloadInfo.Layer) -> Bool { isLegacy || part(l) != nil }
}

/// The shape a download covers, kept so that extras can be added later.
enum DownloadShape {
    case trail(Trail), park(Park), area([Double])
}

@MainActor
final class OfflineManager: NSObject, ObservableObject {
    /// Map labels' fonts and icons that every download includes (about 6.4 MB, measured in the
    /// simulator on Dec 22, 2026: Soldier Pass 7.3 MB vs 0.94 MB of tiles). Stored once on the phone.
    nonisolated static let sharedResourceBytes = 6_400_000
    @Published private(set) var items: [DownloadItem] = []
    @Published var lastError: String?
    private var observation: NSKeyValueObservation?

    override init() {
        super.init()
        let storage = MLNOfflineStorage.shared
        observation = storage.observe(\.packs, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.reload() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(progressChanged(_:)),
                                               name: NSNotification.Name.MLNOfflinePackProgressChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(packError(_:)),
                                               name: NSNotification.Name.MLNOfflinePackError, object: nil)
    }

    private var reloadPending = false
    /// Progress arrives many times a second during a download; refresh the list at most twice a second.
    @objc private func progressChanged(_ n: Notification) {
        Task { @MainActor in
            guard !self.reloadPending else { return }
            self.reloadPending = true
            try? await Task.sleep(nanoseconds: 500_000_000)
            self.reloadPending = false
            self.reload()
        }
    }

    @objc private func packError(_ n: Notification) {
        let err = n.userInfo?[MLNOfflinePackUserInfoKey.error] as? NSError
        Task { @MainActor in self.lastError = err?.localizedDescription ?? "A download had an error." }
    }

    func reload() {
        let packs = MLNOfflineStorage.shared.packs ?? []
        items = packs.compactMap { p in
            guard let info = try? JSONDecoder().decode(DownloadInfo.self, from: p.context) else { return nil }
            if p.state == .inactive || p.state == .unknown { p.requestProgress() }
            return DownloadItem(pack: p, info: info)
        }.sorted { $0.info.created > $1.info.created }
    }

    /// Downloads grouped per trail, park or area, newest first; the hidden style pack is left out.
    var groups: [DownloadGroup] {
        var out: [DownloadGroup] = []
        for it in items where it.info.kind != .style {
            if let i = out.firstIndex(where: { $0.kind == it.info.kind && $0.id == it.info.id }) {
                out[i].parts.append(it)
            } else {
                out.append(DownloadGroup(kind: it.info.kind, id: it.info.id, name: it.info.name, created: it.info.created, parts: [it]))
            }
        }
        return out.sorted { $0.created > $1.created }
    }

    func group(kind: DownloadInfo.Kind, id: String) -> DownloadGroup? { groups.first { $0.kind == kind && $0.id == id } }

    /// The base part (or the whole version 3 pack) of a download.
    func item(kind: DownloadInfo.Kind, id: String) -> DownloadItem? {
        items.first { $0.info.kind == kind && $0.info.id == id && ($0.info.layer == nil || $0.info.layer == .base) }
    }

    var totalBytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }

    // MARK: start downloads

    private func styleURL(_ l: DownloadInfo.Layer) -> URL {
        switch l {
        case .base: return Config.siteURL.appendingPathComponent("style-base.json")
        case .terrain: return Config.siteURL.appendingPathComponent("style-terrain.json")
        case .contours: return Config.siteURL.appendingPathComponent("style-contours.json")
        }
    }

    /// The map always opens style.json; a tiny pack keeps that file (and its fonts and icons) on the phone,
    /// so the layered packs below show offline.
    private func ensureStylePack() {
        if items.contains(where: { $0.info.kind == .style || $0.info.layer == nil }) { return }
        let tiny = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: 34.8700, longitude: -111.7600),
                                       ne: CLLocationCoordinate2D(latitude: 34.8701, longitude: -111.7599))
        let region = MLNTilePyramidOfflineRegion(styleURL: Config.styleURL, bounds: tiny, fromZoomLevel: 0, toZoomLevel: 0)
        start(region, info: DownloadInfo(kind: .style, id: "style", name: "Map style", created: Date(), layer: .base))
    }

    private func region(_ shape: DownloadShape, layer: DownloadInfo.Layer) -> MLNOfflineRegion? {
        let url = styleURL(layer)
        switch shape {
        case .trail(let t):
            // the line itself plus copies shifted about 400 m each way, so the map around it comes too
            var lines: [MLNPolyline] = []
            for (e, n) in [(0.0, 0.0), (400, 0), (-400, 0), (0, 400), (0, -400)] {
                var c = t.coords.map { p -> CLLocationCoordinate2D in
                    let q = Geo.offset(p, east: e, north: n)
                    return CLLocationCoordinate2D(latitude: q.lat, longitude: q.lon)
                }
                lines.append(MLNPolyline(coordinates: &c, count: UInt(c.count)))
            }
            return MLNShapeOfflineRegion(styleURL: url, shape: MLNMultiPolyline(polylines: lines), fromZoomLevel: 11, toZoomLevel: 15)
        case .park(let p):
            var polys: [MLNPolygon] = []
            for poly in p.outline.polygons {
                guard var outer = poly.first?.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }), outer.count > 3 else { continue }
                polys.append(MLNPolygon(coordinates: &outer, count: UInt(outer.count)))
            }
            guard !polys.isEmpty else { return nil }
            return MLNShapeOfflineRegion(styleURL: url, shape: MLNMultiPolygon(polygons: polys), fromZoomLevel: 10, toZoomLevel: 15)
        case .area(let b):
            let bounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: b[1], longitude: b[0]),
                                             ne: CLLocationCoordinate2D(latitude: b[3], longitude: b[2]))
            return MLNTilePyramidOfflineRegion(styleURL: url, bounds: bounds, fromZoomLevel: 10, toZoomLevel: 15)
        }
    }

    private func key(_ shape: DownloadShape) -> (DownloadInfo.Kind, String, String) {
        switch shape {
        case .trail(let t): return (.trail, t.id, t.name)
        case .park(let p): return (.park, p.id, p.name)
        case .area(let b): return (.area, Self.areaId(b), "")
        }
    }

    static func areaId(_ b: [Double]) -> String { String(format: "%.4f,%.4f,%.4f,%.4f", b[0], b[1], b[2], b[3]) }

    /// Downloads the base map plus whichever extras are asked for. Each part is its own pack.
    func download(_ shape: DownloadShape, name: String? = nil, layers: Set<DownloadInfo.Layer>) {
        ensureStylePack()
        let (kind, id, defaultName) = key(shape)
        let existing = group(kind: kind, id: id)
        for l in DownloadInfo.Layer.allCases where layers.contains(l) {
            if existing?.has(l) == true { continue }
            guard let r = region(shape, layer: l) else { continue }
            start(r, info: DownloadInfo(kind: kind, id: id, name: name ?? existing?.name ?? defaultName, created: existing?.created ?? Date(), layer: l))
        }
    }

    // compatibility with the version 3 calls
    func download(trail t: Trail) { download(.trail(t), layers: Self.defaultLayers) }
    func download(park p: Park) { download(.park(p), layers: Self.defaultLayers) }
    func download(bounds b: [Double], name: String) { download(.area(b), name: name, layers: Self.defaultLayers) }

    static var defaultLayers: Set<DownloadInfo.Layer> {
        UserDefaults.standard.object(forKey: "downloadExtras") as? Bool ?? true ? Set(DownloadInfo.Layer.allCases) : [.base]
    }

    private func start(_ region: MLNOfflineRegion, info: DownloadInfo) {
        if items.contains(where: { $0.info.kind == info.kind && $0.info.id == info.id && $0.info.layer == info.layer }) { return }
        guard let ctx = try? JSONEncoder().encode(info) else { return }
        MLNOfflineStorage.shared.addPack(for: region, withContext: ctx) { [weak self] pack, error in
            if let error { Task { @MainActor in self?.lastError = error.localizedDescription } }
            pack?.resume()
            Task { @MainActor in self?.reload() }
        }
    }

    func delete(_ item: DownloadItem) {
        MLNOfflineStorage.shared.removePack(item.pack) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    func delete(_ g: DownloadGroup) { for p in g.parts { delete(p) } }
}
