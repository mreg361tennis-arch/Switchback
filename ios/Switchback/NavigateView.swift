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
            .toolbar(.hidden, for: .navigationBar)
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

    // MARK: during a hike, laid out like AllTrails: turn panel on top, stats sheet below

    @State private var northLock = false
    @State private var following = true
    @State private var expanded = true

    private var returning: Bool {
        guard let t = hike.trail, t.routeType == .outAndBack, let e = hike.engine else { return false }
        return e.along > t.oneWayM
    }

    private var live: some View {
        ZStack(alignment: .bottom) {
            TrailMap(mode: .navigate, focus: hike.trail, walked: hike.recorder.path, locateToken: locateToken,
                     bottomInset: panelHeight + 8, hillshade: hillshade, contours: contours,
                     northLock: northLock, routeReversed: returning, onFollowChange: { following = $0 })
                .ignoresSafeArea(edges: .top)
            VStack(spacing: 10) {
                if let cue = hike.nextCue, let d = hike.distanceToCue { turnPanel(cue, distance: d) }
                if hike.engine?.status == .offRoute {
                    Label("Off route · \(Units.feet(hike.engine?.distanceFromTrail ?? 0)) from the trail", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("offRouteBanner")
                }
                HStack(alignment: .top) {
                    gpsBadge
                    Spacer()
                    VStack(spacing: 0) {
                        Menu {
                            Toggle("Terrain shading", isOn: $hillshade)
                            Toggle("Contour lines", isOn: $contours)
                            Toggle("Spoken turns and alerts", isOn: $hike.voiceEnabled)
                        } label: { icon("square.3.layers.3d") }
                        .accessibilityLabel("Map layers and voice")
                        Divider().frame(width: 30)
                        Button { northLock.toggle() } label: {
                            Image(systemName: northLock ? "location.north.circle.fill" : "safari")
                                .font(.system(size: 21, weight: .medium))
                                .foregroundStyle(northLock ? Color.red : Color.primary)
                                .frame(width: 48, height: 48).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("compassLock")
                        .accessibilityLabel(northLock ? "North up, locked. Tap to turn with the phone" : "Turns with the phone. Tap to lock north up")
                    }
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                }
                Spacer()
                HStack {
                    if !following {
                        Button { locateToken += 1 } label: {
                            Label("Recenter", systemImage: "location.fill")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 11)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("recenterButton")
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 12).padding(.top, 6)
            .padding(.bottom, panelHeight + 10)
            statsSheet.measureHeight($panelHeight)
        }
        .confirmationDialog("Finish this hike?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Finish and save") { if let h = hike.finish() { store.addHike(h) } }
            Button("Discard", role: .destructive) { _ = hike.finish() }
            Button("Keep going", role: .cancel) {}
        }
    }

    private func turnPanel(_ cue: TurnCue, distance d: Double) -> some View {
        HStack(spacing: 14) {
            Image(systemName: cue.symbol).font(.system(size: 34, weight: .bold)).frame(width: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(d < 25 ? "Now" : Units.shortDistance(d)).font(.title2.weight(.bold)).monospacedDigit()
                Text(cue.instruction).font(.headline).lineLimit(2)
                if !cue.others.isEmpty { Text("Junction with \(cue.others)").font(.caption).lineLimit(1).opacity(0.85) }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(Color.adaptive(light: UIColor(red: 0.10, green: 0.33, blue: 0.17, alpha: 1),
                                   dark: UIColor(red: 0.13, green: 0.38, blue: 0.20, alpha: 1)), in: RoundedRectangle(cornerRadius: 18))
        .shadow(radius: 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("turnPanel")
    }

    private var gpsBadge: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let level = hike.gpsLevel
            let bars = level == .strong ? 3 : level == .good ? 2 : level == .weak ? 1 : 0
            HStack(spacing: 5) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(0..<3, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 1).frame(width: 3, height: CGFloat(5 + i * 3)).opacity(i < bars ? 1 : 0.3)
                    }
                }
                Text(level.rawValue).font(.caption.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(bars >= 2 ? Color.green.opacity(0.85) : bars == 1 ? Color.orange : Color.gray, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("gpsBadge")
            .accessibilityValue(hike.liveActivityOn ? "live activity on" : "live activity off")
        }
    }

    private var statsSheet: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 12) {
                Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 40, height: 5)
                if expanded { fullStats } else { compactStats }
            }
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .background(Color(.systemBackground), in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22))
            .shadow(color: .black.opacity(0.12), radius: 6, y: -2)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 15).onEnded { v in
                withAnimation(.snappy) {
                    if v.translation.height > 30 { expanded = false } else if v.translation.height < -30 { expanded = true }
                }
            })
        }
    }

    private var compactStats: some View {
        HStack(spacing: 14) {
            Text(Units.clock(seconds: hike.elapsed)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
            Divider().frame(height: 30)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(String(format: "%.2f", hike.recorder.distance / Units.metersPerMile)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                Text("mi").font(.headline)
            }
            Spacer()
            Button { withAnimation(.snappy) { expanded = true } } label: {
                Image(systemName: "chevron.up").font(.headline).frame(width: 40, height: 40)
                    .background(Color(.tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show all stats")
        }
    }

    private var fullStats: some View {
        VStack(spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    BigStat(title: "Time", value: Units.clock(seconds: hike.elapsed), unit: "")
                    BigStat(title: "Distance", value: String(format: "%.2f", hike.recorder.distance / Units.metersPerMile), unit: "mi")
                    BigStat(title: "Elev. gain", value: feetNumber(hike.gain), unit: "ft")
                }
                GridRow {
                    BigStat(title: "Remaining", value: hike.engine.map { String(format: "%.2f", $0.distanceLeft / Units.metersPerMile) } ?? "–", unit: hike.engine == nil ? "" : "mi")
                    BigStat(title: "Pace", value: Units.pace(meters: hike.recorder.distance, seconds: hike.recorder.movingSeconds), unit: "")
                    BigStat(title: "Speed", value: String(format: "%.1f", hike.speed * 2.23694), unit: "mph")
                }
                GridRow {
                    BigStat(title: "Elev. loss", value: feetNumber(hike.loss), unit: "ft")
                    BigStat(title: "Elevation", value: currentElevation, unit: "")
                    BigStat(title: "Climb left", value: hike.engine.map { feetNumber($0.climbLeft.gain) } ?? "–", unit: hike.engine == nil ? "" : "ft")
                }
            }
            .accessibilityIdentifier("navStats")
            if let e = hike.engine {
                NavElevationChart(profile: e.fullProfile, marker: e.along).frame(height: 110)
            }
            HStack(spacing: 12) {
                if hike.state == .running {
                    Button { hike.pause() } label: {
                        Label("Pause", systemImage: "pause.fill").font(.headline).frame(maxWidth: 200).padding(.vertical, 13)
                            .background(Color.brand, in: Capsule()).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button { hike.resume() } label: {
                        Label("Resume", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(Color.brand, in: Capsule()).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    Button { confirmFinish = true } label: {
                        Label("Finish", systemImage: "flag.checkered").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(Color.red.opacity(0.14), in: Capsule()).foregroundStyle(Color.red)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
            Button { withAnimation(.snappy) { expanded = false } } label: {
                Image(systemName: "chevron.down").font(.subheadline).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show less")
        }
    }

    private func feetNumber(_ m: Double) -> String { "\(Int((m * Units.feetPerMeter).rounded()))" }

    private var currentElevation: String {
        if let a = hike.lastFix?.altitude, let va = hike.lastFix?.verticalAccuracy, va > 0, va < 20 { return Units.feet(a) }
        if let p = hike.engine?.profileElevation { return Units.feet(p) }
        return "–"
    }
}
