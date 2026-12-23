import MapLibre
import SwiftUI
import SwitchbackCore
import UIKit

// MARK: - Activity: the year's numbers, one card per recorded hike, all hikes on one map

enum HikeSort: String, CaseIterable, Identifiable {
    case newest = "Newest", oldest = "Oldest", longest = "Longest", climb = "Most climbing"
    var id: String { rawValue }
}

extension RecordedHike {
    /// "Afternoon hike at Tea Cup Trail to Sugarloaf Summit"
    var title: String {
        let h = Calendar.current.component(.hour, from: start)
        let part = h < 5 ? "Night" : h < 12 ? "Morning" : h < 17 ? "Afternoon" : h < 21 ? "Evening" : "Night"
        return name.isEmpty || name == "Free hike" ? "\(part) hike" : "\(part) hike at \(name)"
    }
}

struct ActivityView: View {
    @EnvironmentObject var store: DataStore
    @State private var query = ""
    @State private var sort = HikeSort.newest
    @State private var showMap = false
    @State private var recap: RecordedHike?

    private var year: Int { Calendar.current.component(.year, from: Date()) }
    private var thisYear: [RecordedHike] { store.hikes.filter { Calendar.current.component(.year, from: $0.start) == year } }

    private var list: [RecordedHike] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let hs = q.isEmpty ? store.hikes : store.hikes.filter { $0.title.lowercased().contains(q) }
        switch sort {
        case .newest: return hs.sorted { $0.start > $1.start }
        case .oldest: return hs.sorted { $0.start < $1.start }
        case .longest: return hs.sorted { $0.distanceM > $1.distanceM }
        case .climb: return hs.sorted { $0.gainM > $1.gainM }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    NavigationLink { YearView(year: year) } label: { yearCard }.buttonStyle(.plain)
                    if !store.hikes.isEmpty {
                        HStack(spacing: 10) {
                            HStack {
                                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                                TextField("Search your hikes", text: $query).textInputAutocapitalization(.never)
                            }
                            .padding(10).background(Color(.tertiarySystemFill), in: Capsule())
                            Menu {
                                Picker("Sort", selection: $sort) { ForEach(HikeSort.allCases) { Text($0.rawValue).tag($0) } }
                            } label: { Image(systemName: "arrow.up.arrow.down").font(.headline).frame(width: 40, height: 40) }
                            .accessibilityLabel("Sort hikes")
                        }
                    } else {
                        Text("Hikes you record in Navigate show up here, each with its map and a recap.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(list) { h in
                        NavigationLink { HikeDetailView(hike: h, recap: $recap) } label: { HikeCard(hike: h, recap: $recap) }
                            .buttonStyle(.plain)
                    }
                }
                .padding()
                .padding(.bottom, 60)
            }
            .overlay(alignment: .bottom) {
                if !store.hikes.isEmpty {
                    Button { showMap = true } label: {
                        Label("Map", systemImage: "map.fill").font(.headline)
                            .padding(.horizontal, 22).padding(.vertical, 12)
                            .background(Color.brand, in: Capsule()).foregroundStyle(.white).shadow(radius: 4)
                    }
                    .padding(.bottom, 14)
                    .accessibilityIdentifier("allHikesMap")
                }
            }
            .navigationTitle("Activity")
            .sheet(isPresented: $showMap) { AllHikesMapView(hikes: store.hikes) }
            .fullScreenCover(item: $recap) { h in RecapView(hike: h) }
        }
    }

    private var yearCard: some View {
        let hs = thisYear
        let miles = hs.reduce(0) { $0 + $1.distanceM }
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "\(year)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                HStack(spacing: 22) {
                    VStack(alignment: .leading) { Text("\(hs.count)").font(.title.bold()); Text(hs.count == 1 ? "Activity" : "Activities").font(.caption) }
                    VStack(alignment: .leading) { Text(Units.miles(miles)).font(.title.bold()); Text("Distance").font(.caption) }
                    VStack(alignment: .leading) { Text(Units.feet(hs.reduce(0) { $0 + $1.gainM })).font(.title.bold()); Text("Climbed").font(.caption) }
                }
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityIdentifier("yearStats")
    }
}

/// The year month by month.
struct YearView: View {
    @EnvironmentObject var store: DataStore
    var year: Int
    var body: some View {
        let hs = store.hikes.filter { Calendar.current.component(.year, from: $0.start) == year }
        let byMonth = Dictionary(grouping: hs) { Calendar.current.component(.month, from: $0.start) }
        List {
            Section {
                HStack {
                    StatTile(title: "Hikes", value: "\(hs.count)")
                    StatTile(title: "Distance", value: Units.miles(hs.reduce(0) { $0 + $1.distanceM }))
                    StatTile(title: "Climbed", value: Units.feet(hs.reduce(0) { $0 + $1.gainM }))
                }
                HStack {
                    StatTile(title: "Moving time", value: Units.clock(seconds: hs.reduce(0) { $0 + $1.movingSeconds }))
                    StatTile(title: "Longest", value: Units.miles(hs.map(\.distanceM).max() ?? 0))
                }
            }
            Section("By month") {
                ForEach(byMonth.keys.sorted(by: >), id: \.self) { m in
                    let ms = byMonth[m] ?? []
                    HStack {
                        Text(Calendar.current.monthSymbols[m - 1])
                        Spacer()
                        Text("\(ms.count) · \(Units.miles(ms.reduce(0) { $0 + $1.distanceM }))").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(String(year))
    }
}

struct HikeCard: View {
    var hike: RecordedHike
    @Binding var recap: RecordedHike?
    @State private var gpx: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HikeMapImage(hike: hike).frame(height: 180).clipShape(RoundedRectangle(cornerRadius: 16))
            Text(hike.title).font(.headline).lineLimit(2)
            Text(hike.start.formatted(date: .abbreviated, time: .shortened)).font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 18) {
                stat(Units.miles(hike.distanceM), "Distance")
                stat(Units.feet(hike.gainM), "Elev. gain")
                stat(Units.shortDuration(minutes: Int(hike.movingSeconds / 60)), "Moving time")
            }
            HStack(spacing: 10) {
                if let gpx {
                    ShareLink(item: gpx) { Label("GPX", systemImage: "square.and.arrow.down") }
                        .buttonStyle(.bordered)
                }
                Button { recap = hike } label: { Label("Recap", systemImage: "play.fill").foregroundStyle(.white) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("recapButton")
            }
        }
        .contentShape(Rectangle())
        .task { gpx = HikeFiles.gpx(hike) }
        .accessibilityIdentifier("hikeRow")
    }

    private func stat(_ v: String, _ t: String) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(v).font(.subheadline.weight(.semibold)); Text(t).font(.caption).foregroundStyle(.secondary) }
    }
}

/// Everything about one hike, with what Activity showed before (alerts, battery, delete).
struct HikeDetailView: View {
    @EnvironmentObject var store: DataStore
    @Environment(\.dismiss) private var dismiss
    var hike: RecordedHike
    @Binding var recap: RecordedHike?
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                HikeMapImage(hike: hike).frame(height: 240).listRowInsets(EdgeInsets())
            }
            Section {
                Text(hike.title).font(.headline)
                Text("\(hike.start.formatted(date: .complete, time: .shortened)) to \(hike.end.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    StatTile(title: "Distance", value: Units.miles(hike.distanceM))
                    StatTile(title: "Elev. gain", value: Units.feet(hike.gainM))
                    StatTile(title: "Moving", value: Units.clock(seconds: hike.movingSeconds))
                }
                if hike.distanceM > 0, hike.movingSeconds > 0 {
                    Text("Average pace \(Units.pace(meters: hike.distanceM, seconds: hike.movingSeconds)) · descent \(Units.feet(hike.lossM))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let n = hike.offRouteAlerts, n > 0 {
                    Text("\(n) off-route alert\(n == 1 ? "" : "s")").foregroundStyle(.orange)
                }
                if let a = hike.batteryStart, let b = hike.batteryEnd {
                    let hours = max(hike.end.timeIntervalSince(hike.start) / 3600, 0.01)
                    Text("Battery \(Int((a * 100).rounded()))% → \(Int((b * 100).rounded()))% (\(String(format: "%.0f", Double(a - b) * 100 / hours))% an hour)")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Button { recap = hike } label: { Label("Play recap", systemImage: "play.fill") }
                if let u = HikeFiles.gpx(hike) { ShareLink(item: u) { Label("Export GPX", systemImage: "square.and.arrow.up") } }
                Button("Delete this hike", role: .destructive) { confirm = true }
            }
        }
        .navigationTitle("Hike")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete this hike?", isPresented: $confirm) {
            Button("Delete", role: .destructive) { store.deleteHike(hike); HikeFiles.remove(hike); dismiss() }
        }
    }
}

enum HikeFiles {
    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("hike-maps", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func image(_ h: RecordedHike) -> URL { dir.appendingPathComponent("\(h.id.uuidString).png") }
    static func gpx(_ h: RecordedHike) -> URL? {
        guard h.path.count > 1 else { return nil }
        let safe = h.title.replacingOccurrences(of: "/", with: "-")
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).gpx")
        do { try GPX.track(name: h.title, points: h.path).write(to: u, atomically: true, encoding: .utf8); return u } catch { return nil }
    }
    static func remove(_ h: RecordedHike) { try? FileManager.default.removeItem(at: image(h)) }
}

/// The walked route on a map, drawn once into a saved picture so the list scrolls smoothly and works offline.
/// Without a map picture (offline the first time), the route alone is drawn, and the picture is made later.
struct HikeMapImage: View {
    var hike: RecordedHike
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                TrailShape(coords: hike.path, color: Color(MapColors.walked)).background(TrailShape.background)
            }
        }
        .clipped()
        .task(id: hike.id) { image = await HikeSnapshots.shared.picture(for: hike) }
    }
}

@MainActor
final class HikeSnapshots {
    static let shared = HikeSnapshots()
    private var running: Set<UUID> = []

    func picture(for h: RecordedHike) async -> UIImage? {
        let url = HikeFiles.image(h)
        if let img = UIImage(contentsOfFile: url.path) { return img }
        guard h.path.count > 1, !running.contains(h.id), !Config.isOfflineTest else { return nil }
        running.insert(h.id); defer { running.remove(h.id) }
        let lons = h.path.map(\.lon), lats = h.path.map(\.lat)
        let padLon = max(0.002, (lons.max()! - lons.min()!) * 0.12), padLat = max(0.002, (lats.max()! - lats.min()!) * 0.12)
        let bounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: lats.min()! - padLat, longitude: lons.min()! - padLon),
                                         ne: CLLocationCoordinate2D(latitude: lats.max()! + padLat, longitude: lons.max()! + padLon))
        let opts = MLNMapSnapshotOptions(styleURL: Config.styleURL, camera: MLNMapCamera(), size: CGSize(width: 700, height: 420))
        opts.coordinateBounds = bounds
        let snap = MLNMapSnapshotter(options: opts)
        let result: MLNMapSnapshot? = await withCheckedContinuation { cont in
            snap.start { s, _ in _ = snap; cont.resume(returning: s) }
        }
        guard let s = result else { return nil }
        let img = UIGraphicsImageRenderer(size: s.image.size).image { ctx in
            s.image.draw(at: .zero)
            let pts = h.path.map { s.point(for: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)) }
            let p = UIBezierPath()
            p.move(to: pts[0]); for q in pts.dropFirst() { p.addLine(to: q) }
            p.lineJoinStyle = .round; p.lineCapStyle = .round
            UIColor.white.setStroke(); p.lineWidth = 7; p.stroke()
            MapColors.walked.setStroke(); p.lineWidth = 4; p.stroke()
            for (pt, color) in [(pts[0], MapColors.trail), (pts[pts.count - 1], UIColor.systemRed)] {
                let r = CGRect(x: pt.x - 7, y: pt.y - 7, width: 14, height: 14)
                UIColor.white.setFill(); UIBezierPath(ovalIn: r.insetBy(dx: -2, dy: -2)).fill()
                color.setFill(); UIBezierPath(ovalIn: r).fill()
            }
        }
        try? img.pngData()?.write(to: HikeFiles.image(h), options: .atomic)
        return img
    }
}

/// Every recorded hike on one map.
struct AllHikesMapView: View {
    @Environment(\.dismiss) private var dismiss
    var hikes: [RecordedHike]
    var body: some View {
        NavigationStack {
            HikesMap(paths: hikes.map(\.path)).ignoresSafeArea(edges: .bottom)
                .navigationTitle("All hikes").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct HikesMap: UIViewRepresentable {
    var paths: [[LonLat]]
    func makeCoordinator() -> C { C(paths) }
    func makeUIView(context: Context) -> MLNMapView {
        let m = MLNMapView(frame: .zero, styleURL: Config.styleURL)
        m.delegate = context.coordinator
        m.logoView.isHidden = true
        let all = paths.flatMap { $0 }
        if let lo = all.map(\.lon).min(), let hi = all.map(\.lon).max(), let la = all.map(\.lat).min(), let lb = all.map(\.lat).max() {
            DispatchQueue.main.async {
                m.setVisibleCoordinateBounds(MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: la, longitude: lo),
                                                                 ne: CLLocationCoordinate2D(latitude: lb, longitude: hi)),
                                             edgePadding: UIEdgeInsets(top: 50, left: 30, bottom: 50, right: 30), animated: false)
            }
        }
        return m
    }
    func updateUIView(_ uiView: MLNMapView, context: Context) {}
    final class C: NSObject, MLNMapViewDelegate {
        let paths: [[LonLat]]
        init(_ p: [[LonLat]]) { paths = p }
        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            var feats: [MLNShape & MLNFeature] = []
            for p in paths where p.count > 1 {
                var c = p.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                feats.append(MLNPolylineFeature(coordinates: &c, count: UInt(c.count)))
            }
            let src = MLNShapeSource(identifier: "hikes", shape: MLNShapeCollectionFeature(shapes: feats), options: nil)
            style.addSource(src)
            let casing = MLNLineStyleLayer(identifier: "hikes-casing", source: src)
            casing.lineColor = NSExpression(forConstantValue: UIColor.white); casing.lineWidth = NSExpression(forConstantValue: 6)
            style.addLayer(casing)
            let line = MLNLineStyleLayer(identifier: "hikes-line", source: src)
            line.lineColor = NSExpression(forConstantValue: MapColors.walked); line.lineWidth = NSExpression(forConstantValue: 3.5)
            style.addLayer(line)
        }
    }
}


// MARK: - Recap: the route draws itself while the numbers count up

struct RecapView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("recapSatellite") private var recapSatellite = true
    var hike: RecordedHike
    @State private var shown = 0          // points of the route drawn so far
    @State private var map: MLNMapView?
    @State private var playing = true
    @State private var shareImage: UIImage?

    private let seconds = 12.0
    private var cum: [Double] {
        var out = [0.0]
        for (a, b) in zip(hike.path, hike.path.dropFirst()) { out.append(out.last! + Geo.distance(a, b)) }
        return out
    }
    private var fraction: Double {
        guard hike.path.count > 1, let total = cum.last, total > 0 else { return 1 }
        return cum[min(shown, hike.path.count - 1)] / total
    }
    private var satellite: Bool { recapSatellite && NetState.shared.online }

    var body: some View {
        ZStack(alignment: .top) {
            TrailMap(mode: .detail, walked: Array(hike.path.prefix(max(shown, 2))), showsUser: false,
                     cameraBounds: bbox, onMapReady: { map = $0 }, buildings3D: true, satellite: satellite)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.headline).padding(12).background(.regularMaterial, in: Circle()) }
                    Spacer()
                    if let shareImage {
                        ShareLink(item: Image(uiImage: shareImage), preview: SharePreview(hike.title, image: Image(uiImage: shareImage))) {
                            Image(systemName: "square.and.arrow.up").font(.headline).padding(12).background(.regularMaterial, in: Circle())
                        }
                        .accessibilityIdentifier("shareRecap")
                    }
                }
                Spacer()
                VStack(alignment: .leading, spacing: 8) {
                    Text(hike.title).font(.headline).lineLimit(2)
                    HStack(spacing: 22) {
                        counter(Units.miles(hike.distanceM * fraction), "Distance")
                        counter(Units.feet(hike.gainM * fraction), "Elev. gain")
                        counter(Units.clock(seconds: hike.movingSeconds * fraction), "Time")
                    }
                    HStack {
                        Button { replay() } label: { Label(playing ? "Playing" : "Play again", systemImage: "arrow.counterclockwise") }
                            .disabled(playing)
                        Spacer()
                        Text(satellite ? "Imagery: USGS · EOX Sentinel-2" : "Switchback map").font(.caption2).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
            .padding()
        }
        .task { await play() }
        .task { shareImage = await shareCard() }
    }

    private var bbox: [Double]? {
        guard let lo = hike.path.map(\.lon).min(), let hi = hike.path.map(\.lon).max(),
              let la = hike.path.map(\.lat).min(), let lb = hike.path.map(\.lat).max() else { return nil }
        return [lo, la, hi, lb]
    }

    private func counter(_ v: String, _ t: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).font(.title3.weight(.bold)).monospacedDigit().contentTransition(.numericText())
            Text(t).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func replay() { shown = 0; playing = true; Task { await play() } }

    /// About 30 steps a second for 12 seconds; the camera follows the head of the line, tilted.
    @MainActor private func play() async {
        let n = hike.path.count
        guard n > 1 else { shown = n; playing = false; return }
        try? await Task.sleep(nanoseconds: 900_000_000)   // let the map load first
        let steps = Int(seconds * 30)
        for i in 1...steps {
            if Task.isCancelled { return }
            let idx = min(n - 1, Int(Double(n - 1) * Double(i) / Double(steps)))
            shown = idx + 1
            if let map, i % 3 == 0 {
                let head = hike.path[idx], back = hike.path[max(0, idx - 15)]
                let heading = Geo.bearing(back, head)
                let cam = MLNMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: head.lat, longitude: head.lon),
                                       acrossDistance: 1800, pitch: 55, heading: heading)
                map.setCamera(cam, withDuration: 0.1, animationTimingFunction: nil, completionHandler: nil)
            }
            try? await Task.sleep(nanoseconds: 33_000_000)
        }
        shown = n
        playing = false
        // finish on the whole route
        if let map, let b = bbox {
            let bounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: b[1], longitude: b[0]), ne: CLLocationCoordinate2D(latitude: b[3], longitude: b[2]))
            let cam = map.cameraThatFitsCoordinateBounds(bounds, edgePadding: UIEdgeInsets(top: 80, left: 40, bottom: 220, right: 40))
            cam.pitch = 45
            map.setCamera(cam, withDuration: 1.2, animationTimingFunction: nil, completionHandler: nil)
        }
    }

    /// The picture to share: the hike's own map picture (Switchback map, no aerial imagery) with its numbers.
    private func shareCard() async -> UIImage? {
        guard let pic = await HikeSnapshots.shared.picture(for: hike) else { return nil }
        let w = pic.size.width, h = pic.size.height + 150
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h)).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(x: 0, y: 0, width: w, height: h))
            pic.draw(at: .zero)
            let title = hike.title as NSString
            title.draw(in: CGRect(x: 24, y: pic.size.height + 16, width: w - 48, height: 40),
                       withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24), .foregroundColor: UIColor.black])
            let line = "\(Units.miles(hike.distanceM))   ·   \(Units.feet(hike.gainM)) gain   ·   \(Units.clock(seconds: hike.movingSeconds))" as NSString
            line.draw(at: CGPoint(x: 24, y: pic.size.height + 62), withAttributes: [.font: UIFont.systemFont(ofSize: 22), .foregroundColor: UIColor.darkGray])
            let foot = "\(hike.start.formatted(date: .abbreviated, time: .omitted)) · Switchback · map data © OpenStreetMap contributors" as NSString
            foot.draw(at: CGPoint(x: 24, y: pic.size.height + 108), withAttributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.gray])
        }
    }
}
