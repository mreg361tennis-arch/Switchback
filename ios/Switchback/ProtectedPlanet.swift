// Protected Planet boundaries (WDPCA) on the map: live for the area on screen, and saved regions for offline.
//
// Only in Sharon's own build. The file compiles to nothing unless PROTECTED_PLANET is set (SWITCHBACK_EXTRA in
// codemagic.yaml, workflow "Switchback unsigned IPA"), because Protected Planet's terms bar redistributing the
// data, including through mobile apps "that grant users download access". Saved regions stay on the phone: they
// are out of backups, GPX export and sharing, and apart from the trail data.
#if PROTECTED_PLANET
import Combine
import MapLibre
import SwiftUI
import SwitchbackCore

/// UNEP-WCMC's official feature service. It answers without a key; nothing secret is in the app.
struct PPLive: PPService {
    static let service = "https://data-gis.unep-wcmc.org/server/rest/services/ProtectedSites/The_World_Database_of_Protected_Areas/FeatureServer"
    /// Keeps nothing on disk: only regions she saves are stored.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpAdditionalHeaders = ["User-Agent": Config.userAgent]
        c.timeoutIntervalForRequest = 40
        c.httpMaximumConnectionsPerHost = 2
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    func query(_ q: [String: String]) async throws -> Data { try await send("/1/query", q) }
    func itemInfo() async throws -> Data { try await send("/info/iteminfo", ["f": "json"]) }

    private func send(_ path: String, _ q: [String: String]) async throws -> Data {
        guard !Config.isOfflineTest, let url = URL(string: Self.service + path) else { throw PPError.offline }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var safe = CharacterSet.alphanumerics; safe.insert(charactersIn: "-._~")
        r.httpBody = Data(q.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&").utf8)
        let (d, resp): (Data, URLResponse)
        do { (d, resp) = try await Self.session.data(for: r) } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw e.code == .timedOut ? PPError.service(504) : PPError.offline
        }
        guard let code = (resp as? HTTPURLResponse)?.statusCode, code == 200 else { throw PPError.service((resp as? HTTPURLResponse)?.statusCode ?? 0) }
        return d
    }
}

/// Made-up squares around the map's centre, for the picture tests (-PPDemo). No Protected Planet data.
struct PPDemo: PPService {
    static var on: Bool { ProcessInfo.processInfo.arguments.contains("-PPDemo") }
    /// The month the made-up service reports; the test moves it on to see an update.
    static var month: String { UserDefaults.standard.string(forKey: "ppDemoMonth") ?? "December 2026" }
    func itemInfo() async throws -> Data {
        if Config.isOfflineTest { throw PPError.offline }
        return Data("{\"snippet\":\"Version: \(Self.month).\",\"accessInformation\":\"[\(Self.month)]\"}".utf8)
    }
    func query(_ q: [String: String]) async throws -> Data {
        if Config.isOfflineTest { throw PPError.offline }
        if q["returnCountOnly"] != nil { return Data("{\"count\":3}".utf8) }
        if q["returnIdsOnly"] != nil { return Data("{\"objectIds\":[1,2,3]}".utf8) }
        let made: [(Int, String, Double, Double, Double)] = [(1, "Made-up Wilderness", -111.95, 34.86, 0.17),
                                                             (2, "Example State Park", -111.77, 34.80, 0.06), (3, "Sample Preserve", -111.74, 34.90, 0.09)]
        let f = made.map { m -> String in
            let (i, n, x, y, d) = m
            let ring: [[Double]] = [[x, y], [x + d, y + d / 4], [x + d * 0.8, y + d], [x, y + d * 0.7], [x, y]]
            return "{\"type\":\"Feature\",\"id\":\(i),\"geometry\":{\"type\":\"Polygon\",\"coordinates\":[\(ring)]},\"properties\":{\"objectid\":\(i),\"name_eng\":\"\(n)\",\"desig_eng\":\"Test area\"}}"
        }
        return Data("{\"type\":\"FeatureCollection\",\"features\":[\(f.joined(separator: ","))]}".utf8)
    }
}

@MainActor
final class PPModel: ObservableObject {
    static let shared = PPModel()

    @Published var on = UserDefaults.standard.bool(forKey: "layerProtected") { didSet { UserDefaults.standard.set(on, forKey: "layerProtected") } }
    @Published var showSheet = false
    @Published private(set) var regions: [PPRegion] = []
    @Published private(set) var latest: PPRelease?
    @Published private(set) var busy: String?             // the region being downloaded or updated
    @Published private(set) var progress = 0.0
    @Published var message: String?
    /// The Explore map's last view, which "Save this area" uses.
    var visible: PPBox?
    /// Size and time of the last shapes read, for the timing test.
    var lastRead = ""
    /// UI tests only: the credit as last shown and the drawing time (the map view hides its own labels from tests).
    @Published var shownCredit = ""
    @Published var timing = ""

    let service: any PPService = PPDemo.on ? PPDemo() : PPLive()
    private var store: PPStore?
    private var job: Task<Void, Never>?
    private var cache: [(level: Int, box: PPBox, shape: MLNShape?, partial: Bool)] = []
    private var savedShapes: [(key: String, shape: MLNShape?)] = []

    private init() {
        var folder = URL.applicationSupportDirectory.appendingPathComponent(PPDemo.on ? "ProtectedPlanetDemo" : "ProtectedPlanet", isDirectory: true)
        if PPDemo.on, ProcessInfo.processInfo.arguments.contains("-PPFresh") {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults.standard.removeObject(forKey: "ppLatest"); UserDefaults.standard.removeObject(forKey: "ppChecked")
        }
        store = try? PPStore(folder: folder,
                             pack: { try ($0 as NSData).compressed(using: .lzfse) as Data },
                             unpack: { try ($0 as NSData).decompressed(using: .lzfse) as Data })
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? folder.setResourceValues(v)
        if let d = UserDefaults.standard.data(forKey: "ppLatest") { latest = try? JSONDecoder().decode(PPRelease.self, from: d) }
        reload()
    }

    private func reload() {
        guard let store else { return }
        regions = store.regions()
        savedShapes.removeAll { s in !regions.contains { key($0) == s.key } }
    }
    private func key(_ r: PPRegion) -> String { "\(r.id)-\(r.downloaded.timeIntervalSince1970)" }
    func isOutdated(_ r: PPRegion) -> Bool { if case .outdated = r.status(latest: latest) { return true }; return false }

    // MARK: release

    /// Asks which release the service has: when the saved regions are opened, and once a day while the layer is used.
    func checkRelease(force: Bool = false) async {
        let last = UserDefaults.standard.double(forKey: "ppChecked")
        guard force || Date().timeIntervalSince1970 - last > 86_400 else { return }
        guard let d = try? await service.itemInfo() else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "ppChecked")
        guard let r = PPRelease.find(itemInfo: d) else { return }
        latest = r
        UserDefaults.standard.set(try? JSONEncoder().encode(r), forKey: "ppLatest")
    }

    // MARK: the map

    /// Lines for the view already in memory, at the right level of detail.
    func cached(_ v: PPView, covering visible: PPBox) -> (shape: MLNShape?, partial: Bool)? {
        cache.last { $0.level == v.level && $0.box.contains(visible) }.map { ($0.shape, $0.partial) }
    }

    func fetch(_ v: PPView) async throws -> (shape: MLNShape?, partial: Bool) {
        var all = PPSites(), page = 0
        // a dense view at the widest zoom can pass one page's 2,000 sites; three pages is where the map stops being readable
        repeat {
            let q = PPQuery.page(v.box, tolerance: v.tolerance, offset: page * PPQuery.pageSize), s = service
            all.add(try await PPRetry.run(tries: 2) { try PPSites(answer: try await s.query(q)) })
            page += 1
        } while all.more && page < 3
        let shape = try await Self.shape(all.features.isEmpty ? nil : try all.geoJSON())
        cache.append((v.level, v.box, shape, all.more))
        if cache.count > 12 { cache.removeFirst() }
        return (shape, all.more)
    }

    nonisolated private static func shape(_ d: Data?) async throws -> MLNShape? {
        guard let d else { return nil }
        let t = Date()
        let s = try MLNShape(data: d, encoding: String.Encoding.utf8.rawValue)
        let note = String(format: "%.0f kB read in %.0f ms", Double(d.count) / 1000, Date().timeIntervalSince(t) * 1000)
        Task { @MainActor in PPModel.shared.lastRead = note }
        return s
    }

    func savedShape(_ r: PPRegion) async -> MLNShape? {
        let k = key(r)
        if let hit = savedShapes.first(where: { $0.key == k }) { return hit.shape }
        guard let store else { return nil }
        let s = await Task.detached { () -> MLNShape? in
            guard let d = try? store.geoJSON(r.id) else { return nil }
            return try? await Self.shape(d)
        }.value
        savedShapes.append((k, s))
        if savedShapes.count > 3 { savedShapes.removeFirst() }
        return s
    }

    // MARK: saved regions

    func save(name: String, box: PPBox) {
        run(id: UUID().uuidString) { [service, store] id, tick in
            guard let store else { throw PPError.storage }
            let (m, d) = try await PPDownload.region(id: id, name: name, box: box, service: service, progress: tick)
            try store.save(m, geoJSON: d)
        }
    }

    func update(_ r: PPRegion) {
        run(id: r.id) { [service, store] _, tick in
            guard let store else { throw PPError.storage }
            _ = try await PPDownload.update(r, store: store, service: service, progress: tick)
        }
    }

    private func run(id: String, _ work: @escaping @Sendable (String, @escaping @Sendable (Int, Int) -> Void) async throws -> Void) {
        guard busy == nil else { return }
        busy = id; progress = 0; message = nil
        let kept = regions.contains { $0.id == id } ? " Your saved copy is unchanged." : ""
        job = Task {
            do {
                // the checks run off the main thread: a dense region is several MB of shapes
                try await work(id) { a, b in Task { @MainActor in self.progress = Double(a) / Double(max(b, 1)) } }
            } catch is CancellationError { message = "Stopped." + kept
            } catch { message = ((error as? PPError) ?? .badAnswer).message + kept }
            busy = nil; job = nil
            reload()
        }
    }
    func stop() { job?.cancel() }
    func delete(_ r: PPRegion) { store?.delete(r.id); reload() }
}

/// What the map's delegate calls. The map always calls it on the main thread, which the compiler can't see.
final class PPHook {
    @MainActor private lazy var overlay = PPOverlay()
    func styleLoaded(_ map: MLNMapView, _ style: MLNStyle, explore: Bool) { MainActor.assumeIsolated { overlay.styleLoaded(map, style, explore: explore) } }
    func moved() { MainActor.assumeIsolated { overlay.moved() } }
    func rendered() { MainActor.assumeIsolated { overlay.rendered() } }
}

/// Draws the boundaries on one map. The map's own code only tells it when the style loads and when the map stops.
@MainActor
final class PPOverlay {
    private weak var map: MLNMapView?
    private let credit = UILabel()
    private var creditBottom: NSLayoutConstraint?
    private var task: Task<Void, Never>?
    private var fetching: PPView?
    private var watch: Set<AnyCancellable> = []
    private var shown: MLNShape?
    private var isExplore = false
    private var drawn: Date?
    private let model = PPModel.shared

    func styleLoaded(_ map: MLNMapView, _ style: MLNStyle, explore: Bool) {
        self.map = map; isExplore = explore; shown = nil
        let src = MLNShapeSource(identifier: "sb-protected", shape: nil, options: nil)
        style.addSource(src)
        let color = UIColor(red: 0.42, green: 0.22, blue: 0.58, alpha: 1)
        let fill = MLNFillStyleLayer(identifier: "sb-protected-fill", source: src)
        fill.fillColor = NSExpression(forConstantValue: color)
        fill.fillOpacity = NSExpression(forConstantValue: 0.07)
        let line = MLNLineStyleLayer(identifier: "sb-protected-line", source: src)
        line.lineColor = NSExpression(forConstantValue: color)
        line.lineOpacity = NSExpression(forConstantValue: 0.8)
        line.lineWidth = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", [8: 0.8, 12: 1.8, 16: 3] as [NSNumber: NSNumber])
        line.lineDashPattern = NSExpression(forConstantValue: [4, 1.5])
        let label = MLNSymbolStyleLayer(identifier: "sb-protected-name", source: src)
        label.text = NSExpression(forKeyPath: "title")
        label.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
        label.textFontSize = NSExpression(forConstantValue: 11.5)
        label.textColor = NSExpression(forConstantValue: color)
        label.textHaloColor = NSExpression(forConstantValue: UIColor.white)
        label.textHaloWidth = NSExpression(forConstantValue: 1.4)
        label.maximumTextWidth = NSExpression(forConstantValue: 8)
        label.minimumZoomLevel = 9
        let trails = style.layer(withIdentifier: "sb-trail-casing")
        for l in [fill, line, label] { if let trails { style.insertLayer(l, below: trails) } else { style.addLayer(l) } }

        if credit.superview == nil {
            credit.font = .systemFont(ofSize: 9.5, weight: .medium)
            credit.textColor = color
            credit.backgroundColor = UIColor.white.withAlphaComponent(0.8)
            credit.numberOfLines = 3   // the note on its own line, then a credit that can take two
            credit.isHidden = true
            credit.accessibilityIdentifier = "protectedCredit"
            credit.translatesAutoresizingMaskIntoConstraints = false
            map.addSubview(credit)
            let top = credit.topAnchor.constraint(equalTo: map.safeAreaLayoutGuide.topAnchor, constant: explore ? 28 : 74)
            NSLayoutConstraint.activate([
                credit.leadingAnchor.constraint(equalTo: map.leadingAnchor, constant: 10),
                credit.trailingAnchor.constraint(lessThanOrEqualTo: map.trailingAnchor, constant: -80), top,
            ])
            model.$on.combineLatest(model.$regions).dropFirst().debounce(for: .milliseconds(50), scheduler: RunLoop.main)
                .sink { [weak self] _ in self?.refresh(wait: 0) }.store(in: &watch)
        }
        refresh(wait: 0)
    }

    func moved() { refresh(wait: 0.4) }

    private func draw(_ s: MLNShape?) {
        guard s !== shown, let src = map?.style?.source(withIdentifier: "sb-protected") as? MLNShapeSource else { return }
        shown = s
        src.shape = s
        drawn = s == nil ? nil : Date()
    }

    /// The first full picture after new shapes were handed to the map.
    func rendered() {
        guard let d = drawn else { return }
        drawn = nil
        let note = model.lastRead + String(format: ", on screen %.0f ms later", Date().timeIntervalSince(d) * 1000)
        if Config.isUITest { model.timing = note }
    }

    private func say(_ extra: String?, release: PPRelease?) {
        let t = (extra.map { $0 + "\n" } ?? "") + "Protected areas: UNEP-WCMC and IUCN, \(release?.label ?? "release unknown"), protectedplanet.net"
        credit.text = t
        credit.isHidden = false
        if Config.isUITest { model.shownCredit = t }
    }

    private func refresh(wait: Double) {
        guard let map else { return }
        let c = map.visibleCoordinateBounds
        guard let seen = PPBox([c.sw.longitude, c.sw.latitude, c.ne.longitude, c.ne.latitude]) else { return }
        if isExplore { model.visible = seen }
        guard model.on else { task?.cancel(); task = nil; fetching = nil; draw(nil); credit.isHidden = true; return }
        let zoom = map.zoomLevel
        // still fetching a box that covers this view: let it finish
        if let f = fetching, let v = PPView(visible: seen, zoom: zoom), f.level == v.level, f.box.contains(seen) { return }
        task?.cancel(); fetching = nil
        task = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            guard !Task.isCancelled else { return }
            await self?.show(seen, zoom)
        }
    }

    private func show(_ seen: PPBox, _ zoom: Double) async {
        // a saved region that covers the view and isn't out of date needs no network
        if let r = model.regions.first(where: { $0.box.contains(seen) && !model.isOutdated($0) }), let s = await model.savedShape(r) {
            guard !Task.isCancelled else { return }
            draw(s); say("Saved: \(r.name)", release: r.release)
            await model.checkRelease()
            return
        }
        guard let v = PPView(visible: seen, zoom: zoom) else {
            if await !showSaved(seen, "Zoom in for the rest") { draw(nil); say("Zoom in to see boundaries", release: model.latest) }
            return
        }
        if let hit = model.cached(v, covering: seen) { draw(hit.shape); say(hit.partial ? "Zoom in to see them all" : nil, release: model.latest); return }
        fetching = v
        defer { if fetching == v { fetching = nil } }
        do {
            await model.checkRelease()
            let got = try await model.fetch(v)
            guard !Task.isCancelled else { return }
            draw(got.shape); say(got.partial ? "Zoom in to see them all" : nil, release: model.latest)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            let why = (error as? PPError) == .offline ? "Offline" : "Service not answering"
            if await !showSaved(seen, why) { draw(nil); say("\(why): no saved boundaries here", release: model.latest) }
        }
    }

    /// The saved region over the middle of the view, or any that touches it.
    private func showSaved(_ seen: PPBox, _ note: String) async -> Bool {
        let x = (seen.w + seen.e) / 2, y = (seen.s + seen.n) / 2
        guard let r = model.regions.first(where: { $0.box.contains(PPBox(x, y, x, y)) }) ?? model.regions.first(where: { $0.box.meets(seen) }),
              let s = await model.savedShape(r), !Task.isCancelled else { return false }
        draw(s)
        say("\(note). Saved: \(r.name)" + (model.isOutdated(r) ? " (newer release out)" : ""), release: r.release)
        return true
    }
}

/// The two rows added to the map's layer menus.
struct PPMenuItems: View {
    @ObservedObject private var model = PPModel.shared
    var body: some View {
        Toggle("Protected areas", isOn: $model.on)
        Button { model.showSheet = true } label: { Label("Save protected areas…", systemImage: "arrow.down.circle") }
    }
}

struct PPSheet: ViewModifier {
    @ObservedObject private var model = PPModel.shared
    func body(content: Content) -> some View {
        content.sheet(isPresented: $model.showSheet) { PPRegionsView() }
            .overlay(alignment: .topTrailing) {
                if Config.isUITest, !model.shownCredit.isEmpty {
                    Text(model.shownCredit + "\n" + model.timing).font(.system(size: 4)).opacity(0.02).allowsHitTesting(false)
                        .accessibilityIdentifier("protectedCredit")
                }
            }
    }
}

/// Save the area on the map, and look after the saved ones.
struct PPRegionsView: View {
    @ObservedObject private var model = PPModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var count: Int?
    @State private var countNote: String?
    @State private var box: PPBox?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Name, like Sedona", text: $name).accessibilityIdentifier("ppName")
                    if let count { Text(count > PPQuery.maxSites ? PPError.tooMany(count).message : "\(count) protected areas on the map right now").foregroundStyle(.secondary) }
                    else { Text(countNote ?? "Counting…").foregroundStyle(.secondary) }
                    Button("Save this area for offline") {
                        if let box { model.save(name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Area \(model.regions.count + 1)" : name, box: box); name = "" }
                    }
                    .disabled(model.busy != nil || box == nil || (count ?? 0) == 0 || (count ?? 0) > PPQuery.maxSites)
                    .accessibilityIdentifier("ppSave")
                    if model.busy != nil {
                        HStack { ProgressView(value: model.progress); Button("Stop") { model.stop() }.buttonStyle(.borderless) }
                    }
                    if let m = model.message { Text(m).foregroundStyle(.orange).accessibilityIdentifier("ppMessage") }
                } header: { Text("The area on the Explore map") }

                Section {
                    if model.regions.isEmpty { Text("Nothing saved yet").foregroundStyle(.secondary) }
                    ForEach(model.regions) { r in row(r) }
                        .onDelete { i in i.map { model.regions[$0] }.forEach(model.delete) }
                } header: { Text("Saved on this phone") } footer: {
                    Text(model.latest.map { "Protected Planet's current release: \($0.label)." } ?? "Current release unknown.")
                }

                Section {
                    Text("UNEP-WCMC and IUCN (\(year)), Protected Planet: The World Database on Protected and Conserved Areas (WDPCA) [On-line], [\(model.latest?.label ?? "release unknown")], Cambridge, UK: UNEP-WCMC and IUCN.").font(.footnote)
                    Link("protectedplanet.net", destination: URL(string: "https://www.protectedplanet.net/")!).font(.footnote)
                    Text("Boundaries are simplified to about 5 m. For personal, noncommercial use; they can't be shared or exported.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Protected areas").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                box = model.visible
                await model.checkRelease(force: true)
                guard let box else { countNote = "Open the Explore map first."; return }
                do { count = try await PPDownload.count(box, model.service) } catch { countNote = ((error as? PPError) ?? .badAnswer).message }
            }
        }
    }

    private var year: String { String(model.latest?.year ?? Calendar.current.component(.year, from: Date())) }

    private func row(_ r: PPRegion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(r.name).font(.headline)
            Text("\(r.sites) areas, \(Units.bytes(r.bytes))").font(.subheadline)
            Text("Release: \(r.release?.label ?? "unknown")").font(.subheadline)
            Text("Downloaded: \(r.downloaded.formatted(date: .abbreviated, time: .shortened))").font(.subheadline)
            HStack(spacing: 18) {
                if case .outdated(let n) = r.status(latest: model.latest) {
                    Button("Update to \(n.label)") { model.update(r) }.fontWeight(.semibold).accessibilityIdentifier("ppUpdate")
                } else {
                    Button("Download again") { model.update(r) }
                }
                Button("Delete", role: .destructive) { model.delete(r) }
            }
            .buttonStyle(.borderless).disabled(model.busy != nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ppRegion")
    }
}
#endif
