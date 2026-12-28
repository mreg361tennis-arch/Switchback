import MapKit
import SwiftUI
import SwitchbackCore

/// Directions like Apple Maps' From/To panel. Each end can be your location, a place from search,
/// a saved place or a spot picked on the map. The walk follows trails; a drive to the trailhead is
/// handed to Apple Maps.
struct DirectionsView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var loc = OneShotLocation()

    @State var to: Place?
    @State var from: Place? = nil
    /// Several options for places; one for a trail's own start.
    var alternatives = true

    @State private var picking: End?
    @State private var pickOnMap: End?
    @State private var options: [DirectionOption] = []
    @State private var selected = 0
    @State private var trailheadChoices: [(Place, Double)] = []
    @State private var walkStart: Place?
    @State private var problem: String?
    /// Another place of the same name that trails do reach ("Did you mean Sugar Loaf Summit near Sedona?")
    @State private var suggestion: Place?
    @State private var savedNote: String?
    @State private var photo: UIImage?
    /// Suggested hikes to this landmark from different sides ("Cathedral Rock via Baldwin"), from the data.
    @State private var suggested: [Trail] = []
    @State private var pickedSuggestion: Trail?
    @State private var loadedFor: [String] = []
    /// A suggested hike's own page, opened over Directions; closing it leaves the same hike picked.
    @State private var cardFor: Trail?

    enum End: String, Identifiable { case from, to; var id: String { rawValue } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DrawMap(route: pickedSuggestion?.coords ?? (options.indices.contains(selected) ? options[selected].trail.coords : []),
                        taps: [pickedSuggestion?.start ?? walkStart?.coord ?? from?.coord].compactMap { $0 },
                        bounds: mapBounds, endPin: to?.coord, endName: to?.name, trailLines: nearbyLines, onTap: { p in
                            guard let end = pickOnMap else { return }
                            let place = Place(name: "Dropped pin", kind: "pin", coord: p)
                            if end == .from { from = place } else { to = place }
                            pickOnMap = nil
                            compute()
                        })
                    .frame(height: 260)
                    .overlay(alignment: .top) {
                        if let e = pickOnMap {
                            Text("Tap the map to set \(e == .from ? "the start" : "the destination")")
                                .font(.callout).padding(8).background(.regularMaterial, in: Capsule()).padding(8)
                        }
                    }
                List {
                    Section {
                        HStack(spacing: 8) {
                            VStack(spacing: 0) {
                                endRow("From", from?.name ?? (loc.location != nil ? "My location" : "Choose a start"), .from)
                                Divider().padding(.vertical, 8)
                                endRow("To", to?.name ?? "Choose a destination", .to)
                            }
                            // swap the two ends, like Apple Maps
                            Button { swapEnds() } label: {
                                Image(systemName: "arrow.up.arrow.down").font(.headline).frame(width: 36, height: 36)
                                    .background(Color(.tertiarySystemFill), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(to == nil || (from == nil && loc.location == nil))
                            .accessibilityLabel("Swap start and destination")
                            .accessibilityIdentifier("swapEnds")
                        }
                        if let f = from, f.kind != "me" {
                            if f.drivable == false {
                                if let pk = NearestParking.pick(for: f.coord, places: store.places, trails: store.trails, builder: store.routeBuilder(at: f.coord)) {
                                    Button { openDrive(to: pk.coord) } label: {
                                        Label("Drive to nearest parking: \(pk.name)", systemImage: "car.fill").font(.headline)
                                    }
                                    .accessibilityIdentifier("driveToParking")
                                    Text(NearestParking.walkLine(pk, to: f.name)).font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("No road or car park is mapped near \(f.name).").font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                Button { openDrive(to: f.driveTo ?? f.coord) } label: {
                                    Label("Drive to \(f.name)", systemImage: "car.fill").font(.headline)
                                }
                                .accessibilityIdentifier("driveToFrom")
                            }
                        }
                    }
                    if let p = problem {
                        Section {
                            Text(p).foregroundStyle(.secondary)
                            if let s = suggestion {
                                Button { to = s; compute() } label: {
                                    Label("Go to \(s.name)\(s.near.map { " near \($0)" } ?? "") instead", systemImage: "arrow.triangle.turn.up.right.diamond")
                                }
                                .accessibilityIdentifier("directionsSuggestion")
                            }
                        }
                    }
                    if let w = walkStart, w.id != from?.id, w.kind != "me", !options.isEmpty {
                        Section {
                            Button { openDrive(to: w.driveTo ?? w.coord) } label: {
                                Label("Drive to \(w.name) in Apple Maps", systemImage: "car.fill")
                            }
                            .accessibilityIdentifier("driveLeg")
                        } footer: { Text("Your start is away from the trails, so the walk starts at \(w.name).") }
                    }
                    if !options.isEmpty {
                        Section {
                            if let photo {
                                Image(uiImage: photo).resizable().scaledToFill().frame(height: 150).clipped()
                                    .listRowInsets(EdgeInsets())
                            }
                            ForEach(Array(options.enumerated()), id: \.element.id) { i, o in optionRow(i, o) }
                        } header: { Text(options.count > 1 ? "Ways to walk there" : "Walk") }
                    }
                    if !suggested.isEmpty {
                        Section {
                            ForEach(suggested) { t in suggestionRow(t) }
                        } header: { Text("Suggested hikes") } footer: {
                            Text("Worked out from the trail map, from different sides. To start somewhere else, choose a start above.")
                        }
                    } else if trailheadChoices.count > 1 {
                        Section("Start from another trailhead") {
                            ForEach(trailheadChoices, id: \.0.id) { th, d in
                                Button {
                                    from = th; compute()
                                } label: {
                                    HStack { Text(th.name); Spacer(); Text(Units.miles(d) + " away").foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                    if let s = savedNote { Section { Text(s).foregroundStyle(.secondary) } }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Directions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(item: $picking) { end in
                PlacePicker(title: end == .from ? "Start" : "Destination", allowMyLocation: end == .from,
                            onPick: { p in
                                if end == .from { from = p } else { to = p }
                                picking = nil; compute()
                            },
                            onPickOnMap: { picking = nil; pickOnMap = end })
                    .environmentObject(store)
            }
            .sheet(item: $cardFor) { t in NavigateTrailCard(trail: t).environmentObject(store) }
            .onAppear { loc.request() }
            .onChange(of: loc.location) { _, _ in if from == nil { compute() } }
            .task { compute(); await loadPhoto() }
        }
    }

    private func endRow(_ label: String, _ value: String, _ end: End) -> some View {
        Button { picking = end } label: {
            HStack {
                Text(label).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                Text(value).foregroundStyle(.primary).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        // a plain style keeps each button to its own line; with the default style a tap anywhere in the List row
        // fires every button in it, and To (the last) won
        .buttonStyle(.plain)
        .accessibilityIdentifier("directions-\(end.rawValue)")
    }

    private func suggestionRow(_ t: Trail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { pickedSuggestion = pickedSuggestion?.id == t.id ? nil : t } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(t.name).font(.headline).foregroundStyle(.primary)
                        if pickedSuggestion?.id == t.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.brand) }
                    }
                    if let st = t.subtitle, !st.isEmpty { Text("From \(st)").font(.subheadline).foregroundStyle(.secondary) }
                    if let w = t.wetCrossing { Label(w, systemImage: "drop.triangle").font(.caption).foregroundStyle(.orange) }
                    if let n = t.endNote { Label(n, systemImage: "arrow.up.to.line").font(.caption).foregroundStyle(.orange) }
                    HStack(spacing: 8) {
                        DifficultyBadge(difficulty: t.difficulty)
                        Text(t.lengthText); Text("·")
                        Text(Units.feet(t.gainM) + " climb"); Text("·")
                        Text(t.routeLabel)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            if pickedSuggestion?.id == t.id {
                HStack {
                    Button {
                        app.pendingNavigationTrail = t
                        app.tab = .navigate
                        dismiss()
                    } label: { StartLabel() }
                        .buttonStyle(.borderedProminent)
                    Button { cardFor = t } label: { Label("Trail card", systemImage: "info.circle") }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("suggestionCard")
                }
            }
        }
        .accessibilityIdentifier("suggestedHike-\(t.name)")
    }

    private func optionRow(_ i: Int, _ o: DirectionOption) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { selected = i } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(o.label).font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.brand.opacity(0.15), in: Capsule()).foregroundStyle(Color.brand)
                        if i == selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.brand) }
                    }
                    Text(o.title).font(.headline).foregroundStyle(.primary)
                    if let r = o.reason { Text(r).font(.subheadline).foregroundStyle(Color.brand) }
                    HStack(spacing: 8) {
                        DifficultyBadge(difficulty: o.trail.difficulty)
                        Text(Units.feet(o.trail.gainM) + " climb"); Text("·")
                        Text(Units.duration(minutes: o.trail.minutes))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    // one rule everywhere: the whole walk first (round trip, or the full loop), each way beside it
                    Group {
                        if o.label == "Loop" {
                            Text("\(Units.miles(o.trail.lengthM)) loop" + (o.shared.map { $0 > 50 ? ", \(Units.miles($0)) of it walked both ways" : "" } ?? "")
                                 + (options.first.map { " · the direct way there and back is \(Units.miles($0.trail.lengthM))" } ?? ""))
                        } else {
                            Text("\(Units.miles(o.trail.lengthM)) round trip · \(Units.miles(o.trail.oneWayM)) each way")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            if i == selected {
                // the whole walk's climb before Start: there and back mirrored, steep climbs in orange and red
                let full = NavigationEngine(trail: o.trail).fullProfile
                if full.count > 1 {
                    ElevationChart(profile: full, compact: true).frame(height: 56)
                        .accessibilityLabel("Elevation along this route")
                        .accessibilityIdentifier("directionsChart")
                }
                HStack {
                    Button {
                        app.pendingNavigationTrail = o.trail
                        app.tab = .navigate
                        dismiss()
                    } label: { StartLabel() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("directionsStart")
                    Button {
                        var t = o.trail
                        t.id = "custom-" + UUID().uuidString.prefix(8).lowercased()
                        t.name = o.title + (o.label == "Loop" ? " Loop" : "")
                        store.saveRoute(t)
                        savedNote = "Saved \(t.name) to Saved > My routes."
                    } label: { Label("Save", systemImage: "bookmark") }
                        .buttonStyle(.bordered)
                }
            }
        }
        .accessibilityIdentifier("directionOption-\(o.label)")
    }

    /// The trails around the two ends, drawn under the route.
    private var nearbyLines: [[LonLat]] {
        guard let b = mapBounds else { return [] }
        let pad = 0.02
        return store.trails.filter { t in
            !t.isCombo && t.bbox.count == 4 && t.bbox[2] >= b[0] - pad && t.bbox[0] <= b[2] + pad && t.bbox[3] >= b[1] - pad && t.bbox[1] <= b[3] + pad
        }.flatMap { $0.display.isEmpty ? [$0.coords] : $0.display }
    }

    /// The whole picked hike, its start and her location (when she's within 30 km), and the destination.
    private var mapBounds: [Double]? {
        let route = pickedSuggestion?.coords ?? (options.indices.contains(selected) ? options[selected].trail.coords : [])
        var pts = route + [from?.coord, to?.coord].compactMap { $0 }
        if from == nil, let here = loc.location, to.map({ Geo.distance(here, $0.coord) < 30_000 }) ?? true { pts.append(here) }
        guard !pts.isEmpty else { return store.regionInfos.first?.bbox }
        let lons = pts.map(\.lon), lats = pts.map(\.lat)
        let pad = 0.01
        return [lons.min()! - pad, lats.min()! - pad, lons.max()! + pad, lats.max()! + pad]
    }

    /// Trailheads named in the data that a car can reach, as possible walk starts.
    private var trailheadPlaces: [Place] {
        store.places.filter { $0.kind == "trailhead" && $0.drivable != false }
    }

    private func swapEnds() {
        let r = Place.swapped(from: from, to: to, here: loc.location)
        from = r.from; to = r.to
        compute()
    }

    private func compute() {
        let single = store.routeBuilder(at: to?.coord ?? from?.coord)
        compute(with: single)
        guard options.isEmpty, suggested.isEmpty, to != nil else { return }
        // 0.7.5: a trip into a neighbouring map square: the squares around both ends, joined at shared junctions
        let trip = store.tripBuilder(from: from?.coord ?? loc.location, to: to?.coord)
        if let jb = trip.builder, jb !== single {
            let firstProblem = problem, firstSuggestion = suggestion
            compute(with: jb)
            if options.isEmpty && trip.missing.isEmpty { problem = firstProblem; suggestion = firstSuggestion }
        }
        // squares the trip may cross that aren't on the phone: load them once and try again, never a half route
        if options.isEmpty, !trip.missing.isEmpty {
            let ids = trip.missing.map(\.id)
            if loadedFor != ids {
                loadedFor = ids
                problem = "Loading the map square\(ids.count == 1 ? "" : "s") this trip crosses…"
                Task { @MainActor in await store.openAreas(ids); compute() }
            } else {
                problem = "This trip crosses into a map square that isn't on your phone yet. Connect to the internet and try again."
            }
        }
    }

    private func compute(with builder: RouteBuilder?) {
        options = []; problem = nil; suggestion = nil; selected = 0; trailheadChoices = []; walkStart = nil
        pickedSuggestion = nil
        // until a start is chosen, a landmark lists its suggested hikes instead of guessing a trailhead
        suggested = from == nil ? Array(store.vias(to: to?.name ?? "").prefix(3)) : []
        guard let b = builder else { problem = "Directions need the latest trail data. Connect to the internet once and open the app again."; return }
        guard let to else { return }
        guard let toPt = b.snap(to.coord, within: 400) else {
            // a hill of the same name that a trail does reach, nearest first
            let same = store.places.filter { $0.id != to.id && $0.kind == to.kind && $0.coreName == to.coreName }
                .sorted { Geo.distance($0.coord, to.coord) < Geo.distance($1.coord, to.coord) }
            if let s = same.first(where: { b.snap($0.coord, within: 400) != nil }) {
                problem = "No trail comes within a quarter mile of this \(to.name)\(to.near.map { " (near \($0))" } ?? "")."
                suggestion = s
                return
            }
            // otherwise the nearest trail, one of the same name first ("Soldier Pass" -> Soldier Pass Trail)
            let kind = to.kindLabel.lowercased()
            if let near = nearestTrail(to) {
                problem = "\(to.name) is a \(kind) \(Units.miles(near.1)) from the nearest trail. \(near.0.name) passes that close to it."
                suggestion = Place(name: near.0.name, kind: "trail", coord: near.2)
            } else {
                problem = "\(to.name) is a \(kind) with no trail within about a mile."
            }
            return
        }
        // where the walk starts: the start itself if it's on a trail, otherwise the trailhead with the shortest walk
        let startCoord = from?.coord ?? loc.location
        let nearby = trailheadPlaces.map { ($0, Geo.distance($0.coord, to.coord)) }.sorted { $0.1 < $1.1 }.prefix(5)
        trailheadChoices = Array(nearby.prefix(3))
        var startPt: NetPoint?
        if let s = startCoord, let p = b.snap(s, within: 300) {
            startPt = p
            walkStart = from ?? Place(name: "My location", kind: "me", coord: s)
        } else if !suggested.isEmpty {
            return      // not near a trail: the suggested hikes are the choices
        } else {
            var best: (Place, NetPoint, Double)?
            for (th, _) in nearby {
                guard let p = b.snap(th.coord, within: 300), let path = b.path(from: p, to: toPt) else { continue }
                let len = path.reduce(0) { $0 + $1.length }
                if len < (best?.2 ?? .infinity) { best = (th, p, len) }
            }
            if let best { startPt = best.1; walkStart = best.0 }
        }
        guard let a = startPt else {
            problem = startCoord == nil ? "Choose a start, or allow location." : "No trailhead with a trail to \(to.name) was found nearby."
            return
        }
        let marks = store.places.filter { ["viewpoint", "peak", "arch", "waterfall", "spring", "cave", "pool", "rock"].contains($0.kind) && $0.id != to.id }
        options = b.directions(from: a, to: toPt, landmarks: marks, alternatives: alternatives)
        if options.isEmpty {
            if Geo.distance(a.point, toPt.point) < 60 { problem = "\(walkStart?.name ?? "The start") is already at \(to.name)." }
            else { problem = "The trails here don't connect \(walkStart?.name ?? "the start") with \(to.name)." }
        }
    }

    /// The trail closest to a place that the trails don't reach, within 1.5 km: one that shares the place's name
    /// if there is one (and it is no more than twice as far), else the nearest.
    private func nearestTrail(_ p: Place) -> (Trail, Double, LonLat)? {
        var best: (Trail, Double, LonLat)?, named: (Trail, Double, LonLat)?
        let core = p.coreName
        for t in store.trails where !t.isCombo && !t.isCustom && t.coords.count > 1 {
            let pr = Polyline(t.coords).project(p.coord)
            guard pr.distanceFromLine < 1500 else { continue }
            let hit = (t, pr.distanceFromLine, pr.point)
            if pr.distanceFromLine < (best?.1 ?? .infinity) { best = hit }
            if !core.isEmpty, Place(name: t.name, kind: "trail", coord: t.start).coreName.hasPrefix(core),
               pr.distanceFromLine < (named?.1 ?? .infinity) { named = hit }
        }
        if let named, let best, named.1 <= max(2 * best.1, best.1 + 200) { return named }
        return best
    }

    private func openDrive(to p: LonLat) {
        let lat = String(format: "%.6f", p.lat), lon = String(format: "%.6f", p.lon)
        if let u = URL(string: "https://maps.apple.com/?daddr=\(lat),\(lon)&dirflg=d") { UIApplication.shared.open(u) }
    }

    /// One Commons photo taken near the destination (a single request, only when Directions opens).
    private func loadPhoto() async {
        guard !Config.isOfflineTest, let to else { return }
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        c.queryItems = [.init(name: "action", value: "query"), .init(name: "format", value: "json"),
                        .init(name: "generator", value: "geosearch"), .init(name: "ggscoord", value: "\(to.coord.lat)|\(to.coord.lon)"),
                        .init(name: "ggsradius", value: "500"), .init(name: "ggsnamespace", value: "6"), .init(name: "ggslimit", value: "10"),
                        .init(name: "prop", value: "imageinfo"), .init(name: "iiprop", value: "url|extmetadata"),
                        .init(name: "iiextmetadatafilter", value: "Categories|ImageDescription|ObjectName"), .init(name: "iiurlwidth", value: "800")]
        guard let url = c.url, let obj = try? await Net.json(url),
              let pages = (obj["query"] as? [String: Any])?["pages"] as? [String: [String: Any]] else { return }
        let key = NameMatch.words(to.name)
        let ranked = pages.values.compactMap { v -> (Int, URL)? in
            guard let t = v["title"] as? String, let info = (v["imageinfo"] as? [[String: Any]])?.first,
                  let u = (info["thumburl"] as? String).flatMap(URL.init(string:)) else { return nil }
            let meta = info["extmetadata"] as? [String: Any] ?? [:]
            func val(_ k: String) -> String { ((meta[k] as? [String: Any])?["value"] as? String).map(NameMatch.stripHTML) ?? "" }
            guard let score = PhotoPick.score(title: t, categories: val("Categories"),
                                              description: val("ImageDescription") + " " + val("ObjectName"), names: key) else { return nil }
            return (score, u)
        }.sorted { $0.0 > $1.0 }
        if let u = ranked.first?.1, let d = try? await Net.data(u) { photo = UIImage(data: d) }
    }
}

/// Picks one end of a route: your location, a place from search (trail data, saved places or an
/// address from Apple Maps), or a spot on the map.
struct PlacePicker: View {
    @EnvironmentObject var store: DataStore
    var title: String
    var allowMyLocation: Bool
    var onPick: (Place?) -> Void
    var onPickOnMap: () -> Void
    @State private var query = ""
    @State private var addresses: [Place] = []

    var body: some View {
        NavigationStack {
            List {
                if allowMyLocation {
                    Button { onPick(nil) } label: { Label("My location", systemImage: "location.fill") }
                }
                Button { onPickOnMap() } label: { Label("Pick on the map", systemImage: "mappin.and.ellipse") }
                if !store.savedPlaces.isEmpty && query.isEmpty {
                    Section("Saved places") { ForEach(store.savedPlaces) { p in row(p) } }
                }
                if !query.isEmpty {
                    let found = Search.places(query, in: store.places + store.savedPlaces).prefix(20)
                    if !found.isEmpty { Section("Places") { ForEach(Array(found)) { p in row(p) } } }
                    if !addresses.isEmpty { Section("Addresses (Apple Maps)") { ForEach(addresses) { p in row(p) } } }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Peaks, viewpoints, trailheads, addresses")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: query) { await searchAddresses() }
        }
    }

    private func row(_ p: Place) -> some View {
        Button { onPick(p) } label: {
            HStack {
                Image(systemName: p.symbol).frame(width: 24).foregroundStyle(Color.brand)
                VStack(alignment: .leading) {
                    Text(p.name).foregroundStyle(.primary)
                    Text(p.subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Apple's on-device map search for addresses and businesses; only while online.
    private func searchAddresses() async {
        addresses = []
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 3, !Config.isOfflineTest else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        if let b = store.regionInfos.first?.bbox, b.count == 4 {
            req.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: (b[1] + b[3]) / 2, longitude: (b[0] + b[2]) / 2),
                                            span: MKCoordinateSpan(latitudeDelta: (b[3] - b[1]) * 1.2, longitudeDelta: (b[2] - b[0]) * 1.2))
        }
        guard let r = try? await MKLocalSearch(request: req).start() else { return }
        addresses = r.mapItems.prefix(6).map { m in
            let c = m.placemark.coordinate
            let addr = [m.placemark.thoroughfare, m.placemark.locality].compactMap { $0 }.joined(separator: ", ")
            return Place(name: [m.name ?? "", addr].filter { !$0.isEmpty }.joined(separator: ", "), kind: "address", coord: LonLat(c.longitude, c.latitude))
        }
    }
}

/// Your position once, for the start of directions.
@MainActor
final class OneShotLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var location: LonLat?
    private let manager = CLLocationManager()
    func request() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.requestLocation()
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        Task { @MainActor in self.location = LonLat(c.longitude, c.latitude) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}


/// The Start button's label: icon and text both white, so a List's accent colour can't hide the icon on green.
struct StartLabel: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "figure.hiking")
            Text("Start")
        }
        .foregroundStyle(.white)
    }
}
