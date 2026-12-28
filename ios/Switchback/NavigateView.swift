import SwiftUI
import SwitchbackCore

struct NavigateView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var hike: HikeSession
    @EnvironmentObject var app: AppState
    @State private var confirmFinish = false
    @State private var confirmWeb = false
    @State private var locateToken = 0
    @State private var picked: Trail?
    @State private var showCard = false
    @State private var panelHeight: CGFloat = 0

    @AppStorage("layerHillshade") private var hillshade = true
    @AppStorage("layerContours") private var contours = true
    @AppStorage("layer3DBuildings") private var buildings3D = false
    @AppStorage("layerSatellite") private var satellite = false
    @State private var barHeight: CGFloat = 0

    var body: some View {
        NavigationStack {
            Group {
                if hike.state == .idle { idle } else { live }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear { if let t = app.pendingNavigationTrail { picked = t; app.pendingNavigationTrail = nil } }
        .onChange(of: app.pendingNavigationTrail) { _, t in if let t { picked = t; showCard = false; app.pendingNavigationTrail = nil } }
        .sheet(isPresented: $showCard) {
            if let t = picked { NavigateTrailCard(trail: t) }
        }
    }

    // MARK: before starting: a full map with Start, like AllTrails

    private var idle: some View {
        ZStack(alignment: .bottom) {
            TrailMap(mode: picked == nil ? .navigate : .detail, focus: picked, locateToken: locateToken,
                     cameraBounds: picked?.bbox, bottomInset: barHeight, hillshade: hillshade, contours: contours,
                     pins: store.pins, buildings3D: buildings3D, satellite: satellite)
                .id(picked?.id ?? "free")
                .ignoresSafeArea(edges: .top)
                .accessibilityIdentifier("navigateMap")
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    if let t = picked {
                        HStack(spacing: 8) {
                            // tapping the box opens the trail's card; the x still clears the route
                            Button { showCard = true } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name).font(.headline).lineLimit(1)
                                    Text("\(t.lengthText) · \(Units.feet(t.gainM)) gain · \(t.difficulty.label)")
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let w = t.eachWayText { Text(w).font(.caption2).foregroundStyle(.secondary) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("navigateTrailBox")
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
                        if hike.canFlip {
                            Button { hike.flipDirection() } label: { roundIcon("arrow.triangle.2.circlepath") }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("flipNavButton")
                                .accessibilityLabel("Walk this loop the other way")
                        }
                        Menu {
                            Toggle("Terrain shading", isOn: $hillshade)
                            Toggle("Contour lines", isOn: $contours)
                            Toggle("Satellite", isOn: $satellite)
                            #if PROTECTED_PLANET
                            PPMenuItems()
                            #endif
                        } label: { icon("square.3.layers.3d") }
                        .accessibilityLabel("Map layers")
                        Divider().frame(width: 30)
                        Button { buildings3D.toggle() } label: {
                            Text(buildings3D ? "2D" : "3D").font(.system(size: 15, weight: .bold)).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(buildings3D ? "Flat map" : "Tilted map with 3D buildings")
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
                    ElevationChip()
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
            Button {
                if let t = picked, store.webNotice(t) != nil { confirmWeb = true }
                else { hike.start(trail: picked, builder: store.routeBuilder(at: picked?.start)) }
            } label: {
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
            .confirmationDialog(picked.flatMap { store.webNotice($0) } ?? "", isPresented: $confirmWeb, titleVisibility: .visible) {
                Button("Start anyway") { hike.start(trail: picked, builder: store.routeBuilder(at: picked?.start)) }
                Button("Cancel", role: .cancel) {}
            }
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
    @State private var sheetDrag: CGFloat = 0
    @State private var navScrub: Double?
    @State private var showTimeLeft = false
    @State private var shownPace: Double?
    @Environment(\.scenePhase) private var scenePhase
    private let paceTick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var returning: Bool {
        guard let t = hike.trail, t.routeType == .outAndBack, let e = hike.engine else { return false }
        return e.along > t.oneWayM
    }

    @State private var showPinMenu = false
    @State private var pinNote = ""
    @State private var askNote = false

    private var live: some View {
        GeometryReader { geo in liveStack(geo) }
    }

    private func liveStack(_ geo: GeometryProxy) -> some View {
        ZStack(alignment: .bottom) {
            TrailMap(mode: .navigate, focus: hike.trail, walked: hike.recorder.path, locateToken: locateToken,
                     bottomInset: panelHeight + 8, hillshade: hillshade, contours: contours,
                     northLock: northLock, routeReversed: returning, onFollowChange: { following = $0 },
                     pins: store.pins, cueMarker: hike.nextCueCoordinate,
                     marker: navScrub.flatMap { d in hike.engine.map { $0.route.point(at: d) } }, buildings3D: buildings3D, satellite: satellite,
                     guide: hike.engine?.status == .offRoute ? (hike.reroute?.backLine ?? []) : [],
                     newWay: hike.engine?.status == .offRoute ? (hike.reroute?.newWay?.line ?? []) : [])
                .frame(width: geo.size.width, height: geo.size.height)
                .ignoresSafeArea(edges: .top)
            // Buttons sit just above the stats panel.
            VStack { Spacer(minLength: 0)
                HStack(alignment: .bottom) {
                    compassButton
                    Spacer()
                    VStack(spacing: 10) {
                        if !following {
                            Button { locateToken += 1 } label: { roundIcon("location.fill") }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("recenterButton")
                                .accessibilityLabel("Recenter on my position")
                        }
                        Menu {
                            Button { hike.dropPin(kind: .car) } label: { Label("Car parked here", systemImage: PinKind.car.symbol) }
                            Button { hike.dropPin(kind: .water) } label: { Label("Water source", systemImage: PinKind.water.symbol) }
                            Button { hike.dropPin(kind: .steep) } label: { Label("Steep or tricky spot", systemImage: PinKind.steep.symbol) }
                            Button { hike.dropPin(kind: .photo) } label: { Label("Photo spot", systemImage: PinKind.photo.symbol) }
                            Button { askNote = true } label: { Label("Note…", systemImage: PinKind.note.symbol) }
                        } label: { roundIcon("mappin.and.ellipse") }
                        .accessibilityIdentifier("dropPinMenu")
                        .accessibilityLabel("Drop a pin here")
                        Menu {
                            Toggle("Terrain shading", isOn: $hillshade)
                            Toggle("Contour lines", isOn: $contours)
                            Toggle("Satellite", isOn: $satellite)
                            #if PROTECTED_PLANET
                            PPMenuItems()
                            #endif
                            Toggle("Spoken turns and alerts", isOn: $hike.voiceEnabled)
                        } label: { roundIcon("square.3.layers.3d") }
                        .accessibilityLabel("Map layers and voice")
                        Button { buildings3D.toggle() } label: {
                            Text(buildings3D ? "2D" : "3D").font(.system(size: 15, weight: .bold)).frame(width: 46, height: 46)
                                .background(.regularMaterial, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("toggle3DNav")
                        .accessibilityLabel(buildings3D ? "Flat map" : "Tilted map with 3D buildings")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, panelHeight + 10)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)   // never grows the map
            // Alerts hang from the top and are drawn last, so a tall stats panel can never push them off screen.
            VStack(spacing: 8) {
                if let cue = hike.nextCue, let d = hike.distanceToCue { turnPanel(cue, distance: d) }
                if hike.offRouteBannerVisible { offTrailBanner }
                if let why = unverifiedRoute { unverifiedBadge(why) }
                if let w = landWarning { unverifiedBadge(w) }
                if hike.engine?.walkingAgainst == true, hike.canFlip { againstBanner }
                if !hike.offRouteBannerVisible, let warn = hike.sunsetWarning { sunsetBanner(warn) }
                HStack(alignment: .top) {
                    gpsBadge
                    if !hike.offRouteAlertsOn, hike.engine != nil {
                        Button { hike.setOffRouteAlerts(on: true) } label: {
                            Image(systemName: "bell.slash.fill").font(.subheadline).foregroundStyle(.white)
                                .padding(7).background(Color.gray, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("alertsOffBell")
                        .accessibilityLabel("Off-trail alerts are off. Tap to turn them on")
                    }
                    Spacer()
                    liveSpeedReadout
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.top, 6)
            .frame(width: geo.size.width, height: max(0, geo.size.height - panelHeight - 10), alignment: .top)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            statsSheet.measureHeight($panelHeight)
        }
        .confirmationDialog("Finish this hike?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Finish and save") { if let h = hike.finish() { store.addHike(h) } }
            Button("Discard", role: .destructive) { _ = hike.finish() }
            Button("Keep going", role: .cancel) {}
        }
        .alert("Note for this spot", isPresented: $askNote) {
            TextField("What's here?", text: $pinNote)
            Button("Drop pin") { hike.dropPin(kind: .note, note: pinNote); pinNote = "" }
            Button("Cancel", role: .cancel) { pinNote = "" }
        }
        .onAppear { hike.pinSink = { store.addPin($0) }; hike.setLiveReadings(scenePhase == .active) }
        .onDisappear { hike.setLiveReadings(false) }
        .onChange(of: scenePhase) { _, p in hike.setLiveReadings(p == .active) }
        .onReceive(paceTick) { _ in if scenePhase == .active { shownPace = hike.meter.pace(now: Date()) } }
    }

    /// Top right of the map: speed like a car's speedometer (every second, about 3 s averaged) and pace
    /// (every 5 s, about 20 s averaged). Refreshes only while the map is on screen; a dash when you've stopped.
    private var liveSpeedReadout: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let v = hike.meter.speed(now: ctx.date)
            VStack(alignment: .trailing, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(SpeedMeter.mphText(v)).font(.system(size: 22, weight: .bold)).monospacedDigit()
                    Text("mph").font(.caption2.weight(.semibold))
                }
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(SpeedMeter.paceText(shownPace)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    Text("/mi").font(.caption2)
                }
                .foregroundStyle(.secondary)
                ElevationLine(now: ctx.date)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("liveSpeed")
            .accessibilityLabel("Speed \(SpeedMeter.mphText(v)) mph, pace \(SpeedMeter.paceText(shownPace)) per mile")
            .accessibilityValue(hike.liveReadingsOn ? "readings every second" : "readings every 3 m")
        }
    }

    private func roundIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium)).foregroundStyle(Color.primary)
            .frame(width: 48, height: 48)
            .background(Color(.systemBackground), in: Circle())
            .shadow(color: .black.opacity(0.18), radius: 3)
    }

    /// Bottom-left compass: shows north; tap to lock the map north-up, tap again to turn with the phone.
    private var compassButton: some View {
        Button { northLock.toggle() } label: {
            VStack(spacing: 0) {
                Image(systemName: "arrowtriangle.up.fill").font(.system(size: 10)).foregroundStyle(Color.red)
                Text("N").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.primary)
            }
            .frame(width: 48, height: 48)
            .background(northLock ? Color.brand.opacity(0.25) : Color(.systemBackground), in: Circle())
            .overlay(Circle().stroke(northLock ? Color.brand : Color.clear, lineWidth: 2))
            .shadow(color: .black.opacity(0.18), radius: 3)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("compassLock")
        .accessibilityLabel(northLock ? "North up, locked. Tap to turn with the phone" : "Map turns with the phone. Tap to lock north up")
    }

    /// The part of the route on tribal or closed land, and whose land (PAD-US).
    private var landWarning: String? {
        guard let t = hike.trail, let c = LandCheck.crossings(t.coords, store.landAreas).first else { return nil }
        return LandCheck.words(c, total: t.lengthM)
    }
    /// A route made from an AllTrails page that isn't a strict match: she may be walking our guess, so it says so.
    private var unverifiedRoute: String? {
        guard let t = hike.trail, t.source == "alltrails" || store.matchNote(t) != nil else { return nil }
        let note = store.matchNote(t) ?? ""
        if note.hasPrefix("Matched") || note.hasPrefix("Your route") || t.subtitle == "Route from a GPX file" { return nil }
        return t.subtitle == "Probable route" ? "Probable route, not verified: check signs and the ground"
            : t.subtitle == "Built to match" ? "Built to match, not verified: check signs and the ground"
            : "Route not verified against AllTrails: check signs and the ground"
    }
    private func unverifiedBadge(_ text: String) -> some View {
        Label(text, systemImage: "questionmark.circle")
            .font(.caption.weight(.semibold)).foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.orange, in: Capsule())
            .accessibilityIdentifier("unverifiedRoute")
    }

    @State private var showOffMenu = false
    private var offTrailBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hike.engine?.wrongTrail.map { "Wrong turn: you're on \($0)" } ?? "Off trail").font(.headline)
                    Text(backLine).font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)   // the whole way back, never cut short
                        .accessibilityIdentifier("rerouteBack")
                    TimelineView(.periodic(from: .now, by: 10)) { _ in
                        if let note = signalNote { Text(note).font(.caption.weight(.semibold)) }
                    }
                }
                Spacer(minLength: 4)
                Menu {
                    Button("This detour only") { hike.muteDetour() }
                    Button("Turn off alerts", role: .destructive) { hike.setOffRouteAlerts(on: false) }
                } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 36, height: 36).background(.white.opacity(0.2), in: Circle())
                }
                .accessibilityIdentifier("offTrailClose")
                .accessibilityLabel("Dismiss off-trail alert")
            }
            if let n = hike.reroute?.newWay {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("New way to the finish: \(Units.miles(n.meters)), \(Units.feet(n.gainM)) climb").font(.subheadline.weight(.semibold))
                        Text(newWayDetail(n)).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button { hike.takeNewWay() } label: {
                        Text("Take it").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.white, in: Capsule()).foregroundStyle(Color.red)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("takeNewWay")
                }
                .padding(10)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("newWayOffer")
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(Color.red, in: RoundedRectangle(cornerRadius: 16))
        .shadow(radius: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offRouteBanner")
    }

    /// "Back along Middle Trail, 400 ft, to rejoin the route." or the straight line, said as one.
    private var backLine: String {
        guard let a = hike.reroute else {
            return "\(Units.feet(hike.engine?.distanceFromTrail ?? 0)) from \(hike.trail?.name ?? "the trail")"
        }
        switch a.back {
        case .trails(_, let m, let names):
            var t = "Back along \(names.isEmpty ? "the path" : names.joined(separator: " then ")), \(Units.shortDistance(m)), to rejoin the route (orange dots)."
            if a.straightM < 100, m > 3 * a.straightM + 150 { t += " It's \(Units.shortDistance(a.straightM)) away in a straight line." }
            return t
        case .straight(_, let m, let b):
            return "No mapped trail here. The route is \(Units.shortDistance(m)) \(Reroute.compass(b)), in a straight line: check the ground before you cross."
        }
    }

    private func newWayDetail(_ n: RerouteAdvice.NewWay) -> String {
        var parts: [String] = []
        if !n.names.isEmpty { parts.append("Via \(n.names.joined(separator: ", "))") }
        if n.savesM >= 50 { parts.append("\(Units.miles(n.savesM)) shorter") }
        if n.savesClimbM >= 15 { parts.append("\(Units.feet(n.savesClimbM)) less climb") }
        if n.skipsM >= 100 { parts.append("leaves out \(Units.miles(n.skipsM)) of the plan") }
        return parts.joined(separator: " · ") + ". Purple dashes on the map."
    }

    /// No good fix for a while: the advice is from where she last had one.
    private var signalNote: String? {
        guard let t = hike.lastGoodFix else { return nil }
        let s = Date().timeIntervalSince(t)
        guard s >= 30 else { return nil }
        let m = Int(s / 60)
        return m < 1 ? "No GPS for \(Int(s)) s: this is from where you last had it." : "No GPS for \(m) min: this is from where you last had it."
    }

    private func sunsetBanner(_ text: String) -> some View {
        Label(text, systemImage: "sunset.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.black)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityIdentifier("sunsetBanner")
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
            .offset(y: sheetDrag)
            // the sheet follows the finger, then settles open or closed
            .gesture(DragGesture(minimumDistance: 10)
                .onChanged { v in sheetDrag = expanded ? max(0, v.translation.height) : min(0, v.translation.height) * 0.4 }
                .onEnded { v in
                    withAnimation(.snappy) {
                        if v.translation.height > 40 { expanded = false } else if v.translation.height < -30 { expanded = true }
                        sheetDrag = 0
                    }
                })
            .accessibilityIdentifier("statsSheet")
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

    /// Remaining comes from where you are on the route, not from distance walked, so joining a trail
    /// partway still gives the right figure. Before you reach the route it counts from the trail start.
    private var remainingTitle: String {
        guard let e = hike.engine else { return "Remaining" }
        switch e.status {
        case .notStarted: return "Remaining from start"
        case .offRoute: return "Remaining (off trail)"
        case .onRoute: return hike.canFlip ? "Left to the trailhead" : "Remaining"
        }
    }

    /// A loop walked the other way round: one tap turns the route, turns and Remaining around.
    private var againstBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath").font(.headline).foregroundStyle(Color.brand)
            Text("You're walking this loop the other way.").font(.subheadline)
            Spacer(minLength: 4)
            Button { hike.flipDirection() } label: {
                Text("Flip").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 34)
                    .foregroundStyle(.white).background(Color.brand, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("flipAgainstButton")
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
    }

    private var fullStats: some View {
        VStack(spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 14) {
                GridRow {
                    BigStat(title: "Time", value: Units.clock(seconds: hike.elapsed), unit: "")
                    BigStat(title: "Distance", value: String(format: "%.2f", hike.recorder.distance / Units.metersPerMile), unit: "mi")
                    BigStat(title: "Elev. gain", value: feetNumber(hike.gain), unit: "ft")
                }
                if let e = hike.engine {
                    GridRow {
                        Button { showTimeLeft.toggle() } label: {
                            if showTimeLeft {
                                BigStat(title: "Time left", value: hike.timeLeft.map { Units.clock(seconds: $0) } ?? "After 1 min", unit: "")
                            } else {
                                BigStat(title: remainingTitle, value: String(format: "%.2f", e.distanceLeft / Units.metersPerMile), unit: "mi")
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("remainingToggle")
                        BigStat(title: "Pace", value: SpeedMeter.paceText(shownPace), unit: shownPace.map { SpeedMeter.isStopped($0) ? "" : "/mi" } ?? "")
                        BigStat(title: "Speed", value: SpeedMeter.mphText(hike.meter.speed(now: Date())), unit: "mph")
                    }
                    GridRow {
                        BigStat(title: "Elev. loss", value: feetNumber(hike.loss), unit: "ft")
                        BigStat(title: "Elevation", value: currentElevation, unit: "")
                        BigStat(title: "Climb left", value: feetNumber(e.climbLeft.gain), unit: "ft")
                    }
                } else {
                    // no trail picked: nothing that needs a route
                    GridRow {
                        BigStat(title: "Pace", value: SpeedMeter.paceText(shownPace), unit: shownPace.map { SpeedMeter.isStopped($0) ? "" : "/mi" } ?? "")
                        BigStat(title: "Speed", value: SpeedMeter.mphText(hike.meter.speed(now: Date())), unit: "mph")
                        BigStat(title: "Elev. loss", value: feetNumber(hike.loss), unit: "ft")
                    }
                    GridRow {
                        BigStat(title: "Elevation", value: currentElevation, unit: "")
                    }
                }
            }
            .accessibilityIdentifier("navStats")
            if let e = hike.engine, !e.fullProfile.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    NavElevationChart(profile: e.fullProfile, marker: e.along, scrub: navScrub, onScrub: { navScrub = $0 }).frame(height: 110)
                        .accessibilityIdentifier("navElevationChart")
                    if let d = navScrub, let el = ProfileMath.elevation(e.fullProfile, at: d) {
                        let g = ProfileMath.grade(e.fullProfile, at: d) * 100
                        Text("\(Units.miles(d)) · \(Units.feet(el)) · \(String(format: "%+.0f", g))% grade · shown on the map")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if hike.engine == nil, hike.walkedProfile.count > 1 {
                VStack(alignment: .leading, spacing: 2) {
                    NavElevationChart(profile: hike.walkedProfile, marker: hike.walkedProfile.last?.distance).frame(height: 110)
                        .accessibilityIdentifier("navElevationChart")
                    Text("Elevation you've walked so far").font(.caption).foregroundStyle(.secondary)
                }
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


/// The trail card opened from the route box on Navigate: the trail's page, with a button for driving
/// directions to its trailhead in Apple Maps. Works for published trails, loops, suggested routes and
/// routes from Directions, which have no saved page. Closing it leaves the route loaded on Navigate.
struct NavigateTrailCard: View {
    @EnvironmentObject var store: DataStore
    @Environment(\.dismiss) private var dismiss
    let trail: Trail

    /// The mapped trailhead at the start, if there is one within 300 m.
    private var trailhead: Place? {
        store.places.filter { $0.kind == "trailhead" }
            .map { ($0, Geo.distance($0.coord, trail.start)) }
            .filter { $0.1 < 300 }
            .min { $0.1 < $1.1 }?.0
    }

    var body: some View {
        NavigationStack {
            TrailDetailView(trail: trail)
                .navigationDestination(for: String.self) { id in
                    if let t = store.trail(id) { TrailDetailView(trail: t) }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                }
                .safeAreaInset(edge: .bottom) { driveBar }
        }
    }

    @ViewBuilder private var driveBar: some View {
        let th = trailhead
        VStack(spacing: 4) {
            if th?.drivable == false {
                if let pk = NearestParking.pick(for: th!.coord, places: store.places, trails: store.trails, builder: store.routeBuilder(at: th!.coord)) {
                    Button { openDrive(to: pk.coord) } label: {
                        Label("Directions to nearest parking", systemImage: "car.fill").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(Color.brand).controlSize(.large)
                    .accessibilityIdentifier("directionsToParking")
                    Text("\(th!.name) has no car park. Drives to \(pk.name). " + NearestParking.walkLine(pk, to: th!.name))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No road or car park is mapped at \(th?.name ?? "the start").").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Button { openDrive(to: th?.driveTo ?? th?.coord ?? trail.start) } label: {
                    Label("Directions to trailhead", systemImage: "car.fill").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(Color.brand).controlSize(.large)
                .accessibilityIdentifier("directionsToTrailhead")
                if let n = th?.name { Text("Opens Apple Maps from your location to \(n).").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }

    private func openDrive(to p: LonLat) {
        let lat = String(format: "%.6f", p.lat), lon = String(format: "%.6f", p.lon)
        if let u = URL(string: "https://maps.apple.com/?daddr=\(lat),\(lon)&dirflg=d") { UIApplication.shared.open(u) }
    }
}
