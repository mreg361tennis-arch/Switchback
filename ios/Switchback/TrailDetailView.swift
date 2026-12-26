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
    @State private var fullMap = false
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

    @State private var showAllText = false
    @State private var ratingTick = 0
    @State private var jumpToReviews = 0

    var body: some View {
        let trail = flipped ? self.trail.reversed() : self.trail
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PhotoHero(extras: extras, trail: trail) { withAnimation { reader.scrollTo("trailMap", anchor: .top) } }
                        .overlay(alignment: .topTrailing) {
                            // save from the top of the page, the same saved state as the Save button below
                            let saved = store.savedIds.contains(self.trail.id)
                            Button { store.toggleSaved(self.trail) } label: {
                                Image(systemName: saved ? "heart.fill" : "heart")
                                    .font(.title3.weight(.semibold)).foregroundStyle(saved ? Color.red : Color.white)
                                    .frame(width: 44, height: 44)
                                    .background(.black.opacity(0.35), in: Circle())
                            }
                            .padding(12)
                            .accessibilityLabel(saved ? "Saved. Tap to remove from Saved" : "Save this trail")
                            .accessibilityIdentifier("heroSaveHeart")
                        }
                    VStack(alignment: .leading, spacing: 16) {
                        Group {
                            header(trail)
                            AllTrailsCardNote(trail: self.trail)
                            statRow(trail)
                            description(trail)
                            details(trail)
                        }
                        Group {
                            if trail.noRoute != true {
                                mapSection(trail).id("trailMap")
                                actions(trail)
                            }
                        }
                        Group {
                            RecommendedRow(trail: trail)
                            WeatherSection(extras: extras)
                            goodToKnow(trail)
                            beforeYouGo(trail)
                            LandmarksSection(trail: trail)
                            GettingThereSection(trail: trail)
                            ParkAlertsSection(extras: extras, park: trail.parkId.flatMap { store.park($0) })
                            BusynessSection(trail: trail, extras: extras)
                            AboutSection(extras: extras)
                            nearby(trail)
                            SomethingWrongButton(trail: trail)
                        }
                        Group {
                            if !trail.isCustom && (!trail.isCombo || AllTrailsMatch.isPinned(trail)) {   // a suggested route gets reviews only if AllTrails has that same hike
                                ReviewsSection(trail: trail, onRated: { ratingTick += 1 })
                            } else { loopReviews(trail) }
                            if trail.isCustom {
                                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete this route", systemImage: "trash") }
                            }
                            Text("Trail line from \(sourceName). Stats computed from USGS elevation data.")
                                .font(.caption).foregroundStyle(.secondary)
                            LookupLine(trail: trail)
                        }
                    }
                    .padding()
                }
            }
            .onChange(of: jumpToReviews) { _, _ in withAnimation { reader.scrollTo("reviews", anchor: .top) } }
        }
        .safeAreaInset(edge: .bottom) { bottomBar(trail) }
        .navigationTitle(trail.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let url = gpxURL {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Export GPX")
                }
                // a card opened from an AllTrails page: look the hike up again (to compare with the web check on or off)
                if let page = store.matchPage(trail), let u = URL(string: page.url) {
                    Menu {
                        Button { app.lookUpAgainURL = u; app.tab = .alltrails } label: {
                            Label("Look up again", systemImage: "arrow.triangle.2.circlepath")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More")
                    .accessibilityIdentifier("trailMenu")
                }
            }
        }
        .task { gpxURL = writeGPX(); store.viewed(self.trail) }
        .task { await extras.refresh(park: self.trail.parkId.flatMap { store.park($0) }, parts: store.parts(of: self.trail)) }
        .fullScreenCover(isPresented: $extending) { RouteEditorView(mode: .extend(trail)).environmentObject(store) }
        .fullScreenCover(isPresented: $directions) {
            DirectionsView(to: Place(name: "Start of \(trail.name)", kind: "trailhead", coord: trail.start), alternatives: false)
                .environmentObject(store).environmentObject(app)
        }
        .confirmationDialog("Delete \(self.trail.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { store.deleteRoute(self.trail); dismiss() }
        }
    }

    // name, then rating, difficulty and park in one row, then where it is
    @ViewBuilder private func header(_ trail: Trail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(trail.name).font(.title.bold()).accessibilityIdentifier("trailTitle")
                KindBadge(trail: trail)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    let _ = ratingTick
                    if let r = savedRating {
                        // the stars jump to the review summary further down
                        Button { jumpToReviews += 1 } label: {
                            chip { Label(String(format: "%.1f", r.rating), systemImage: "star.fill").labelStyle(.titleAndIcon) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Rated \(String(format: "%.1f", r.rating)) on \(r.source). Show reviews")
                        .accessibilityIdentifier("ratingChip")
                    }
                    chip { HStack(spacing: 5) { Circle().fill(trail.difficulty.color).frame(width: 9, height: 9); Text(trail.difficulty.label) } }
                    if let pid = trail.parkId, let park = store.park(pid) {
                        NavigationLink(value: pid) { chip { Text(park.name).lineLimit(1) } }.buttonStyle(.plain)
                    }
                }
            }
            if !trail.place.isEmpty && trail.parkId == nil {
                Text(trail.placeRepeatsCity ? trail.placeLine : trail.place).font(.subheadline).foregroundStyle(.secondary)
            }
            if !trail.cityState.isEmpty && !trail.placeRepeatsCity { Text(trail.cityState).font(.subheadline).foregroundStyle(.secondary) }
            if !trail.scenicLine.isEmpty {
                Label(trail.scenicLine, systemImage: "sparkles").font(.subheadline).foregroundStyle(Color.brand)
                    .accessibilityIdentifier("scenicReasons")
            }
            if let n = trail.endNote {
                Label(n, systemImage: "arrow.up.to.line").font(.subheadline).foregroundStyle(.orange)
            }
            if let side = trail.sideLine {
                Label(side, systemImage: "arrow.turn.up.right").font(.subheadline).foregroundStyle(.secondary)
            }
            if let w = trail.wetCrossing {
                Label(w, systemImage: "drop.triangle").font(.subheadline).foregroundStyle(.orange)
                    .accessibilityIdentifier("wetCrossing")
            }
        }
    }

    private func chip<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().font(.subheadline.weight(.medium))
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Color(.secondarySystemBackground), in: Capsule())
    }

    /// The rating only ever comes from a review page read on this phone (never from a model's guess).
    private var savedRating: (rating: Double, source: String)? {
        for src in [ReviewSource.alltrails] {
            if let s = SummaryStore.load(trail, src.rawValue), let r = s.rating { return (r, src.rawValue) }
        }
        return nil
    }

    private func statRow(_ trail: Trail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                stat(Units.miles(trail.lengthM), trail.isPointToPoint ? "One way" : trail.routeType == .outAndBack ? "Round trip" : "Length")
                Divider().frame(height: 36)
                stat(Units.feet(trail.gainM), "Elev. gain")
                Divider().frame(height: 36)
                stat(Units.shortDuration(minutes: trail.minutes), "Est. time")
                Divider().frame(height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Image(systemName: trail.routeType == .loop ? "arrow.triangle.capsulepath" : "arrow.left.and.right").font(.headline)
                    Text(trail.routeLabel).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10)
                .accessibilityElement(children: .combine).accessibilityIdentifier("stat-Route type")
            }
            .accessibilityIdentifier("trailStats")
            Text("High point \(Units.feet(trail.maxEleM)) · Start \(Units.feet(trail.startEleM))\(trail.routeType == .outAndBack ? " · \(Units.miles(trail.oneWayM)) each way" : "")")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func stat(_ value: String, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, title == "Length" ? 0 : 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("stat-\(title)")
    }

    private func description(_ trail: Trail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(TrailDescription.make(trail)).font(.body)
                .lineLimit(showAllText ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("trailDescription")
            Button(showAllText ? "Show less" : "Show more") { withAnimation { showAllText.toggle() } }
                .font(.subheadline.weight(.semibold))
            Text("Difficulty, time and gain are estimates from map data.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func details(_ trail: Trail) -> some View {
        if let c = trail.combo {
            VStack(alignment: .leading, spacing: 3) {
                Text("Made from " + c.parts.joined(separator: ", ")).font(.subheadline)
                if c.stemM > 30 {
                    Text("Includes \(Units.miles(c.stemM)) each way between the start and the loop.").font(.caption).foregroundStyle(.secondary)
                }
                if let o = c.otherStarts, !o.isEmpty {
                    Text("The same loop from other starts: " + o.joined(separator: "; ") + ".").font(.caption).foregroundStyle(.secondary)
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
    }

    private func mapSection(_ trail: Trail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Map and elevation").font(.headline)
            // one finger scrolls the page here; two fingers move the map; a tap opens it full screen
            TrailMap(mode: .detail, focus: trail, showsUser: true, cameraBounds: trail.bbox,
                     pins: store.pins, landmarks: trail.landmarks ?? [], marker: scrub.map { Polyline(trail.coords).point(at: $0) }, buildings3D: buildings3D,
                     twoFingerPan: true, onTapMap: { fullMap = true })
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(alignment: .bottomLeading) {
                    Label("Tap for full map", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.regularMaterial, in: Capsule()).padding(8)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("trailPageMap")
                .fullScreenCover(isPresented: $fullMap) { FullTrailMap(trail: trail).environmentObject(store) }
            VStack(alignment: .leading, spacing: 6) {
                NavElevationChart(profile: trail.profile, scrub: scrub, onScrub: { scrub = $0 }).frame(height: 160)
                    .accessibilityIdentifier("trailElevationChart")
                ClimbLegend(profile: trail.profile)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trailChartBlock")
            Group {
                if let d = scrub, let e = ProfileMath.elevation(trail.profile, at: d) {
                    let g = ProfileMath.grade(trail.profile, at: d) * 100
                    Text("\(Units.miles(d)) · \(Units.feet(e)) · \(String(format: "%+.0f", g))% grade")
                } else {
                    Text("Drag sideways along the chart, or tap it, to see a spot on the map.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("scrubReadout")
            if let w = trail.eachWayText { Text("Shown one way, \(w). Climb and time above are for the round trip.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func actions(_ trail: Trail) -> some View {
        GPXActions(trail: self.trail)
        Button { directions = true } label: {
            Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("trailDirectionsButton")
        if let b = store.routeBuilder(at: trail.start), !b.pieces(for: trail).isEmpty {
            Button { extending = true } label: {
                Label("Extend this hike", systemImage: "point.topleft.down.to.point.bottomright.curvepath").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("extendHikeButton")
        }
        if let link = officialLink {
            Link(destination: link) { Label("Official page", systemImage: "safari") }
        }
    }

    /// Fees, passes, permits and park entries from official sources, each with its date; no data says so.
    @ViewBuilder private func beforeYouGo(_ trail: Trail) -> some View {
        let lines = BeforeYouGo.lines(trail, fees: store.feeSites, parks: store.parks, land: store.landAreas)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Before you go").font(.headline)
                ForEach(lines, id: \.self) { l in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.title).font(.subheadline.weight(.semibold))
                        Text(l.detail).font(.caption).foregroundStyle(.secondary)
                        if let s = l.link, let u = URL(string: s) { Link("Official page", destination: u).font(.caption) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("beforeYouGo")
        }
    }

    /// A loop we joined together has no review page of its own, so no single rating is shown for it.
    /// Each part trail's rating is listed by name, only where it was read from that trail's own page.
    @ViewBuilder private func goodToKnow(_ trail: Trail) -> some View {
        let rows = trail.goodToKnow
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Good to know").font(.headline)
                ForEach(rows, id: \.0) { r in
                    HStack { Text(r.0).foregroundStyle(.secondary); Spacer(); Text(r.1) }.font(.subheadline)
                }
                Text("From OpenStreetMap; only what's recorded there.").font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("goodToKnow")
        }
    }

    /// Other hikes starting nearby, nearest first, leaving out loops and routes that repeat this trail.
    @ViewBuilder private func nearby(_ trail: Trail) -> some View {
        let list = store.trails
            .filter { $0.id != trail.id && !$0.isCustom && !($0.combo?.parts.contains(trail.name) ?? false) && $0.name != trail.name }
            .map { ($0, Geo.distance($0.start, trail.start)) }
            .filter { $0.1 < 8_000 }
            .sorted { $0.1 < $1.1 }
            .prefix(5)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Nearby trails").font(.headline)
                ForEach(Array(list), id: \.0.id) { t, d in
                    NavigationLink(value: t.id) {
                        HStack(alignment: .top) {
                            TrailRow(trail: t, saved: store.isSaved(t))
                            Text(Units.miles(d) + " away").font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityIdentifier("nearbyTrails")
        }
    }

    /// Loops, routes she drew and suggested routes have no AllTrails page: only her own reviews.
    @ViewBuilder private func loopReviews(_ trail: Trail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reviews").font(.headline)
            MyReviewsView(trail: trail)
        }
        .accessibilityIdentifier("loopReviews")
    }

    private struct PartRating { var rating: Double; var source: String; var read: Date }

    private func partRating(_ p: Trail) -> PartRating? {
        for src in [ReviewSource.alltrails] {
            if let s = SummaryStore.load(p, src.rawValue), let r = s.rating { return PartRating(rating: r, source: src.rawValue, read: s.read) }
        }
        return nil
    }

    /// Start, download and Save stay at the bottom of the screen while the page scrolls.
    private func bottomBar(_ trail: Trail) -> some View {
        HStack(spacing: 10) {
            Button {
                app.pendingNavigationTrail = trail
                app.tab = .navigate
            } label: {
                Label("Start", systemImage: "figure.hiking").font(.headline).frame(maxWidth: .infinity).frame(height: 50)
                    .background(Color.brand, in: Capsule()).foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("navigateButton")
            DownloadButton(kind: .trail, id: trail.id, estimate: trail.downloadBytes, bbox: trail.bbox, compact: true) {
                offline.download(.trail(trail), layers: $0)
            }
            .accessibilityIdentifier("downloadTrailButton")
            Button { store.toggleSaved(self.trail) } label: {
                Label(store.isSaved(self.trail) ? "Saved" : "Save", systemImage: store.isSaved(self.trail) ? "heart.fill" : "heart")
                    .font(.headline).frame(maxWidth: .infinity).frame(height: 50)
                    .background(Color(.secondarySystemBackground), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("saveTrailButton")
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
        .background(.bar)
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

    /// The park's box grown by 2 miles each way, split into downloads the phone can take (nil: too many parts).
    private var plan: [[Double]]? {
        guard park.bbox.count == 4 else { return nil }
        let sw = Geo.offset(LonLat(park.bbox[0], park.bbox[1]), east: -3219, north: -3219)
        let ne = Geo.offset(LonLat(park.bbox[2], park.bbox[3]), east: 3219, north: 3219)
        return TileMath.split(bbox: [sw.lon, sw.lat, ne.lon, ne.lat], zooms: 10...15, stats: store.tileStats,
                              maxTiles: Config.planTiles, maxBytes: Config.planBytes)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text([park.designation, park.manager ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                    let ts = store.trails(in: park)
                    Text("\(ts.count) trails, \(Units.miles(ts.reduce(0) { $0 + $1.lengthM })) in all · \(String(format: "%.0f", park.areaKm2 * 0.386102)) sq mi")
                        .font(.subheadline)
                    let by = Dictionary(grouping: ts, by: \.difficulty).mapValues(\.count)
                    Text(Difficulty.allCases.compactMap { d in by[d].map { "\($0) \(d.label.lowercased())" } }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("parkDifficulty")
                }
                TrailMap(mode: .explore, trails: store.trails(in: park), showsUser: false, cameraBounds: park.bbox)
                    .frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .accessibilityIdentifier("parkMap")
                // each control in its own row, so a tap on one doesn't trigger the others
                if let plan {
                    Text(plan.count == 1 ? "The park and 2 miles around it, in one download."
                         : "The park and 2 miles around it, in \(plan.count) parts.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(plan.enumerated()), id: \.offset) { i, b in
                        let name = plan.count == 1 ? park.name : "\(park.name), part \(i + 1) of \(plan.count)"
                        DownloadButton(kind: .area, id: OfflineManager.areaId(b),
                                       estimate: TileMath.estimate(bbox: b, zooms: 10...15, stats: store.tileStats).totalBytes, bbox: b) {
                            offline.download(.area(b), name: name, layers: $0)
                        }
                    }
                } else {
                    Text("This park is too large to download from here. On Explore, draw a box around the part you need.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let u = URL(string: park.website), u.scheme?.hasPrefix("http") == true {
                    Link("Official page", destination: u)
                    if park.websiteSource == "Wikidata" { Text("Link from Wikidata.").font(.caption2).foregroundStyle(.secondary) }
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

/// The trail page's map, full screen: normal one-finger panning, a button to fit the trail again, and Close.
struct FullTrailMap: View {
    @EnvironmentObject var store: DataStore
    @Environment(\.dismiss) private var dismiss
    let trail: Trail
    @State private var fitToken = 0
    @State private var locateToken = 0
    @AppStorage("layer3DBuildings") private var buildings3D = false
    @AppStorage("layerSatellite") private var satellite = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            TrailMap(mode: .detail, focus: trail, showsUser: true, locateToken: locateToken, cameraBounds: trail.bbox,
                     pins: store.pins, landmarks: trail.landmarks ?? [], buildings3D: buildings3D, satellite: satellite,
                     fitToken: fitToken)
                .ignoresSafeArea()
                .accessibilityIdentifier("fullTrailMap")
            VStack(spacing: 10) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                }
                .accessibilityLabel("Close map")
                Button { fitToken += 1 } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left").font(.headline).frame(width: 44, height: 44)
                        .background(.regularMaterial, in: Circle())
                }
                .accessibilityLabel("Fit the trail")
                .accessibilityIdentifier("fitTrail")
                Button { locateToken += 1 } label: {
                    Image(systemName: "location").font(.headline).frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                }
                .accessibilityLabel("Show my location")
                ElevationChip()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .padding(.trailing, 14).padding(.top, 8)
        }
    }
}


/// One small gray line at the bottom of a card made from an AllTrails page: what placed the hike and how long it
/// took; a tap shows whether the web agreed. Hidden with Settings › Hike look-up › Show lookup details.
struct LookupLine: View {
    let trail: Trail
    @AppStorage(LookupSettings.showDetails) private var show = true
    @State private var open = false
    var body: some View {
        if show, let l = LookupInfo.load(for: trail) {
            Button { open.toggle() } label: {
                Text(open ? l.detail : l.line).font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lookupLine")
        }
    }
}
