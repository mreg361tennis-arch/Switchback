import Foundation
import SwitchbackCore

/// Search for trails anywhere in the US (and the other countries in the files) that our own data doesn't have.
/// The names come from a file built from OpenStreetMap; a tapped trail outside our squares gets a simple card
/// made from OpenStreetMap's live lines, measured on the phone, and labeled as that.
@MainActor
final class TrailSearchStore: ObservableObject {
    static let shared = TrailSearchStore()
    @Published private(set) var index = TrailSearchIndex()
    @Published private(set) var opening: String?
    @Published var problem: String?

    private let fm = FileManager.default
    private var dir: URL { fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    private func file(_ name: String) -> URL { dir.appendingPathComponent("search-" + name) }
    private var started = false

    /// Reads the files on the phone, then fetches them if missing or two weeks old (once a launch).
    func start() {
        guard !started else { return }
        started = true
        Task {
            await load()
            if Config.isOfflineTest { return }
            var got = false
            for n in Config.searchFiles {
                let u = file(n)
                let age = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { -$0.timeIntervalSinceNow } ?? .infinity
                guard age > 14 * 86_400 else { continue }
                var req = URLRequest(url: Config.searchBase.appendingPathComponent(n), timeoutInterval: 120)
                req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
                guard let (tmp, r) = try? await URLSession.shared.download(for: req), (r as? HTTPURLResponse)?.statusCode == 200 else { continue }
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try? fm.removeItem(at: u)
                if (try? fm.moveItem(at: tmp, to: u)) != nil { got = true }
            }
            if got { await load() }
        }
    }

    private func load() async {
        let urls = Config.searchFiles.map(file).filter { fm.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        let ix = await Task.detached(priority: .utility) { () -> TrailSearchIndex in
            var ix = TrailSearchIndex()
            for u in urls {
                guard let d = try? Data(contentsOf: u), let raw = try? (d as NSData).decompressed(using: .zlib) as Data else { continue }
                try? ix.add(json: raw)
            }
            return ix
        }.value
        index = ix
    }

    /// Trails our own data doesn't have at that place (where it does, our own search answers with our card).
    func search(_ q: String, near: LonLat, store: DataStore) -> [TrailSearchIndex.Hit] {
        guard index.count > 0 else { return [] }
        // the list redraws often while she types: the same query near the same place is read once
        let ownKey = store.areaNames.count &+ store.trails.count
        if ownKey != lastOwnKey {
            var items: [(name: String, at: LonLat)] = store.areaNames.filter { !$0.trailId.isEmpty }.map { ($0.name, $0.coord) }
            for t in store.trails where !t.coords.isEmpty { items.append((t.name, t.start)); items.append((t.name, t.coords[t.coords.count / 2])) }
            own = OwnTrails(items); lastOwnKey = ownKey; lastKey = ""
        }
        let key = "\(q)|\(Int(near.lon * 20))|\(Int(near.lat * 20))|\(index.count)"
        if key == lastKey { return lastHits }
        lastKey = key
        lastHits = index.search(q, near: near, limit: 25, hiding: own)
        return lastHits
    }
    /// Trails from the list near a place, leaving out those our own data has there.
    func trailsNear(_ p: LonLat, store: DataStore) -> [TrailSearchIndex.Hit] {
        _ = search("", near: p, store: store)       // keeps the list of our own trails current
        return index.trailsNear(p).filter { !own.has($0) }
    }
    private var own = OwnTrails([]), lastOwnKey = -1
    private var lastKey = "", lastHits: [TrailSearchIndex.Hit] = []

    /// The simple card for a trail outside our squares: OpenStreetMap's lines with that name in the trail's box,
    /// joined into one line, its climb from terrain tiles. nil, with `problem` set, when it can't be made now.
    func open(_ h: TrailSearchIndex.Hit, store: DataStore) async -> String? {
        let id = "osm-search-" + String(h.id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(60))
        if store.trail(id) != nil { return id }
        opening = h.id; problem = nil
        defer { opening = nil }
        // a long trail or route: only the part around the place found (a whole Appalachian Trail is too much to draw)
        let wide = (h.box[2] - h.box[0]) > 0.4 || (h.box[3] - h.box[1]) > 0.4
        let box = wide ? [h.coord.lon - 0.12, h.coord.lat - 0.1, h.coord.lon + 0.12, h.coord.lat + 0.1]
                       : [h.box[0] - 0.01, h.box[1] - 0.01, h.box[2] + 0.01, h.box[3] + 0.01]
        guard let ways = await LiveOSM.named(h.name, box: box, route: h.isRoute) else {
            problem = "OpenStreetMap's live lookup isn't answering right now, so \(h.name) can't be drawn. Try again in a minute."
            return nil
        }
        let line = ProbableRoute.join(ways, near: h.coord)
        guard line.count >= 2, Geo.length(line) > 50 else {
            problem = "OpenStreetMap has no line for \(h.name) there right now."
            return nil
        }
        let eles = await Terrain.heights(line)
        guard var t = GPXImport.makeTrail(GPXFile(name: h.name, creator: "OpenStreetMap", points: line, elevations: eles, isRouteOnly: false), id: id)
        else { problem = "Switchback couldn't make a card for \(h.name)."; return nil }
        t.source = "osm-live"
        t.subtitle = "Simple version from live OpenStreetMap"
        let part = wide || Geo.length(line) < 0.8 * h.lengthM
        t.matchNote = "Simple version from live OpenStreetMap: Switchback's own trail data doesn't have this trail here. The line is OpenStreetMap's "
            + "pieces named \(h.name) joined into one\(part ? ", and it is only part of the trail: the part around where it was found" : "")"
            + ". Distance is measured on that line; climb is from terrain tiles. No trailhead, parking or loop checks were made."
        store.addExternal(t)
        return id
    }
}
