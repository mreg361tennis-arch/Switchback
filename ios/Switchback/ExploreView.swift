import CoreLocation
import Charts
import MapLibre
import SwiftUI
import SwitchbackCore

/// Lets SwiftUI views ask the map to convert screen rectangles to map coordinates.
final class MapHandle {
    weak var map: MLNMapView?

    /// Map bounds [west, south, east, north] of a rectangle given in window coordinates.
    func bounds(ofGlobal r: CGRect) -> [Double]? {
        guard let map, r.width > 4, r.height > 4 else { return nil }
        let sw = map.convert(CGPoint(x: r.minX, y: r.maxY), toCoordinateFrom: nil)
        let ne = map.convert(CGPoint(x: r.maxX, y: r.minY), toCoordinateFrom: nil)
        guard sw.longitude < ne.longitude, sw.latitude < ne.latitude else { return nil }
        return [sw.longitude, sw.latitude, ne.longitude, ne.latitude]
    }
}

enum SheetDetent { case peek, half, full }

enum TrailSort: String, CaseIterable, Identifiable {
    case closest = "Closest to map center", shortest = "Shortest", longest = "Longest",
         leastGain = "Least climbing", mostGain = "Most climbing", scenic = "Most scenic", recommended = "Top recommended", name = "A to Z"
    var id: String { rawValue }
}

/// What a planned area download looks like: one or more parts, each within OpenFreeMap's limits.
struct AreaPlan: Identifiable {
    let id = UUID()
    var name: String
    var parts: [[Double]]
    var bytes: [Int]
    var total: Int { bytes.reduce(0, +) }
}

struct ExploreView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var app: AppState
    @EnvironmentObject var offline: OfflineManager
    @AppStorage("layerHillshade") private var hillshade = true
    @AppStorage("layerContours") private var contours = true
    @AppStorage("layer3DBuildings") private var buildings3D = false
    @AppStorage("layerSatellite") private var satellite = false
    @State private var filter = TrailFilter()
    @State private var query = ""
    @State private var sort = TrailSort.scenic
    @State private var visible: [Double] = [-112.1, 34.6, -111.35, 35.45]
    @State private var zoom: Double = 10
    @State private var selectedId: String?
    /// moves the map to a hike opened from elsewhere (an AllTrails page, an import)
    @State private var focusToken = 0
    @State private var demoShown = false
    /// Every hike behind the last map tap, shown one at a time with arrows ("1 / 3").
    @State private var tapHits: [String] = []
    @State private var tapIndex = 0
    // Explore opens as the full-screen list, with the map one tap away
    @State private var detent = SheetDetent.full
    // the finger's offset while the panel is dragged; reset in the same animation as the snap, so it doesn't jump
    @State private var drag: CGFloat = 0
    @State private var headerHeight: CGFloat = 150
    @State private var locateToken = 0
    @State private var openedNearMe = false
    @State private var path = NavigationPath()
    @State private var drawing = false
    @State private var directionsTo: Place?
    /// A named place from the country-wide list (a canyon, a peak…): its sheet shows where it is and the trails near it.
    @State private var placeShown: TrailSearchIndex.Hit?
    @State private var shownPin: Landmark?
    @State private var showAllLoops = false
    @StateObject private var preloader = PhotoPreloader.shared
    @StateObject private var recommend = RecommendStore.shared
    @StateObject private var worldSearch = TrailSearchStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var handle = MapHandle()
    // area downloads
    @State private var selecting = false
    @State private var box: CGRect = .zero
    @State private var plan: AreaPlan?
    @State private var singlePlan: AreaPlan?
    @State private var tooBig = false
    @FocusState private var searchFocused: Bool

    private var filtered: [Trail] { store.trails.filter { filter.matches($0) } }
    private var inView: [Trail] {
        filtered.filter { t in
            t.start.lon >= visible[0] && t.start.lon <= visible[2] && t.start.lat >= visible[1] && t.start.lat <= visible[3]
        }
    }
    /// Named places on the map as single pins (caves, peaks, arches, pools...), shown from zoom 12.
    private var mapPlaces: [Landmark] {
        store.places.filter { LandmarkKind.all.contains($0.kind) }
            .map { Landmark(along: 0, kind: $0.kind, name: $0.name, coord: $0.coord) } + (shownPin.map { [$0] } ?? [])
    }

    /// The landmark kind the map draws for a place from the list ("Canyon" has none of its own: a sight).
    private func landmarkKind(_ label: String) -> String {
        ["Peak": "peak", "Arch": "arch", "Waterfall": "waterfall", "Rock": "rock", "Saddle": "saddle", "Viewpoint": "viewpoint",
         "Cave": "cave", "Lake": "pool", "Spring": "spring"][label] ?? "attraction"
    }

    /// The town most trails in view belong to, with its state.
    private var mainTown: (String, String)? {
        let c = Dictionary(grouping: inView.compactMap { t in t.city.map { ($0, t.state ?? "") } }, by: { $0.0 })
        guard let best = c.max(by: { $0.value.count < $1.value.count }) else { return nil }
        return (best.key, best.value.first?.1 ?? "")
    }
    private var center: LonLat { LonLat((visible[0] + visible[2]) / 2, (visible[1] + visible[3]) / 2) }
    private var sorted: [Trail] {
        let c = center
        switch sort {
        case .closest: return inView.sorted { Geo.distance($0.start, c) < Geo.distance($1.start, c) }
        case .shortest: return inView.sorted { $0.lengthM < $1.lengthM }
        case .longest: return inView.sorted { $0.lengthM > $1.lengthM }
        case .leastGain: return inView.sorted { $0.gainM < $1.gainM }
        case .mostGain: return inView.sorted { $0.gainM > $1.gainM }
        case .scenic: return inView.sorted { ($0.scenic?.score ?? 0) > ($1.scenic?.score ?? 0) }
        case .recommended:
            _ = recommend.version
            // lists first (fewer than 3 lists found: by scenery alone), then scenery
            return inView.sorted { a, b in
                let la = recommend.lists(for: a)?.count ?? 0, lb = recommend.lists(for: b)?.count ?? 0
                if la != lb { return la > lb }
                return (a.scenic?.score ?? 0) > (b.scenic?.score ?? 0)
            }
        case .name: return inView.sorted { $0.name < $1.name }
        }
    }
    private var parksInView: [Park] {
        store.parks.filter { p in
            let cx = (p.bbox[0] + p.bbox[2]) / 2, cy = (p.bbox[1] + p.bbox[3]) / 2
            return cx >= visible[0] && cx <= visible[2] && cy >= visible[1] && cy <= visible[3] && !p.trailIds.isEmpty
        }
        .sorted { $0.trailIds.count > $1.trailIds.count }
    }
    private var selected: Trail? {
        guard let id = selectedId, let t = store.trail(id) else { return nil }
        return flippedLoops.contains(id) ? t.reversed() : t
    }
    /// Loops she turned the other way round on the card (arrows, Start and the trail page follow).
    @State private var flippedLoops: Set<String> = []

    var body: some View {
        NavigationStack(path: $path) {
            GeometryReader { geo in
                content(geo)
            }
            .navigationDestination(for: String.self) { id in
                if let t = store.trail(id) { TrailDetailView(trail: t) }
                else if let p = store.park(id) { ParkView(park: p) }
                else if let n = store.areaNames.first(where: { $0.trailId == id }) {
                    // a search result in a square not loaded yet: load it, then the trail page shows
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading trails around \(n.name)…").foregroundStyle(.secondary)
                    }
                    .task { await store.openArea(n.areaId) }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: app.openTrailId) { _, id in openFromElsewhere(id) }
            .onAppear { openFromElsewhere(app.openTrailId); worldSearch.start() }
            // UI test pictures: a trail opened as from an AllTrails page, with its note
            .onChange(of: store.trails.count) { _, _ in
                guard Config.isUITest, ProcessInfo.processInfo.arguments.contains("-CardDemo"), !demoShown,
                      let t = store.trails.first(where: { $0.name == "Devil's Bridge Trail" }) else { return }
                demoShown = true
                let page = AllTrailsPage(name: "Devil's Bridge Trail", miles: 1.6, gainFeet: 371, routeType: "Out & back",
                                         near: "Sedona, Arizona", region: "arizona", url: "https://www.alltrails.com/trail/us/arizona/demo")
                store.setMatchNote("Our route, matched to AllTrails' Devil's Bridge Trail by name and distance. " + ProbableRoute.compare(page, t), for: t.id)
                store.setMatchPage(page, for: t.id)
                app.openTrailId = t.id
            }
            .fullScreenCover(isPresented: $drawing) { RouteEditorView(mode: .draw).environmentObject(store) }
            .fullScreenCover(item: $directionsTo) { p in DirectionsView(to: p).environmentObject(store).environmentObject(app) }
            .sheet(item: $placeShown) { h in
                NavigationStack { placeSheet(h) }
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: $plan, onDismiss: { plan = nil }) { p in
                AreaPartsSheet(plan: p).environmentObject(offline).environmentObject(store)
                    .presentationDetents([.fraction(0.45), .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.45)))
            }
            .confirmationDialog("Download this area?", isPresented: Binding(get: { singlePlan != nil }, set: { if !$0 { singlePlan = nil } }),
                                titleVisibility: .visible, presenting: singlePlan) { p in
                Button("Map, terrain shading and contours") {
                    offline.download(.area(p.parts[0]), name: p.name, layers: Set(DownloadInfo.Layer.allCases))
                    selecting = false
                }
                Button("Map only (about \(Units.bytes(TileMath.estimate(bbox: p.parts[0], zooms: 10...15, stats: store.tileStats).baseBytes + sharedBytes)))") {
                    offline.download(.area(p.parts[0]), name: p.name, layers: [.base])
                    selecting = false
                }
                Button("Cancel", role: .cancel) {}
            } message: { p in
                Text("About \(Units.bytes(p.total + sharedBytes)) for this map area with terrain shading and contour lines. You can add or remove those later on the Downloads page.")
            }
            .alert("Area too large", isPresented: $tooBig) {
                Button("OK") {}
            } message: {
                Text("This area would take more than 30 separate downloads. Zoom in or draw a smaller box.")
            }
        }
    }

    private var sharedBytes: Int { offline.groups.isEmpty ? OfflineManager.sharedResourceBytes : 0 }

    // MARK: layout

    private func heights(_ H: CGFloat) -> (peek: CGFloat, half: CGFloat, full: CGFloat) {
        let peek = min(headerHeight, H * 0.4)
        return (peek, max(peek, H * 0.5), H)
    }

    /// Where the panel rests, ignoring a drag in progress. The map only moves when this changes,
    /// so dragging the panel doesn't slide the map or re-sort the list under the finger.
    private func restingHeight(_ H: CGFloat) -> CGFloat {
        let h = heights(H)
        return detent == .peek ? h.peek : detent == .half ? h.half : h.full
    }

    private func sheetHeight(_ H: CGFloat) -> CGFloat {
        let h = heights(H)
        let base: CGFloat = detent == .peek ? h.peek : detent == .half ? h.half : h.full
        return min(h.full, max(h.peek, base - drag))
    }

    @ViewBuilder private func content(_ geo: GeometryProxy) -> some View {
        let H = geo.size.height
        let sh = selecting ? 0 : sheetHeight(H)
        ZStack(alignment: .bottom) {
            TrailMap(mode: .explore, trails: filtered, focus: selected, locateToken: locateToken,
                     cameraBounds: store.regionInfos.first?.bbox, bottomInset: selecting ? 170 : min(restingHeight(H), H * 0.6),
                     areaParts: plan?.parts ?? [], hillshade: hillshade, contours: contours,
                     onSelectTrail: { id in selectedId = id; withAnimation(.snappy) { detent = .peek } },
                     onSelectTrails: { ids, p in
                         let r = Search.hikesAt(tapped: ids.compactMap { store.trail($0) }, all: filtered + store.vias, tap: p)
                         tapHits = r.map(\.id); tapIndex = 0
                         selectedId = r.first?.id
                         withAnimation(.snappy) { detent = .peek }
                     },
                     onLongPress: { p in directionsTo = Place(name: "Dropped pin", kind: "pin", coord: p) },
                     onSelectPlace: { name, kind, p in
                         directionsTo = store.places.first { $0.name == name && $0.kind == kind } ?? Place(name: name, kind: kind, coord: p)
                     },
                     onRegionChange: { b, z in visible = b; zoom = z; store.showArea(b, zoom: z) },
                     onMapReady: { handle.map = $0 }, pins: store.pins, landmarks: mapPlaces,
                     buildings3D: buildings3D, satellite: satellite,
                     focusToken: focusToken, focusInset: sh + 230, onTapEmpty: { closeCard() })
                // the map's size is the screen's, whatever the panel and controls do, so it never shifts
                .frame(width: geo.size.width, height: H)
                .ignoresSafeArea(edges: .top)
                .accessibilityIdentifier("exploreMap")
                .onAppear {
                    // open on the trails around her when she's inside an area we have trails for
                    guard !openedNearMe else { return }
                    openedNearMe = true
                    if let here = CLLocationManager().location?.coordinate,
                       store.regionInfos.contains(where: { b in b.bbox.count == 4 && here.longitude >= b.bbox[0] && here.longitude <= b.bbox[2]
                                                         && here.latitude >= b.bbox[1] && here.latitude <= b.bbox[3] })
                        || store.area(at: LonLat(here.longitude, here.latitude)) != nil {
                        locateToken += 1
                    }
                }

            if selecting {
                AreaSelector(box: $box, estimate: boxEstimate(geo), onCancel: { selecting = false },
                             onDownload: { downloadBox(geo) })
            } else {
                // the controls fade out as the panel takes their room, and their frame is fixed to the screen
                // so they can never make the stack (and the map) taller
                let room = H - sh - (selected != nil && detent == .peek ? 250 : 0)
                let fade = max(0, min(1, (room - 330) / 60))
                if fade > 0 {
                    mapControls(geo, sheet: sh)
                        .frame(width: geo.size.width, height: H, alignment: .bottom)
                        .opacity(fade)
                        .allowsHitTesting(fade > 0.5)
                }
                VStack(spacing: 8) {
                    if let t = selected, detent == .peek { selectedCard(t) }
                    sheetView(H)
                }
                // the Map button belongs to the full-screen list only: hide it as soon as the list is dragged down
                if detent == .full && drag <= 4 { mapButton }
            }
        }
        .coordinateSpace(name: "explore")
    }

    private func mapControls(_ geo: GeometryProxy, sheet sh: CGFloat) -> some View {
        VStack {
            HStack {
                Spacer()
                VStack(spacing: 0) {
                    Menu {
                        Toggle("Terrain shading", isOn: $hillshade)
                        Toggle("Contour lines", isOn: $contours)
                        Toggle("Satellite", isOn: $satellite)
                        #if PROTECTED_PLANET
                        PPMenuItems()
                        #endif
                    } label: { circleIcon("square.3.layers.3d") }
                    .accessibilityLabel("Map layers")
                    Divider().frame(width: 30)
                    Button { buildings3D.toggle() } label: {
                        Text(buildings3D ? "2D" : "3D").font(.system(size: 15, weight: .bold)).frame(width: 48, height: 48)
                    }
                    .accessibilityIdentifier("toggle3D")
                    .accessibilityLabel(buildings3D ? "Flat map" : "Tilted map with 3D buildings")
                    Divider().frame(width: 30)
                    Button { prepareViewDownload(geo, sheet: sh) } label: { circleIcon("arrow.down.circle") }
                        .accessibilityIdentifier("downloadAreaButton")
                        .accessibilityLabel("Download the map you can see")
                    Divider().frame(width: 30)
                    Button { startSelecting(geo) } label: { circleIcon("square.dashed") }
                        .accessibilityIdentifier("selectAreaButton")
                        .accessibilityLabel("Draw a box to download")
                    Divider().frame(width: 30)
                    Button { drawing = true } label: { circleIcon("scribble.variable") }
                        .accessibilityIdentifier("drawRouteButton")
                        .accessibilityLabel("Draw a route")
                }
                .buttonStyle(.plain)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                .shadow(color: .black.opacity(0.15), radius: 3)
            }
            Spacer()
            HStack {
                Button { locateToken += 1 } label: {
                    circleIcon("location").background(.regularMaterial, in: Circle()).shadow(color: .black.opacity(0.15), radius: 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show my location")
                ElevationChip()
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, sh + (selected != nil && detent == .peek ? 250 : 12))
    }

    private func circleIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium))
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
    }

    private var mapButton: some View {
        Button {
            searchFocused = false
            withAnimation(.snappy) { detent = .peek }
        } label: {
            Label("Map", systemImage: "map.fill")
                .font(.headline)
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(Color.brand, in: Capsule())
                .foregroundStyle(.white)
                .shadow(radius: 4)
        }
        .padding(.bottom, 18)
        .accessibilityIdentifier("showMapButton")
    }

    /// The hike picked on the map: name, numbers, elevation, Start and Download; arrows step through every
    /// hike at that spot.
    private func selectedCard(_ t: Trail) -> some View {
        let many = tapHits.count > 1 && tapHits.contains(t.id)
        return VStack(alignment: .leading, spacing: 8) {
            if many {
                HStack {
                    Button { step(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 30) }
                        .disabled(tapIndex == 0).accessibilityLabel("Previous hike here")
                    Spacer()
                    Text("\(tapIndex + 1) / \(tapHits.count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                    Spacer()
                    Button { step(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 30) }
                        .disabled(tapIndex >= tapHits.count - 1).accessibilityLabel("Next hike here")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tapPager")
            }
            HStack(alignment: .top, spacing: 8) {
                Button { path.append(t.id) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(t.name).font(.headline).lineLimit(1).truncationMode(.tail)
                            KindBadge(trail: t)
                        }
                        Text("\(t.lengthText) · \(Units.feet(t.gainM)) gain · \(Units.shortDuration(minutes: t.minutes)) · \(t.routeLabel)")
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the trail page")
                Button { closeCard() } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        .frame(width: 30, height: 30).background(Color(.tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, -8).padding(.trailing, -8)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("closeTrailCard")
            }
            AllTrailsCardNote(trail: t, compact: true)
            if t.noRoute != true {
            HStack(spacing: 10) {
                if t.routeType == .loop && t.routeLabel == "Loop" && t.coords.count > 2, let id = selectedId {
                    Button {
                        if flippedLoops.contains(id) { flippedLoops.remove(id) } else { flippedLoops.insert(id) }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath").font(.headline)
                            .frame(width: 50, height: 50).background(Color(.secondarySystemBackground), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(flippedLoops.contains(id) ? "Walking it the other way. Flip back" : "Flip direction")
                    .accessibilityIdentifier("flipCardButton")
                }
                DownloadButton(kind: .trail, id: t.id, estimate: t.downloadBytes, bbox: t.bbox, compact: true) {
                    offline.download(.trail(t), layers: $0)
                }
                Button {
                    app.pendingNavigationTrail = t
                    app.tab = .navigate
                } label: {
                    Label("Start", systemImage: "figure.hiking").font(.headline).frame(maxWidth: .infinity).frame(height: 44)
                        .background(Color.brand, in: Capsule()).foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cardStartButton")
            }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .gesture(DragGesture(minimumDistance: 30).onEnded { v in
            // down closes the card; sideways steps between hikes at the same spot
            if v.translation.height > 60 && abs(v.translation.height) > abs(v.translation.width) { closeCard(); return }
            guard many else { return }
            if v.translation.width < -40 { step(1) } else if v.translation.width > 40 { step(-1) }
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("selectedTrailCard")
    }

    private func step(_ d: Int) {
        let i = tapIndex + d
        guard tapHits.indices.contains(i) else { return }
        tapIndex = i
        selectedId = tapHits[i]
    }

    // MARK: sheet

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { v in
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { drag = v.translation.height }
            }
            .onEnded { v in
                let h = heights(availableHeight)
                let base: CGFloat = detent == .peek ? h.peek : detent == .half ? h.half : h.full
                let target = base - v.predictedEndTranslation.height
                let options: [(SheetDetent, CGFloat)] = [(.peek, h.peek), (.half, h.half), (.full, h.full)]
                let next = options.min { abs($0.1 - target) < abs($1.1 - target) }!.0
                if next != .full { searchFocused = false }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { detent = next; drag = 0 }
            }
    }
    @State private var availableHeight: CGFloat = 700

    private func sheetView(_ H: CGFloat) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 40, height: 5).padding(.top, 7)
                    searchField
                }
                .contentShape(Rectangle())
                .gesture(dragGesture)
                FilterChips(filter: $filter).padding(.top, 10)
                countRow.contentShape(Rectangle()).gesture(dragGesture).padding(.top, 4)
            }
            .padding(.bottom, 8)
            .measureHeight($headerHeight)
            // the list stays in place while the panel moves (lazy rows cost little); it is only hidden and
            // untouchable when the panel is closed, so it never pops in or fades over the search box mid-drag
            resultList
                .opacity(detent == .peek && drag == 0 ? 0 : 1)
                .allowsHitTesting(detent != .peek)
        }
        .padding(.horizontal, 16)
        .frame(height: sheetHeight(H), alignment: .top)
        .frame(maxWidth: .infinity)
        .clipped()
        .background(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: detent == .full ? 0 : 22, topTrailingRadius: detent == .full ? 0 : 22)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.12), radius: 6, y: -2)
                .ignoresSafeArea(edges: detent == .full ? [.top, .bottom] : [.bottom])
        }
        .onAppear { availableHeight = H }
        .onChange(of: H) { _, v in availableHeight = v }
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search trails and parks", text: $query)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("searchField")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(11)
        .background(Color(.tertiarySystemFill), in: Capsule())
        .onChange(of: searchFocused) { _, f in if f { withAnimation(.snappy) { detent = .full } } }
        .onChange(of: query) { _, _ in showAllLoops = false }
        .task(id: query) {
            // preload photos for the results half a second after typing stops; a new search stops the old one
            preloader.stop()
            guard !query.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled { preloader.activate() }
        }
        .onChange(of: scenePhase) { _, p in if p != .active { preloader.stop() } }
        .onDisappear {
            preloader.stop()
            TrailExtras.prune(keep: store.keptIds)
        }
    }

    private var countRow: some View {
        HStack {
            Text(countText).font(.headline).accessibilityIdentifier("trailCount")
            Spacer()
            Menu {
                Picker("Sort", selection: $sort) { ForEach(TrailSort.allCases) { Text($0.rawValue).tag($0) } }
            } label: {
                HStack(spacing: 4) { Text(sort.rawValue); Image(systemName: "chevron.down").font(.caption) }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.primary)
            }
            .accessibilityLabel("Sort trails")
        }
        .padding(.vertical, 6)
    }

    private var countText: String {
        if store.trails.isEmpty { return store.status }
        if !query.isEmpty { return "Search results" }
        let n = inView.count
        return n == 1 ? "1 trail" : "\(n.formatted()) trails"
    }

    private var resultList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if query.isEmpty { areaResults } else { searchResults }
            }
            .padding(.top, 6)
            .padding(.bottom, 90)
        }
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("trailList")
        .task(id: sort == .recommended ? (mainTown?.0 ?? "") : "") {
            // only when she sorts by it: the town most of the trails in view belong to
            guard sort == .recommended, let mt = mainTown else { return }
            let area = store.trails.filter { ($0.city ?? "") == mt.0 && !$0.isCustom }
            await recommend.ensure(town: mt.0, state: mt.1, trails: area)
        }
        // browsing: photos start half a second after the list settles, stop when it changes or Explore closes
        .task(id: "\(sort.rawValue)|\(String(describing: filter))|\(visible.map { Int($0 * 100) })|\(query.isEmpty)") {
            guard query.isEmpty, detent != .peek else { return }
            preloader.stop()
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled { preloader.activate() }
        }
    }

    @ViewBuilder private var areaResults: some View {
        let parks = parksInView
        if !parks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Parks in this area").font(.headline)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(parks.prefix(12)) { p in ParkCard(park: p, trailCount: store.trails(in: p).count) }
                    }
                }
            }
        }
        if let last = store.recentTrails.first(where: { !$0.isCustom }) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Last viewed").font(.headline)
                NavigationLink(value: last.id) {
                    HStack(spacing: 10) {
                        if let img = preloader.thumbnail(for: last, parts: last.isCombo ? store.parts(of: last) : []) {
                            Image(uiImage: img).resizable().scaledToFill().frame(width: 54, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        } else {
                            TrailShape(coords: last.coords).frame(width: 54, height: 54)
                                .background(TrailShape.background, in: RoundedRectangle(cornerRadius: 8))
                        }
                        TrailRow(trail: last, saved: store.isSaved(last))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lastViewed")
            }
        }
        if sort == .recommended {
            if let town = recommend.loading {
                HStack { ProgressView(); Text("Reading best-hikes lists for \(town)…") }.font(.subheadline).foregroundStyle(.secondary)
            } else if let n = recommend.note {
                Text(n).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("recommendNote")
            }
        }
        let list = sorted
        ForEach(Array(list.prefix(150).enumerated()), id: \.element.id) { i, t in TrailCard(trail: t, rank: i) }
        if list.count > 150 {
            Text("Showing 150 of \(list.count.formatted()). Zoom in or add a filter to see the rest.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if list.isEmpty && !store.trails.isEmpty {
            Text("No trails here yet. Move the map or clear the filters.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var searchResults: some View {
        let parks = Search.parks(query, in: store.parks)
        if !parks.isEmpty {
            Text("Parks").font(.headline)
            ForEach(parks.prefix(5)) { p in
                NavigationLink(value: p.id) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name).font(.headline)
                        Text([p.designation, p.cityState, "\(p.trailIds.count) trails"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        let places = Search.places(query, in: store.places + store.savedPlaces)
        if !places.isEmpty {
            Text("Places").font(.headline)
            ForEach(places.prefix(5)) { p in
                Button { directionsTo = p } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin.circle.fill").font(.title3).frame(width: 24).foregroundStyle(Color.brand)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.headline)
                            Text(p.subtitle + " · Directions").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("placeRow-\(p.name)")
            }
        }
        // suggested hikes to landmarks ("Cathedral Rock via Baldwin") are found by search though they stay off the browse list
        let found = Search.results(query, in: filtered + store.vias, near: center)
        if !found.trails.isEmpty {
            Text("Trails").font(.headline)
            ForEach(Array(found.trails.prefix(60).enumerated()), id: \.element.id) { i, t in resultRow(t, rank: i) }
        }
        if !found.loops.isEmpty {
            HStack {
                Text("Loops").font(.headline)
                Spacer()
                if found.loops.count > 3 {
                    Button(showAllLoops ? "Show fewer" : "Show all \(found.loops.count)") { showAllLoops.toggle() }
                        .font(.subheadline)
                        .accessibilityIdentifier("showAllLoops")
                }
            }
            ForEach(Array(found.loops.prefix(showAllLoops ? 60 : 3).enumerated()), id: \.element.id) { i, t in resultRow(t, rank: 100 + i) }
        }
        let elsewhere = store.searchAreaNames(query, near: center)
        // trails from the country-wide name list that our own data doesn't have there (where it does, our card is above)
        let world = worldSearch.search(query, near: center, store: store)
        if found.trails.isEmpty && found.loops.isEmpty && elsewhere.isEmpty && world.isEmpty {
            Text("No trails match \u{201C}\(query)\u{201D}.").foregroundStyle(.secondary)
        }
        if !elsewhere.isEmpty {
            Text("In other areas").font(.headline)
            ForEach(elsewhere.prefix(15)) { n in areaNameRow(n) }
        }
        if !world.isEmpty {
            Text("More trails").font(.headline)
            Text("Not in Switchback\u{2019}s own trail data. A tap draws a simple version from live OpenStreetMap.")
                .font(.caption).foregroundStyle(.secondary)
            if let p = worldSearch.problem { Text(p).font(.caption).foregroundStyle(.orange) }
            ForEach(world) { h in worldRow(h) }
        }
        TrailSplitsSearch(query: query)
    }

    /// A trail sent here from elsewhere (an imported .gpx): back to the map, its line drawn, its card up.
    private func openFromElsewhere(_ id: String?) {
        guard let id, store.trail(id) != nil else { return }
        path = NavigationPath()
        query = ""
        selectedId = id
        withAnimation(.snappy) { detent = .peek }
        focusToken += 1
        app.openTrailId = nil
    }

    /// The card at the bottom of the map closes: the X, a tap on empty map, or a swipe down.
    private func closeCard() {
        guard selectedId != nil else { return }
        withAnimation(.snappy) { selectedId = nil; tapHits = []; tapIndex = 0 }
    }

    /// A trail from the country-wide list: name, park, town and state, how far; a tap makes its simple card.
    /// A place (a canyon, a peak…) has no line: a tap shows where it is and the trails near it.
    private func worldRow(_ h: TrailSearchIndex.Hit) -> some View {
        Button {
            if h.placeKind != nil { placeShown = h; return }
            openWorldTrail(h)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: h.placeKind != nil ? "mappin.circle.fill" : h.isRoute ? "signpost.right.and.left" : "figure.hiking")
                    .font(.title3).frame(width: 24).foregroundStyle(Color.brand)
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.name).font(.headline)
                    Text([h.placeLine, Units.miles(Geo.distance(center, h.coord)) + " away"].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if worldSearch.opening == h.id { ProgressView() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(worldSearch.opening != nil)
        .accessibilityIdentifier("worldResult-\(h.name)")
    }

    private func openWorldTrail(_ h: TrailSearchIndex.Hit) {
        Task {
            guard let id = await worldSearch.open(h, store: store) else { return }
            placeShown = nil
            path = NavigationPath()
            query = ""
            selectedId = id
            withAnimation(.snappy) { detent = .peek }
            focusToken += 1
        }
    }

    /// Our own trails that pass within 3 km of a point, nearest first.
    private func ownTrails(near p: LonLat) -> [Trail] {
        store.trails.compactMap { t -> (Trail, Double)? in
            guard !t.coords.isEmpty else { return nil }
            let d = stride(from: 0, to: t.coords.count, by: max(1, t.coords.count / 40)).map { Geo.distance(p, t.coords[$0]) }.min() ?? .infinity
            return d < 3000 ? (t, d) : nil
        }.sorted { $0.1 < $1.1 }.prefix(12).map(\.0)
    }

    /// Where a named place is and the trails near it. The place itself has no line and none is drawn: a canyon walked
    /// in a river has no route to draw. A trail near it opens as any trail does (ours, or OpenStreetMap's mapped line).
    @ViewBuilder private func placeSheet(_ h: TrailSearchIndex.Hit) -> some View {
        let ours = ownTrails(near: h.coord)
        let theirs = worldSearch.trailsNear(h.coord, store: store).filter { t in !ours.contains { $0.name == t.name } }
        List {
            Section {
                Text(h.placeLine).font(.subheadline).foregroundStyle(.secondary)
                Button {
                    shownPin = Landmark(along: 0, kind: landmarkKind(h.placeKind ?? ""), name: h.name, coord: h.coord)
                    placeShown = nil; path = NavigationPath(); query = ""
                    withAnimation(.snappy) { detent = .peek }
                    handle.map?.setCenter(CLLocationCoordinate2D(latitude: h.coord.lat, longitude: h.coord.lon), zoomLevel: 14, animated: true)
                } label: { Label("Show on the map", systemImage: "map") }
                Button { placeShown = nil; directionsTo = Place(name: h.name, kind: landmarkKind(h.placeKind ?? ""), coord: h.coord) } label: {
                    Label("Directions", systemImage: "car")
                }
            } footer: {
                Text("A place, not a trail: Switchback draws no line for it. The trails below pass near it.")
            }
            Section("Trails near it") {
                if ours.isEmpty && theirs.isEmpty { Text("No named trails within 2 miles.").foregroundStyle(.secondary) }
                ForEach(ours) { t in
                    Button {
                        placeShown = nil; path = NavigationPath(); query = ""; selectedId = t.id
                        withAnimation(.snappy) { detent = .peek }; focusToken += 1
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.name).font(.headline)
                            Text(Units.miles(Geo.length(t.coords))).font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }
                if let p = worldSearch.problem { Text(p).font(.caption).foregroundStyle(.orange) }
                ForEach(theirs) { t in worldRow(t) }
            }
        }
        .navigationTitle(h.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// A trail or place in a square not loaded yet: shows where it is; tapping loads the square and opens it.
    @ViewBuilder private func areaNameRow(_ n: AreaName) -> some View {
        let isTrail = !n.trailId.isEmpty
        let label = HStack(spacing: 10) {
            Image(systemName: isTrail ? (n.kind == "loop" ? "arrow.triangle.capsulepath" : "figure.hiking") : "mappin.circle.fill")
                .font(.title3).frame(width: 24).foregroundStyle(Color.brand)
            VStack(alignment: .leading, spacing: 2) {
                Text(n.name).font(.headline)
                Text([n.subtitle, store.areas.first { $0.id == n.areaId }?.name.components(separatedBy: " ").first ?? "",
                      Units.miles(Geo.distance(center, n.coord)) + " away"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if store.loadingAreas.contains(n.areaId) { ProgressView() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        if isTrail {
            NavigationLink(value: n.trailId) { label }.buttonStyle(.plain).accessibilityIdentifier("areaResult-\(n.name)")
        } else {
            Button {
                Task {
                    await store.openArea(n.areaId)
                    directionsTo = Place(name: n.name, kind: n.kind, coord: n.coord)
                }
            } label: { label }.buttonStyle(.plain)
        }
    }

    private func resultRow(_ t: Trail, rank: Int) -> some View {
        let parts = t.isCombo ? store.parts(of: t) : []
        let _ = preloader.version   // redraw when a photo arrives
        return VStack(spacing: 0) {
            NavigationLink(value: t.id) {
                HStack(spacing: 10) {
                    if let img = preloader.thumbnail(for: t, parts: parts) {
                        Image(uiImage: img).resizable().scaledToFill().frame(width: 54, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        TrailShape(coords: t.coords).frame(width: 54, height: 54)
                            .background(TrailShape.background, in: RoundedRectangle(cornerRadius: 8))
                    }
                    TrailRow(trail: t, saved: store.isSaved(t))
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider().padding(.top, 10)
        }
        .onAppear { preloader.appeared(t, parts: parts, rank: rank) }
        .onDisappear { preloader.disappeared(t, parts: parts) }
    }

    // MARK: downloads

    private func areaName(_ b: [Double]) -> String {
        let c = LonLat((b[0] + b[2]) / 2, (b[1] + b[3]) / 2)
        let near = store.trails.min { Geo.distance($0.start, c) < Geo.distance($1.start, c) }
        if let n = near, Geo.distance(n.start, c) < 15_000 { return "Area near \(n.parkName ?? n.locality ?? n.name)" }
        return String(format: "Area at %.3f, %.3f", c.lat, c.lon)
    }

    private func makePlan(_ b: [Double]) -> AreaPlan? {
        guard let parts = TileMath.split(bbox: b, zooms: 10...15, stats: store.tileStats,
                                         maxTiles: Config.planTiles, maxBytes: Config.planBytes) else { return nil }
        let bytes = parts.map { TileMath.estimate(bbox: $0, zooms: 10...15, stats: store.tileStats).totalBytes }
        return AreaPlan(name: areaName(b), parts: parts, bytes: bytes)
    }

    private func present(_ b: [Double]?) {
        guard let b, let p = makePlan(b) else { tooBig = true; return }
        if p.parts.count == 1 { singlePlan = p } else { selecting = false; plan = p }
    }

    /// The part of the map not covered by the sheet.
    private func prepareViewDownload(_ geo: GeometryProxy, sheet sh: CGFloat) {
        let g = geo.frame(in: .global)
        let r = CGRect(x: g.minX, y: g.minY, width: g.width, height: max(40, g.height - sh))
        present(handle.bounds(ofGlobal: r) ?? visible)
    }

    private func startSelecting(_ geo: GeometryProxy) {
        let w = geo.size.width, h = geo.size.height - 170
        box = CGRect(x: w * 0.14, y: max(70, h * 0.18), width: w * 0.72, height: h * 0.55)
        selectedId = nil
        withAnimation(.snappy) { selecting = true; detent = .peek }
    }

    private func globalBox(_ geo: GeometryProxy) -> CGRect {
        let g = geo.frame(in: .global)
        return box.offsetBy(dx: g.minX, dy: g.minY)
    }

    private func boxEstimate(_ geo: GeometryProxy) -> String {
        _ = visible  // recompute when the map moves under the box
        guard let b = handle.bounds(ofGlobal: globalBox(geo)) else { return "Move the corners to choose an area." }
        guard let p = makePlan(b) else { return "Too large: more than 30 downloads. Make the box smaller." }
        let n = p.parts.count
        return "About \(Units.bytes(p.total + sharedBytes)) · " + (n == 1 ? "one download" : "\(n) downloads")
    }

    private func downloadBox(_ geo: GeometryProxy) {
        present(handle.bounds(ofGlobal: globalBox(geo)))
    }
}

// MARK: - box selection

/// A box over the map with four corner handles. Pan and zoom the map under it, or drag a corner to resize.
struct AreaSelector: View {
    @Binding var box: CGRect
    var estimate: String
    var onCancel: () -> Void
    var onDownload: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            // dim everything outside the box; touches pass through to the map
            Path { p in
                p.addRect(CGRect(x: -2000, y: -2000, width: 6000, height: 6000))
                p.addRect(box)
            }
            .fill(Color.black.opacity(0.28), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            Rectangle()
                .stroke(Color.white, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
                .allowsHitTesting(false)
            ForEach(0..<4, id: \.self) { i in corner(i) }
            VStack { Spacer(); panel }
        }
        .ignoresSafeArea(.keyboard)
    }

    private func point(_ i: Int) -> CGPoint {
        switch i {
        case 0: return CGPoint(x: box.minX, y: box.minY)
        case 1: return CGPoint(x: box.maxX, y: box.minY)
        case 2: return CGPoint(x: box.minX, y: box.maxY)
        default: return CGPoint(x: box.maxX, y: box.maxY)
        }
    }

    private func corner(_ i: Int) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color.brand, lineWidth: 3))
            .frame(width: 26, height: 26)
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
            .position(point(i))
            .gesture(DragGesture(coordinateSpace: .named("explore")).onChanged { v in
                var r = box
                let p = v.location, minSide: CGFloat = 60
                switch i {
                case 0: r = CGRect(x: min(p.x, box.maxX - minSide), y: min(p.y, box.maxY - minSide),
                                   width: box.maxX - min(p.x, box.maxX - minSide), height: box.maxY - min(p.y, box.maxY - minSide))
                case 1: r = CGRect(x: box.minX, y: min(p.y, box.maxY - minSide),
                                   width: max(minSide, p.x - box.minX), height: box.maxY - min(p.y, box.maxY - minSide))
                case 2: r = CGRect(x: min(p.x, box.maxX - minSide), y: box.minY,
                                   width: box.maxX - min(p.x, box.maxX - minSide), height: max(minSide, p.y - box.minY))
                default: r = CGRect(x: box.minX, y: box.minY, width: max(minSide, p.x - box.minX), height: max(minSide, p.y - box.minY))
                }
                box = r
            })
            .accessibilityLabel("Box corner \(i + 1)")
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Download a region").font(.headline)
            Text(estimate).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("boxEstimate")
            Text("Drag the corners, or move and zoom the map under the box.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Cancel", action: onCancel).buttonStyle(.bordered).frame(maxWidth: .infinity)
                Button(action: onDownload) { Text("Download").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("downloadBoxButton")
            }
        }
        .padding(16)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20))
        .shadow(radius: 6)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}

/// The parts of a large area. OpenFreeMap's terms (Dec 19, 2026) allow larger areas as several downloads,
/// each started by the user, so every part has its own button.
struct AreaPartsSheet: View {
    @EnvironmentObject var offline: OfflineManager
    var plan: AreaPlan

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("About \(Units.bytes(plan.total)) in all. The free map server allows up to 3,000 map tiles and 50 MB per download, and asks that you start each one, so tap each part. The numbers match the boxes on the map.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(Array(plan.parts.enumerated()), id: \.offset) { i, b in
                        HStack {
                            Text("\(i + 1)").font(.headline).frame(width: 28, height: 28)
                                .background(Color.brand.opacity(0.18), in: Circle())
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Part \(i + 1) of \(plan.parts.count)")
                                DownloadButton(kind: .area, id: OfflineManager.areaId(b), estimate: plan.bytes[i], bbox: b, includeShared: false) {
                                    offline.download(.area(b), name: "\(plan.name), part \(i + 1) of \(plan.parts.count)", layers: $0)
                                }
                                .font(.subheadline)
                            }
                        }
                        .accessibilityIdentifier("areaPart-\(i + 1)")
                    }
                }
            }
            .navigationTitle("\(plan.parts.count) downloads")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - cards

/// The trail's shape drawn from its own line, so cards need no map tiles or photos.
struct TrailShape: View {
    var coords: [LonLat]
    var color: Color = .brand

    static let background = LinearGradient(
        colors: [Color.adaptive(light: UIColor(red: 0.87, green: 0.92, blue: 0.84, alpha: 1), dark: UIColor(red: 0.16, green: 0.21, blue: 0.16, alpha: 1)),
                 Color.adaptive(light: UIColor(red: 0.95, green: 0.92, blue: 0.86, alpha: 1), dark: UIColor(red: 0.22, green: 0.20, blue: 0.16, alpha: 1))],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        Canvas { ctx, size in
            let step = max(1, coords.count / 240)
            let pts = Swift.stride(from: 0, to: coords.count, by: step).map { coords[$0] } + (coords.last.map { [$0] } ?? [])
            guard pts.count > 1 else { return }
            let k = cos(pts[0].lat * .pi / 180)
            let xs: [CGFloat] = pts.map { CGFloat($0.lon * k) }
            let ys: [CGFloat] = pts.map { CGFloat($0.lat) }
            let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
            let pad: CGFloat = min(size.width, size.height) * 0.16
            let sx: CGFloat = max(maxX - minX, 1e-7), sy: CGFloat = max(maxY - minY, 1e-7)
            let scale: CGFloat = min((size.width - 2 * pad) / sx, (size.height - 2 * pad) / sy)
            let ox: CGFloat = (size.width - sx * scale) / 2, oy: CGFloat = (size.height - sy * scale) / 2
            func pt(_ i: Int) -> CGPoint {
                CGPoint(x: ox + (xs[i] - minX) * scale, y: size.height - (oy + (ys[i] - minY) * scale))
            }
            var path = Path()
            path.move(to: pt(0))
            for i in 1..<pts.count { path.addLine(to: pt(i)) }
            let w: CGFloat = max(2.5, min(size.width, size.height) / 40)
            ctx.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: w * 2.2, lineCap: .round, lineJoin: .round))
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            let s = pt(0), r: CGFloat = w * 1.6
            ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: 2 * r, height: 2 * r)), with: .color(.white))
            ctx.fill(Path(ellipseIn: CGRect(x: s.x - r * 0.6, y: s.y - r * 0.6, width: 1.2 * r, height: 1.2 * r)), with: .color(.black))
        }
    }
}

struct TrailCard: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var offline: OfflineManager
    @ObservedObject private var preloader = PhotoPreloader.shared
    var trail: Trail
    var rank = 0
    @State private var page = 0

    var body: some View {
        let parts = trail.isCombo ? store.parts(of: trail) : []
        let photos = preloader.cardImages(for: trail, parts: parts)
        NavigationLink(value: trail.id) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .bottomLeading) {
                    if photos.isEmpty {
                        TrailShape(coords: trail.coords).frame(maxWidth: .infinity).frame(height: 190).background(TrailShape.background)
                    } else {
                        TabView(selection: $page) {
                            ForEach(Array(photos.enumerated()), id: \.offset) { i, img in
                                Image(uiImage: img).resizable().scaledToFill().frame(height: 190).clipped().tag(i)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .automatic : .never))
                        .frame(height: 190)
                        // the route in the corner, like the trail page
                        TrailShape(coords: trail.coords).frame(width: 58, height: 58)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .padding(10)
                    }
                    if hiked {
                        Label("Hiked", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                            .padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .frame(height: 190)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .padding(.bottom, 4)
                HStack(alignment: .firstTextBaseline) { Text(trail.name).font(.title3.weight(.semibold)).lineLimit(2); KindBadge(trail: trail) }
                HStack(spacing: 6) {
                    if !trail.placeLine.isEmpty { Text(trail.placeLine).lineLimit(1) }
                    if let r = rating { Text("·"); Image(systemName: "star.fill").foregroundStyle(.yellow); Text(String(format: "%.1f", r)) }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(trail.difficulty.color).frame(width: 11, height: 11)
                    Text(trail.difficulty.label)
                    Text("·"); Text(trail.lengthText)
                    Text("·"); Text("Est. \(Units.shortDuration(minutes: trail.minutes))")
                }
                .font(.subheadline)
                Text("\(Units.feet(trail.gainM)) gain · \(trail.routeDetail)").font(.subheadline).foregroundStyle(.secondary)
                if !trail.scenicLine.isEmpty {
                    Text(trail.scenicLine).font(.subheadline).foregroundStyle(Color.brand).lineLimit(2)
                }
                if let r = RecommendStore.shared.lists(for: trail) {
                    Label("On \(r.count) of \(r.of) best-hikes lists", systemImage: "hand.thumbsup.fill").font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(trail.name), \(trail.place), \(trail.difficulty.label), \(Units.miles(trail.lengthM))")
        .accessibilityAddTraits(.isButton)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 10) {
                Button { if offline.item(kind: .trail, id: trail.id) == nil { offline.download(trail: trail) } } label: {
                    roundIcon(downloadIcon)
                }
                .accessibilityLabel("Offline download for \(trail.name)")
                Button { store.toggleSaved(trail) } label: {
                    roundIcon(store.isSaved(trail) ? "heart.fill" : "heart", tint: store.isSaved(trail) ? .pink : .primary)
                }
                .accessibilityLabel(store.isSaved(trail) ? "Remove \(trail.name) from favorites" : "Add \(trail.name) to favorites")
            }
            .buttonStyle(.plain)
            .padding(10)
        }
        // photos load as cards scroll into view, a few at a time (the same rules as search)
        .onAppear { preloader.appeared(trail, parts: parts, rank: rank) }
        .onDisappear { preloader.disappeared(trail, parts: parts) }
    }

    private var hiked: Bool { store.hikes.contains { $0.trailId == trail.id } }

    /// Only a rating already read and checked on a trail page; nothing is looked up while scrolling.
    private var rating: Double? {
        for src in [ReviewSource.alltrails] {
            if let s = SummaryStore.load(trail, src.rawValue), let r = s.rating, !s.mismatch { return r }
        }
        return nil
    }

    private var downloadIcon: String {
        guard let g = offline.group(kind: .trail, id: trail.id) else { return "arrow.down.circle" }
        return g.isComplete ? "checkmark.circle.fill" : "arrow.down.circle.dotted"
    }

    private func roundIcon(_ name: String, tint: Color = .primary) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium)).foregroundStyle(tint)
            .frame(width: 42, height: 42)
            .background(Color(.systemBackground).opacity(0.92), in: Circle())
            .shadow(color: .black.opacity(0.12), radius: 2)
    }
}

struct ParkCard: View {
    var park: Park
    var trailCount: Int

    var body: some View {
        NavigationLink(value: park.id) {
            VStack(alignment: .leading, spacing: 4) {
                TrailShape(coords: park.outline.polygons.first?.first ?? [], color: .brand.opacity(0.8))
                    .frame(width: 200, height: 110)
                    .background(TrailShape.background)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                Text(park.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(trailCount) trails · \(park.designation)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 200, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - filters

struct FilterChips: View {
    @Binding var filter: TrailFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if filter.isActive {
                    chip("Clear", systemImage: "xmark") { filter = TrailFilter() }
                }
                Menu { multi(Difficulty.allCases, set: $filter.difficulties, label: \.label) } label: {
                    chipLabel("Difficulty", active: !filter.difficulties.isEmpty)
                }
                Menu { multi(LengthBucket.allCases, set: $filter.lengths, label: \.rawValue) } label: {
                    chipLabel("Length", active: !filter.lengths.isEmpty)
                }
                Menu { multi(GainBucket.allCases, set: $filter.gains, label: \.rawValue) } label: {
                    chipLabel("Elevation gain", active: !filter.gains.isEmpty)
                }
                Menu { multi(RouteType.allCases, set: $filter.routeTypes, label: \.label) } label: {
                    chipLabel("Route type", active: !filter.routeTypes.isEmpty)
                }
            }
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityIdentifier("filterChips")
    }

    @ViewBuilder
    private func multi<T: Hashable>(_ all: [T], set: Binding<Set<T>>, label: KeyPath<T, String>) -> some View {
        ForEach(all, id: \.self) { v in
            Button {
                if set.wrappedValue.contains(v) { set.wrappedValue.remove(v) } else { set.wrappedValue.insert(v) }
            } label: {
                if set.wrappedValue.contains(v) { Label(v[keyPath: label], systemImage: "checkmark") } else { Text(v[keyPath: label]) }
            }
        }
    }

    private func chipLabel(_ text: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Text(text)
            Image(systemName: "chevron.down").font(.caption2)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(active ? Color.brand.opacity(0.22) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(active ? Color.brand : Color.primary)
    }

    private func chip(_ text: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}
