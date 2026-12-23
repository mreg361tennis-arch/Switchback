import SwiftUI
import SwitchbackCore

struct TrailDetailView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var offline: OfflineManager
    @EnvironmentObject var app: AppState
    var trail: Trail
    @StateObject private var extras: TrailExtras
    @State private var gpxURL: URL?
    @State private var scrub: Double?
    @AppStorage("layer3DBuildings") private var buildings3D = false
    @State private var flipped = false
    @State private var extending = false
    @State private var directions = false
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    init(trail: Trail) {
        self.trail = trail
        _extras = StateObject(wrappedValue: TrailExtras(trail: trail))
    }

    var body: some View {
        let trail = flipped ? self.trail.reversed() : self.trail
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TrailMap(mode: .detail, focus: trail, showsUser: true, cameraBounds: trail.bbox,
                         pins: store.pins, landmarks: trail.landmarks ?? [], marker: scrub.map { Polyline(trail.coords).point(at: $0) }, buildings3D: buildings3D)
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                PhotoStrip(extras: extras)

                VStack(alignment: .leading, spacing: 4) {
                    Text(trail.name).font(.title2.bold()).accessibilityIdentifier("trailTitle")
                    if !trail.place.isEmpty {
                        if let pid = trail.parkId, store.park(pid) != nil {
                            NavigationLink(value: pid) { Text(trail.place) }.font(.subheadline)
                        } else {
                            Text(trail.placeRepeatsCity ? trail.placeLine : trail.place).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if !trail.cityState.isEmpty && !trail.placeRepeatsCity { Text(trail.cityState).font(.caption).foregroundStyle(.secondary) }
                    HStack { DifficultyBadge(difficulty: trail.difficulty); Text("Difficulty, time and gain are estimates from map data").font(.caption).foregroundStyle(.secondary) }
                }

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        StatTile(title: "Length", value: Units.miles(trail.lengthM))
                        StatTile(title: "Elevation gain", value: Units.feet(trail.gainM))
                        StatTile(title: "Route type", value: trail.routeLabel)
                    }
                    GridRow {
                        StatTile(title: "Est. time", value: Units.duration(minutes: trail.minutes))
                        StatTile(title: "High point", value: Units.feet(trail.maxEleM))
                        StatTile(title: "Start", value: Units.feet(trail.startEleM))
                    }
                }
                .accessibilityIdentifier("trailStats")
                Text(TrailDescription.make(trail)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trailDescription")
                if trail.routeType == .outAndBack {
                    Text("Out & back: \(Units.miles(trail.oneWayM)) each way.").font(.caption).foregroundStyle(.secondary)
                }
                if let c = trail.combo {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Made from " + c.parts.joined(separator: ", ")).font(.subheadline)
                        if c.stemM > 30 {
                            Text("Includes \(Units.miles(c.stemM)) each way between the start and the loop.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("comboParts")
                }
                if trail.routeType == .loop && trail.routeLabel == "Loop" && trail.coords.count > 2 {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(flipped ? "Walking it the other way" : "Suggested direction").font(.subheadline.weight(.semibold))
                            Text(directionNote).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { flipped.toggle() } label: { Label("Flip", systemImage: "arrow.triangle.2.circlepath") }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("flipDirectionButton")
                    }
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Elevation").font(.headline)
                    NavElevationChart(profile: trail.profile, onScrub: { scrub = $0 }).frame(height: 160)
                        .accessibilityIdentifier("trailElevationChart")
                    Group {
                        if let d = scrub, let e = ProfileMath.elevation(trail.profile, at: d) {
                            let g = ProfileMath.grade(trail.profile, at: d) * 100
                            Text("\(Units.miles(d)) · \(Units.feet(e)) · \(String(format: "%+.0f", g))% grade")
                        } else {
                            Text("Drag along the chart to see a spot on the map.")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if trail.routeType == .outAndBack { Text("Shown one way.").font(.caption).foregroundStyle(.secondary) }
                }

                HStack(spacing: 12) {
                    Button {
                        app.pendingNavigationTrail = trail
                        app.tab = .navigate
                    } label: {
                        Label("Navigate", systemImage: "location.north.line.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("navigateButton")
                    Button { store.toggleSaved(trail) } label: {
                        Label(store.isSaved(trail) ? "Saved" : "Save", systemImage: store.isSaved(trail) ? "heart.fill" : "heart")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button { directions = true } label: {
                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("trailDirectionsButton")
                if let b = store.routeBuilder, !b.pieces(for: trail).isEmpty {
                    Button { extending = true } label: {
                        Label("Extend this hike", systemImage: "point.topleft.down.to.point.bottomright.curvepath").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("extendHikeButton")
                }
                DownloadButton(kind: .trail, id: trail.id, estimate: trail.downloadBytes, bbox: trail.bbox) { offline.download(.trail(trail), layers: $0) }
                    .accessibilityIdentifier("downloadTrailButton")
                if let url = gpxURL {
                    ShareLink(item: url) { Label("Export GPX", systemImage: "square.and.arrow.up") }
                }
                if let link = officialLink {
                    Link(destination: link) { Label("Official page", systemImage: "safari") }
                }
                LandmarksSection(trail: trail)
                GettingThereSection(trail: trail)
                ParkAlertsSection(extras: extras, park: trail.parkId.flatMap { store.park($0) })
                BusynessSection(trail: trail, extras: extras)
                AboutSection(extras: extras)
                if !trail.isCustom && !trail.isCombo { ReviewsSection(trail: trail) }
                if trail.isCustom {
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete this route", systemImage: "trash") }
                }
                Text("Trail line from \(sourceName). Stats computed from USGS elevation data.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle(trail.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { gpxURL = writeGPX(); store.viewed(self.trail) }
        .task { await extras.refresh(park: self.trail.parkId.flatMap { store.park($0) }) }
        .fullScreenCover(isPresented: $extending) { RouteEditorView(mode: .extend(trail)).environmentObject(store) }
        .fullScreenCover(isPresented: $directions) {
            DirectionsView(to: Place(name: "Start of \(trail.name)", kind: "trailhead", coord: trail.start), alternatives: false)
                .environmentObject(store).environmentObject(app)
        }
        .confirmationDialog("Delete \(self.trail.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { store.deleteRoute(self.trail); dismiss() }
        }
    }

    private var directionNote: String {
        if trail.isCombo {
            return flipped ? "Climbs the gentler side and comes down the steeper side."
                           : "Climbs the steeper side and comes down the gentler side."
        }
        return "The map arrows, chart and turns follow the direction you pick."
    }

    private var sourceName: String {
        switch trail.source {
        case "nps": return "the National Park Service"
        case "usfs": return "the USDA Forest Service"
        case "combo": return "OpenStreetMap and Forest Service trails joined into a loop"
        case "custom": return "the trails you picked"
        default: return "OpenStreetMap"
        }
    }

    private var officialLink: URL? {
        if let pid = trail.parkId, let p = store.park(pid), let u = URL(string: p.website), u.scheme?.hasPrefix("http") == true { return u }
        return nil
    }

    private func writeGPX() -> URL? {
        let safe = trail.name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).gpx")
        do { try GPX.trail(trail).write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }
}

struct ParkView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var offline: OfflineManager
    var park: Park

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(park.designation).foregroundStyle(.secondary)
                    Text("\(park.trailIds.count) trails · \(String(format: "%.0f", park.areaKm2 * 0.386102)) sq mi")
                        .font(.subheadline)
                }
                // each control in its own row, so a tap on one doesn't trigger the others
                if park.downloadBytes != nil {
                    DownloadButton(kind: .park, id: park.id, estimate: park.downloadBytes, bbox: park.bbox) { offline.download(.park(park), layers: $0) }
                } else {
                    Text("This park is too large for one download. On Explore, draw a box around it and the app splits it into parts.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let u = URL(string: park.website), u.scheme?.hasPrefix("http") == true {
                    Link("Official page", destination: u)
                }
            }
            Section("Trails") {
                ForEach(store.trails(in: park).sorted { $0.name < $1.name }) { t in
                    NavigationLink(value: t.id) { TrailRow(trail: t, saved: store.isSaved(t)) }
                }
            }
        }
        .navigationTitle(park.name)
    }
}
