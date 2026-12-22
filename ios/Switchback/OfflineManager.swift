import Foundation
import MapLibre
import SwitchbackCore

/// What a download covers. Stored as the pack's context.
struct DownloadInfo: Codable, Hashable {
    enum Kind: String, Codable { case trail, park, area }
    var kind: Kind
    var id: String
    var name: String
    var created: Date
}

struct DownloadItem: Identifiable {
    let pack: MLNOfflinePack
    let info: DownloadInfo
    var id: String { "\(info.kind.rawValue)-\(info.id)" }
    var bytes: UInt64 { pack.progress.countOfBytesCompleted }
    var completed: UInt64 { pack.progress.countOfResourcesCompleted }
    var expected: UInt64 { pack.progress.countOfResourcesExpected }
    var isComplete: Bool { pack.state == .complete }
    var fraction: Double { expected > 0 ? Double(completed) / Double(expected) : 0 }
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

    @objc private func progressChanged(_ n: Notification) { Task { @MainActor in self.reload() } }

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

    func item(kind: DownloadInfo.Kind, id: String) -> DownloadItem? {
        items.first { $0.info.kind == kind && $0.info.id == id }
    }

    var totalBytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }

    // MARK: start downloads

    /// A trail: the line itself plus copies shifted about 400 m each way, so the map around it comes too.
    func download(trail t: Trail) {
        var lines: [MLNPolyline] = []
        for (e, n) in [(0.0, 0.0), (400, 0), (-400, 0), (0, 400), (0, -400)] {
            var c = t.coords.map { p -> CLLocationCoordinate2D in
                let q = Geo.offset(p, east: e, north: n)
                return CLLocationCoordinate2D(latitude: q.lat, longitude: q.lon)
            }
            lines.append(MLNPolyline(coordinates: &c, count: UInt(c.count)))
        }
        let shape = MLNMultiPolyline(polylines: lines)
        let region = MLNShapeOfflineRegion(styleURL: Config.styleURL, shape: shape, fromZoomLevel: 11, toZoomLevel: 15)
        start(region, info: DownloadInfo(kind: .trail, id: t.id, name: t.name, created: Date()))
    }

    func download(park p: Park) {
        var polys: [MLNPolygon] = []
        for poly in p.outline.polygons {
            guard var outer = poly.first?.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }), outer.count > 3 else { continue }
            polys.append(MLNPolygon(coordinates: &outer, count: UInt(outer.count)))
        }
        guard !polys.isEmpty else { return }
        let region = MLNShapeOfflineRegion(styleURL: Config.styleURL, shape: MLNMultiPolygon(polygons: polys),
                                           fromZoomLevel: 10, toZoomLevel: 15)
        start(region, info: DownloadInfo(kind: .park, id: p.id, name: p.name, created: Date()))
    }

    func download(bounds: MLNCoordinateBounds, name: String) {
        let region = MLNTilePyramidOfflineRegion(styleURL: Config.styleURL, bounds: bounds, fromZoomLevel: 10, toZoomLevel: 15)
        let id = String(format: "%.4f,%.4f,%.4f,%.4f", bounds.sw.longitude, bounds.sw.latitude, bounds.ne.longitude, bounds.ne.latitude)
        start(region, info: DownloadInfo(kind: .area, id: id, name: name, created: Date()))
    }

    private func start(_ region: MLNOfflineRegion, info: DownloadInfo) {
        if item(kind: info.kind, id: info.id) != nil { return }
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

    /// OpenFreeMap's per-download limits (3,000 tiles and 50 MB) apply to its base-map tiles.
    /// Terrain shading and contours come from other hosts and are counted in the total only.
    static func areaCheck(bounds: [Double], stats: TileStats?) -> (estimate: TileMath.AreaEstimate, totalBytes: Int, ok: Bool) {
        let e = TileMath.estimate(bbox: bounds, zooms: 10...15, stats: stats)
        let ok = e.baseTiles <= Config.maxDownloadTiles && e.baseBytes <= Config.maxDownloadBytes
        return (e, e.totalBytes + sharedResourceBytes, ok)
    }
}
