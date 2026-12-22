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

    var body: some View {
        NavigationStack {
            Group {
                if hike.state == .idle { chooser } else { live }
            }
            .navigationTitle(hike.state == .idle ? "Navigate" : (hike.trail?.name ?? "Recording"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { if let t = app.pendingNavigationTrail { picked = t; app.pendingNavigationTrail = nil } }
        .onChange(of: app.pendingNavigationTrail) { _, t in if let t { picked = t; app.pendingNavigationTrail = nil } }
    }

    // MARK: before starting

    private var chooser: some View {
        List {
            if let t = picked {
                Section {
                    TrailRow(trail: t)
                    TrailMap(mode: .detail, focus: t, cameraBounds: t.bbox).frame(height: 200)
                        .listRowInsets(EdgeInsets())
                    Button { hike.start(trail: t) } label: {
                        Label("Start navigation", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("startNavigation")
                }
            }
            Section {
                Toggle("Spoken alerts and mile splits", isOn: $hike.voiceEnabled)
                Button { hike.start(trail: nil) } label: { Label("Record a hike without a trail", systemImage: "record.circle") }
            }
            let saved = store.trails.filter { store.savedIds.contains($0.id) }
            if !saved.isEmpty {
                Section("Saved trails") {
                    ForEach(saved) { t in Button { picked = t } label: { TrailRow(trail: t) }.buttonStyle(.plain) }
                }
            }
            if picked == nil && saved.isEmpty {
                Section { Text("Open a trail in Explore and tap Navigate, or save trails to pick them here.").foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: during a hike

    private var live: some View {
        ZStack(alignment: .bottom) {
            TrailMap(mode: .navigate, focus: hike.trail, walked: hike.recorder.path, locateToken: locateToken,
                     bottomInset: panelHeight + 12)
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
