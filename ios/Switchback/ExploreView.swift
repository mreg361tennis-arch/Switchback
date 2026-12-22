import MapLibre
import SwiftUI
import SwitchbackCore

struct ExploreView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var offline: OfflineManager
    @State private var filter = TrailFilter()
    @State private var query = ""
    @State private var visible: [Double] = [-112.1, 34.6, -111.35, 35.45]
    @State private var zoom: Double = 10
    @State private var selectedId: String?
    @State private var expanded = false
    @State private var locateToken = 0
    @State private var path = NavigationPath()
    @State private var confirmArea = false
    @State private var areaNote = ""
    @FocusState private var searchFocused: Bool

    private var filtered: [Trail] { store.trails.filter { filter.matches($0) } }
    private var inView: [Trail] {
        filtered.filter { t in
            t.start.lon >= visible[0] && t.start.lon <= visible[2] && t.start.lat >= visible[1] && t.start.lat <= visible[3]
        }
    }
    private var selected: Trail? { selectedId.flatMap { store.trail($0) } }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                TrailMap(mode: .explore, trails: filtered, focus: selected, locateToken: locateToken,
                         cameraBounds: store.regionInfos.first?.bbox, bottomInset: sheetHeight,
                         onSelectTrail: { id in selectedId = id; expanded = false },
                         onRegionChange: { b, z in visible = b; zoom = z })
                    .ignoresSafeArea(edges: .top)
                    .accessibilityIdentifier("exploreMap")

                VStack {
                    HStack {
                        Spacer()
                        VStack(spacing: 10) {
                            mapButton("arrow.down.circle") { prepareAreaDownload() }
                                .accessibilityIdentifier("downloadAreaButton")
                        }
                    }
                    Spacer()
                    HStack {
                        mapButton("location.fill") { locateToken += 1 }
                        Spacer()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 60)
                .padding(.bottom, expanded ? 470 : (selected == nil ? 170 : 290))

                VStack(spacing: 8) {
                    if let t = selected, !expanded {
                        Button { path.append(t.id) } label: {
                            TrailRow(trail: t, saved: store.isSaved(t))
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                        .accessibilityIdentifier("selectedTrailCard")
                    }
                    sheet
                }
                .measureHeight($sheetHeight)
            }
            .navigationDestination(for: String.self) { id in
                if let t = store.trail(id) { TrailDetailView(trail: t) }
                else if let p = store.park(id) { ParkView(park: p) }
            }
            .confirmationDialog("Download this area?", isPresented: $confirmArea, titleVisibility: .visible) {
                Button("Download") {
                    let b = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: visible[1], longitude: visible[0]),
                                                ne: CLLocationCoordinate2D(latitude: visible[3], longitude: visible[2]))
                    offline.download(bounds: b, name: areaName())
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text(areaNote) }
            .alert("Area too large", isPresented: $areaTooBig) {
                Button("OK") {}
            } message: { Text(areaNote) }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    @State private var areaTooBig = false
    @State private var sheetHeight: CGFloat = 0

    private func areaName() -> String {
        let near = inView.first?.parkName ?? inView.first?.name
        return near.map { "Area near \($0)" } ?? String(format: "Area %.3f, %.3f", (visible[1] + visible[3]) / 2, (visible[0] + visible[2]) / 2)
    }

    private func prepareAreaDownload() {
        let c = OfflineManager.areaCheck(bounds: visible, stats: store.tileStats)
        if c.ok {
            areaNote = "About \(Units.bytes(c.totalBytes)) for the map on screen, zoom levels 10 to 15, including terrain shading and contours."
            areaTooBig = false
            confirmArea = true
        } else {
            areaNote = "The base map for this view is about \(c.estimate.baseTiles.formatted()) tiles and \(Units.bytes(c.estimate.baseBytes)). OpenFreeMap allows 3,000 tiles and 50 MB per download, so zoom in and download it in parts. The whole view would be about \(Units.bytes(c.totalBytes)) with terrain shading."
            areaTooBig = true
        }
    }

    private func mapButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(.regularMaterial, in: Circle())
                .shadow(radius: 2)
        }
        .buttonStyle(.plain)
    }

    private var sheet: some View {
        VStack(spacing: 10) {
            Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 40, height: 5).padding(.top, 6)
                .onTapGesture { withAnimation { expanded.toggle() } }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search trails and parks", text: $query)
                    .focused($searchFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("searchField")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            .onChange(of: searchFocused) { _, f in if f { withAnimation { expanded = true } } }

            FilterChips(filter: $filter)

            if expanded {
                list
            } else {
                Text(summary).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .frame(height: expanded ? 460 : nil)
        .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20))
        .gesture(DragGesture(minimumDistance: 20).onEnded { v in
            withAnimation { if v.translation.height < -30 { expanded = true } else if v.translation.height > 30 { expanded = false; searchFocused = false } }
        })
    }

    private var summary: String {
        if store.trails.isEmpty { return store.status }
        if zoom < 9 { return "Zoom in to see trails. \(filtered.count) trails loaded." }
        return "\(inView.count) trails in this area"
    }

    @ViewBuilder private var list: some View {
        List {
            if !query.isEmpty {
                let parks = Search.parks(query, in: store.parks)
                if !parks.isEmpty {
                    Section("Parks") {
                        ForEach(parks.prefix(5)) { p in
                            NavigationLink(value: p.id) {
                                VStack(alignment: .leading) {
                                    Text(p.name).font(.headline)
                                    Text("\(p.designation) · \(p.trailIds.count) trails").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                }
                Section("Trails") {
                    ForEach(Search.trails(query, in: filtered).prefix(60)) { t in
                        NavigationLink(value: t.id) { TrailRow(trail: t, saved: store.isSaved(t)) }
                            .listRowBackground(Color.clear)
                    }
                }
            } else {
                Section("\(inView.count) trails in this area") {
                    ForEach(inView.sorted { $0.name < $1.name }.prefix(200)) { t in
                        NavigationLink(value: t.id) { TrailRow(trail: t, saved: store.isSaved(t)) }
                            .listRowBackground(Color.clear)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("trailList")
    }
}

struct FilterChips: View {
    @Binding var filter: TrailFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if filter.isActive {
                    chip("Clear", active: false, systemImage: "xmark") { filter = TrailFilter() }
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
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(active ? Color.brand.opacity(0.22) : Color(.tertiarySystemFill), in: Capsule())
        .foregroundStyle(active ? Color.brand : Color.primary)
    }

    private func chip(_ text: String, active: Bool, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
