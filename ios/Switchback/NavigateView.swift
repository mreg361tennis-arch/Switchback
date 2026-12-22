import SwiftUI
import SwitchbackCore

struct NavigateView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var hike: HikeSession
    @EnvironmentObject var app: AppState
    @State private var confirmFinish = false
    @State private var locateToken = 0
    @State private var picked: Trail?
    @State private var panelHeight: CGFloat = 0

    @AppStorage("layerHillshade") private var hillshade = true
    @AppStorage("layerContours") private var contours = true
    @State private var barHeight: CGFloat = 0

    var body: some View {
        NavigationStack {
            Group {
                if hike.state == .idle { idle } else { live }
            }
            .navigationTitle(hike.state == .idle ? "" : (hike.trail?.name ?? "Recording"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(hike.state == .idle ? .hidden : .visible, for: .navigationBar)
        }
        .onAppear { if let t = app.pendingNavigationTrail { picked = t; app.pendingNavigationTrail = nil } }
        .onChange(of: app.pendingNavigationTrail) { _, t in if let t { picked = t; app.pendingNavigationTrail = nil } }
    }

    // MARK: before starting: a full map with Start, like AllTrails

    private var idle: some View {
        ZStack(alignment: .bottom) {
            TrailMap(mode: picked == nil ? .navigate : .detail, focus: picked, locateToken: locateToken,
                     cameraBounds: picked?.bbox, bottomInset: barHeight, hillshade: hillshade, contours: contours)
                .id(picked?.id ?? "free")
                .ignoresSafeArea(edges: .top)
                .accessibilityIdentifier("navigateMap")
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    if let t = picked {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.headline).lineLimit(1)
                                Text("\(Units.miles(t.lengthM)) · \(Units.feet(t.gainM)) gain · \(t.difficulty.label)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Button { picked = nil } label: { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Clear trail")
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        trailMenu
                    }
                    Spacer()
                    VStack(spacing: 0) {
                        Menu {
                            Toggle("Terrain shading", isOn: $hillshade)
                            Toggle("Contour lines", isOn: $contours)
                        } label: { icon("square.3.layers.3d") }
                        .accessibilityLabel("Map layers")
                        Divider().frame(width: 30)
                        Menu {
                            Toggle("Spoken alerts and mile splits", isOn: $hike.voiceEnabled)
                        } label: { icon("speaker.wave.2") }
                        .accessibilityLabel("Voice settings")
                    }
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                }
                Spacer()
                HStack {
                    Button { locateToken += 1 } label: { icon("location").background(.regularMaterial, in: Circle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show my location")
                    Spacer()
                }
            }
            .padding(.horizontal, 14).padding(.top, 8)
            .padding(.bottom, barHeight + 10)
            startBar.measureHeight($barHeight)
        }
    }

    private var trailMenu: some View {
        let saved = store.savedTrails, recent = store.recentTrails.filter { !store.isSaved($0) }
        return Menu {
            if !saved.isEmpty { Section("Favorites") { ForEach(saved.prefix(15)) { t in Button(t.name) { picked = t } } } }
            if !recent.isEmpty { Section("Recently viewed") { ForEach(recent.prefix(10)) { t in Button(t.name) { picked = t } } } }
            if saved.isEmpty && recent.isEmpty { Text("Open a trail on Explore and tap Navigate") }
        } label: {
            Label("Choose a trail", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(.regularMaterial, in: Capsule())
        }
        .accessibilityIdentifier("chooseTrail")
    }

    private var startBar: some View {
        HStack(spacing: 14) {
            Text("0:00").font(.system(size: 28, weight: .semibold)).monospacedDigit().lineLimit(1)
            Divider().frame(height: 34)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("0.00").font(.system(size: 28, weight: .semibold)).monospacedDigit().lineLimit(1)
                Text("mi").font(.headline)
            }
            Spacer()
            Button { hike.start(trail: picked) } label: {
                Label("Start", systemImage: "location.north.fill")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 22).padding(.vertical, 14)
                    .background(Color.brand, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("startNavigation")
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background(Color(.systemBackground), in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22))
        .shadow(color: .black.opacity(0.12), radius: 6, y: -2)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium))
            .frame(width: 48, height: 48).contentShape(Rectangle())
    }

    // MARK: during a hike

    private var live: some View {
        ZStack(alignment: .bottom) {
            TrailMap(mode: .navigate, focus: hike.trail, walked: hike.recorder.path, locateToken: locateToken,
                     bottomInset: panelHeight + 12, hillshade: hillshade, contours: contours)
                .ignoresSafeArea(edges: .top)
            VStack(spacing: 10) {
                if hike.engine?.status == .offRoute {
                    Label("Off route · \(Units.feet(hike.engine?.distanceFromTrail ?? 0)) from the trail", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("offRouteBanner")
                }
                HStack {
                    Button { locateToken += 1 } label: {
                        Image(systemName: "location.north.line.fill").frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                    }
                    Spacer()
                }
                panel
            }
            .padding(12)
            .measureHeight($panelHeight)
        }
        .confirmationDialog("Finish this hike?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Finish and save") { if let h = hike.finish() { store.addHike(h) } }
            Button("Discard", role: .destructive) { _ = hike.finish() }
            Button("Keep going", role: .cancel) {}
        }
    }

    private var panel: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        StatTile(title: "Distance", value: Units.miles(hike.recorder.distance))
                        StatTile(title: "Left", value: hike.engine.map { Units.miles($0.distanceLeft) } ?? "–")
                        StatTile(title: "Time", value: Units.clock(seconds: hike.elapsed))
                    }
                    GridRow {
                        StatTile(title: "Gained", value: Units.feet(hike.gain))
                        StatTile(title: "Lost", value: Units.feet(hike.loss))
                        StatTile(title: "Elevation", value: currentElevation)
                    }
                    GridRow {
                        StatTile(title: "Climb left", value: hike.engine.map { Units.feet($0.climbLeft.gain) } ?? "–")
                        StatTile(title: "Pace", value: Units.pace(meters: hike.recorder.distance, seconds: hike.recorder.movingSeconds))
                        StatTile(title: "Moving", value: Units.clock(seconds: hike.recorder.movingSeconds))
                    }
                }
                .accessibilityIdentifier("navStats")
                if let e = hike.engine {
                    ElevationChart(profile: e.fullProfile, marker: e.along).frame(height: 90)
                }
                HStack {
                    if hike.state == .running {
                        Button { hike.pause() } label: { Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    } else {
                        Button { hike.resume() } label: { Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button { confirmFinish = true } label: { Label("Finish", systemImage: "flag.checkered").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .tint(.red)
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private var currentElevation: String {
        if let a = hike.lastFix?.altitude, let va = hike.lastFix?.verticalAccuracy, va > 0, va < 20 { return Units.feet(a) }
        if let p = hike.engine?.profileElevation { return Units.feet(p) }
        return "–"
    }
}
