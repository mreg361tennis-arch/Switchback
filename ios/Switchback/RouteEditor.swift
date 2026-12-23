import CoreLocation
import MapLibre
import SwiftUI
import SwitchbackCore
import UIKit

/// Draw a route on the map (taps snap to trails and the route follows trails between them), or
/// extend a trail with connecting trails and a way back. Everything works offline.
struct RouteEditorView: View {
    enum Mode { case draw, extend(Trail) }
    @EnvironmentObject var store: DataStore
    @Environment(\.dismiss) private var dismiss
    var mode: Mode

    @State private var draft = RouteDraft()
    /// Each change pushes the route as it was, so Undo steps back exactly one change (a cut included).
    @State private var history: [RouteDraft] = []
    @State private var note: String?
    @State private var retraced = false
    @State private var headedBack = false
    @State private var naming = false
    @State private var name = ""
    @State private var saved = false
    @State private var started = false

    private var isDraw: Bool { if case .draw = mode { return true } else { return false } }
    /// Where the route is: the hike being extended, else where she is, else the map she last looked at.
    private var anchor: LonLat? {
        if case .extend(let t) = mode { return t.start }
        if let c = CLLocationManager().location?.coordinate { return LonLat(c.longitude, c.latitude) }
        return store.lastCenter
    }
    private var builder: RouteBuilder? { store.routeBuilder(at: anchor) }

    var body: some View {
        NavigationStack {
            Group {
                if let b = builder { editor(b) } else {
                    Text("Drawing routes needs the latest trail data. Connect to the internet once and open the app again.")
                        .multilineTextAlignment(.center).padding(30)
                }
            }
            .navigationTitle(isDraw ? "Draw a route" : "Extend this hike")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let b = builder { name = b.suggestedName(draft.pieces) }
                        naming = true
                    }
                    .disabled(draft.length < 50)
                    .accessibilityIdentifier("routeSaveButton")
                }
            }
            .alert("Name this route", isPresented: $naming) {
                TextField("Name", text: $name).accessibilityIdentifier("routeNameField")
                Button("Save") { save() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Suggested from the trails it uses. You can change it.") }
            .alert("Saved", isPresented: $saved) {
                Button("OK") { dismiss() }
            } message: { Text("\(name) is in Saved > My routes, with its own page. It works offline.") }
        }
    }

    @ViewBuilder private func editor(_ b: RouteBuilder) -> some View {
        let pieces = draft.pieces
        let preview = pieces.isEmpty ? nil : b.makeTrail(pieces, name: "", id: "preview")
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                DrawMap(route: preview?.coords ?? [], taps: draft.taps.map(\.point),
                        bounds: startBounds(b), onTap: { tap($0, b) })
                    .accessibilityIdentifier("drawMap")
                if let note {
                    Text(note).font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule()).padding(.top, 10)
                        .accessibilityIdentifier("routeNote")
                }
            }
            panel(b, preview)
                .frame(maxHeight: 330)
        }
        .onAppear { if !started { started = true; begin(b) } }
    }

    private func panel(_ b: RouteBuilder, _ preview: Trail?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let t = preview {
                    HStack(spacing: 10) {
                        DifficultyBadge(difficulty: t.difficulty)
                        Text(t.lengthText).accessibilityIdentifier("routeLength")
                        Text("·"); Text(Units.feet(t.gainM) + " gain")
                        Text("·"); Text("Est. " + Units.duration(minutes: t.minutes))
                    }
                    .font(.subheadline)
                    Text(b.namesInOrder(draft.pieces).map(shortName).joined(separator: " to "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    ElevationChart(profile: t.profile).frame(height: 90)
                } else if isDraw {
                    Text("Tap a trail to start. Each tap adds the trails between it and your last tap.")
                        .foregroundStyle(.secondary)
                }
                if retraced {
                    HStack {
                        Image(systemName: "arrow.uturn.backward").foregroundStyle(.orange)
                        Text("That goes back the way you came, so the stretch is walked down and back.").font(.callout)
                        Spacer()
                        Button("Undo") { undo() }.buttonStyle(.bordered)
                    }
                    .accessibilityIdentifier("uTurnPrompt")
                }
                HStack {
                    Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(history.isEmpty && draft.taps.count < (isDraw ? 1 : 2))
                        .accessibilityIdentifier("routeUndo")
                    Spacer()
                }
                .buttonStyle(.bordered)
                if !headedBack, let lastLeg = draft.legs.last, lastLeg.count > 1 {
                    let js = b.junctionsAlong(draft.pieces, from: draft.pieces.count - lastLeg.count)
                    if !js.isEmpty {
                        Text("Turn off earlier").font(.headline)
                        Text("Or tap a junction on the map.").font(.caption).foregroundStyle(.secondary)
                        ForEach(js) { j in
                            Button { cut(at: j, b) } label: {
                                HStack {
                                    Image(systemName: "arrow.turn.down.right")
                                    Text(j.names.map(shortName).joined(separator: ", ")).lineLimit(1)
                                    Spacer()
                                    Text(Units.miles(j.along) + " in").foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("junction-\(j.names.first ?? "")")
                        }
                    }
                }
                if !headedBack, let end = b.endNode(of: draft.pieces) {
                    let cons = b.connections(at: end, excluding: draft.pieces.last?.edge)
                    if !cons.isEmpty {
                        Text("Keep going on").font(.headline)
                        ForEach(cons) { c in
                            Button { add(b.extend(from: end, along: c.edge), b) } label: {
                                HStack {
                                    Image(systemName: "plus.circle")
                                    Text(c.name)
                                    Spacer()
                                    Text(Units.miles(c.length)).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("extend-\(c.name)")
                        }
                    }
                    let ways = b.waysBack(draft.pieces)
                    if !ways.isEmpty && draft.length > 50 {
                        Text("Head back").font(.headline).padding(.top, 4)
                        ForEach(ways) { w in
                            Button { add(w.pieces, b); headedBack = true } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack { Text(w.label); Spacer(); Text(Units.miles(w.length)).foregroundStyle(.secondary) }
                                    if !w.names.isEmpty {
                                        Text(w.names.map(shortName).joined(separator: " to ")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityIdentifier("wayBack-\(w.label)")
                        }
                    }
                } else if !headedBack && !draft.pieces.isEmpty {
                    Text("End a route at a junction or a trail's end to see the trails that join there.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .background(Color(.systemBackground))
    }

    private func shortName(_ s: String) -> String { s.replacingOccurrences(of: " Trail", with: "") }

    private func startBounds(_ b: RouteBuilder) -> [Double]? {
        if case .extend(let t) = mode { return t.bbox }
        if let a = anchor, let e = store.area(at: a) { return e.bbox }
        return store.regionInfos.first?.bbox
    }

    private func begin(_ b: RouteBuilder) {
        guard case .extend(let t) = mode else { return }
        let ps = b.pieces(for: t)
        guard let first = ps.first, let last = ps.last else { note = "This trail isn't joined to the trail network yet."; return }
        let c = b.coords(ps)
        draft.start(at: NetPoint(edge: first.edge, along: first.from, point: c.first ?? t.start))
        draft.append(ps, endingAt: NetPoint(edge: last.edge, along: last.to, point: c.last ?? t.start))
    }

    private func tap(_ p: LonLat, _ b: RouteBuilder) {
        guard !headedBack else { return }
        if !isDraw {
            // extending: a tap near a junction on the route ends the route there
            let near = b.junctionsAlong(draft.pieces).map { ($0, Geo.distance($0.point, p)) }.min { $0.1 < $1.1 }
            if let n = near, n.1 < 80 { cut(at: n.0, b) } else { show("Tap a junction on the route to turn off there.") }
            return
        }
        let before = draft
        let result = draft.add(p, using: b)
        if draft.taps.count != before.taps.count || draft.pieces.count != before.pieces.count { history.append(before) }
        switch result {
        case .started: show("Start set. Tap further along the trails.")
        case .added(let back): retraced = back; if !back { note = nil }
        case .ignoredWobble: show("Ignored a tiny move back along the same trail.")
        case .notNearTrail: show("Tap on or close to a trail.")
        case .noPath: show("Those trails don't connect.")
        }
    }

    private func add(_ ps: [RoutePiece], _ b: RouteBuilder) {
        guard let last = ps.last else { return }
        history.append(draft)
        let c = b.coords([last])
        if draft.taps.isEmpty, let first = ps.first {
            draft.start(at: NetPoint(edge: first.edge, along: first.from, point: b.coords([first]).first ?? LonLat(0, 0)))
        }
        draft.append(ps, endingAt: NetPoint(edge: last.edge, along: last.to, point: c.last ?? LonLat(0, 0)))
        retraced = false
        note = nil
    }

    private func cut(at j: RouteJunction, _ b: RouteBuilder) {
        guard let pt = b.nodePoint(j.node) else { return }
        history.append(draft)
        draft.cut(keeping: j.pieceCount, endingAt: NetPoint(edge: pt.edge, along: pt.along, point: j.point))
        retraced = false
        show("Route ends at the junction with \(j.names.map(shortName).joined(separator: ", ")). Pick a trail to keep going.")
    }

    private func undo() {
        if let prev = history.popLast() { draft = prev } else { draft.undo() }
        headedBack = false
        retraced = false
        note = nil
    }

    private func show(_ s: String) {
        note = s
        Task { try? await Task.sleep(nanoseconds: 2_500_000_000); if note == s { note = nil } }
    }

    private func save() {
        guard let b = builder else { return }
        let suggested = b.suggestedName(draft.pieces)
        let final = name.trimmingCharacters(in: .whitespaces).isEmpty ? suggested : name.trimmingCharacters(in: .whitespaces)
        let id = "custom-" + UUID().uuidString.prefix(8).lowercased()
        guard let t = b.makeTrail(draft.pieces, name: final, id: id) else { return }
        store.saveRoute(t)
        name = final
        saved = true
    }
}

/// A map for drawing: shows the route with direction arrows and the tapped points, reports taps.
struct DrawMap: UIViewRepresentable {
    var route: [LonLat]
    var taps: [LonLat]
    var bounds: [Double]?
    /// Directions: the destination, drawn as a named pin (the start is the small dot in `taps`).
    var endPin: LonLat? = nil
    var endName: String? = nil
    /// Directions: the trails around, drawn thin under the route so the map shows where they go.
    var trailLines: [[LonLat]] = []
    var onTap: (LonLat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: Config.styleURL)
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        map.showsUserLocation = true
        map.showsScale = true
        map.scaleBarPosition = .topLeft
        map.maximumZoomLevel = 17
        map.setCenter(CLLocationCoordinate2D(latitude: 34.87, longitude: -111.76), zoomLevel: 11, animated: false)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        for g in map.gestureRecognizers ?? [] where g is UITapGestureRecognizer { tap.require(toFail: g) }
        map.addGestureRecognizer(tap)
        context.coordinator.map = map
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.refresh()
        context.coordinator.fitIfNeeded()
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: DrawMap
        weak var map: MLNMapView?
        private var loaded = false
        private var fittedKey = ""
        private var shownLines = ""
        private var shownKey = ""
        private var shownTaps = ""
        private var shownEnd = ""

        init(_ p: DrawMap) { parent = p }

        /// Fits the map to `bounds` whenever they change (a route picked, her location found), not only once.
        func fitIfNeeded() {
            guard let map, map.bounds.width > 0, let b = parent.bounds, b.count == 4 else { return }
            let key = b.map { String(format: "%.5f", $0) }.joined(separator: ",")
            guard key != fittedKey else { return }
            let first = fittedKey.isEmpty
            fittedKey = key
            let bounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: b[1], longitude: b[0]),
                                             ne: CLLocationCoordinate2D(latitude: b[3], longitude: b[2]))
            map.setVisibleCoordinateBounds(bounds, edgePadding: UIEdgeInsets(top: 40, left: 30, bottom: 40, right: 30), animated: !first)
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            let trails = MLNShapeSource(identifier: "draw-trails", shape: nil, options: nil)
            style.addSource(trails)
            let tl = MLNLineStyleLayer(identifier: "draw-trails-line", source: trails)
            tl.lineColor = NSExpression(forConstantValue: MapColors.trail)
            tl.lineWidth = NSExpression(forConstantValue: 2.5)
            tl.lineOpacity = NSExpression(forConstantValue: 0.8)
            style.addLayer(tl)
            let route = MLNShapeSource(identifier: "draw-route", shape: nil, options: nil)
            style.addSource(route)
            let casing = MLNLineStyleLayer(identifier: "draw-route-casing", source: route)
            casing.lineColor = NSExpression(forConstantValue: UIColor.white)
            casing.lineWidth = NSExpression(forConstantValue: 8)
            casing.lineCap = NSExpression(forConstantValue: "round"); casing.lineJoin = NSExpression(forConstantValue: "round")
            style.addLayer(casing)
            let line = MLNLineStyleLayer(identifier: "draw-route-line", source: route)
            line.lineColor = NSExpression(forConstantValue: MapColors.walked)
            line.lineWidth = NSExpression(forConstantValue: 5)
            line.lineCap = NSExpression(forConstantValue: "round"); line.lineJoin = NSExpression(forConstantValue: "round")
            style.addLayer(line)
            style.setImage(arrowImage(), forName: "draw-arrow")
            let arrows = MLNSymbolStyleLayer(identifier: "draw-route-arrows", source: route)
            arrows.symbolPlacement = NSExpression(forConstantValue: "line")
            arrows.symbolSpacing = NSExpression(forConstantValue: 60)
            arrows.iconImageName = NSExpression(forConstantValue: "draw-arrow")
            arrows.iconAllowsOverlap = NSExpression(forConstantValue: true)
            arrows.iconRotationAlignment = NSExpression(forConstantValue: "map")
            style.addLayer(arrows)
            let pts = MLNShapeSource(identifier: "draw-taps", shape: nil, options: nil)
            style.addSource(pts)
            let dots = MLNCircleStyleLayer(identifier: "draw-taps-dots", source: pts)
            dots.circleColor = NSExpression(forConstantValue: UIColor.white)
            dots.circleRadius = NSExpression(forConstantValue: 6)
            dots.circleStrokeColor = NSExpression(forConstantValue: MapColors.walked)
            dots.circleStrokeWidth = NSExpression(forConstantValue: 3)
            style.addLayer(dots)
            let end = MLNShapeSource(identifier: "draw-end", shape: nil, options: nil)
            style.addSource(end)
            style.setImage(pinImage(), forName: "draw-pin")
            let pin = MLNSymbolStyleLayer(identifier: "draw-end-pin", source: end)
            pin.iconImageName = NSExpression(forConstantValue: "draw-pin")
            pin.iconAnchor = NSExpression(forConstantValue: "bottom")
            pin.iconAllowsOverlap = NSExpression(forConstantValue: true)
            pin.text = NSExpression(forKeyPath: "name")
            pin.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
            pin.textFontSize = NSExpression(forConstantValue: 12)
            pin.textAnchor = NSExpression(forConstantValue: "top")
            pin.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 0.3)))
            pin.textHaloColor = NSExpression(forConstantValue: UIColor.white)
            pin.textHaloWidth = NSExpression(forConstantValue: 1.5)
            pin.textOptional = NSExpression(forConstantValue: true)
            style.addLayer(pin)
            loaded = true
            shownKey = ""; shownTaps = ""; shownEnd = ""; shownLines = ""
            refresh()
            fitIfNeeded()
        }

        func refresh() {
            guard loaded, let style = map?.style else { return }
            let linesKey = "\(parent.trailLines.count)-\(parent.trailLines.first?.first?.lon ?? 0)-\(parent.trailLines.last?.last?.lat ?? 0)"
            if linesKey != shownLines, let src = style.source(withIdentifier: "draw-trails") as? MLNShapeSource {
                shownLines = linesKey
                let feats: [MLNShape & MLNFeature] = parent.trailLines.filter { $0.count > 1 }.map { (l: [LonLat]) -> MLNShape & MLNFeature in
                    var c = l.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    return MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                }
                src.shape = feats.isEmpty ? nil : MLNShapeCollectionFeature(shapes: feats)
            }
            let key = "\(parent.route.count)-\(parent.route.last?.lon ?? 0)-\(parent.route.last?.lat ?? 0)"
            if key != shownKey, let src = style.source(withIdentifier: "draw-route") as? MLNShapeSource {
                shownKey = key
                if parent.route.count > 1 {
                    var c = parent.route.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    src.shape = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                } else { src.shape = nil }
            }
            // keyed on where the dots are, not how many, so a changed start moves its dot
            let tapsKey = parent.taps.map { "\($0.lon),\($0.lat)" }.joined(separator: ";")
            let endKey = parent.endPin.map { "\($0.lon),\($0.lat),\(parent.endName ?? "")" } ?? ""
            if endKey != shownEnd, let src = style.source(withIdentifier: "draw-end") as? MLNShapeSource {
                shownEnd = endKey
                src.shape = parent.endPin.map { e -> MLNPointFeature in
                    let p = MLNPointFeature()
                    p.coordinate = CLLocationCoordinate2D(latitude: e.lat, longitude: e.lon)
                    p.attributes = ["name": parent.endName ?? ""]
                    return p
                }
            }
            if tapsKey != shownTaps, let src = style.source(withIdentifier: "draw-taps") as? MLNShapeSource {
                shownTaps = tapsKey
                let feats: [MLNShape & MLNFeature] = parent.taps.map { t in
                    let p = MLNPointFeature()
                    p.coordinate = CLLocationCoordinate2D(latitude: t.lat, longitude: t.lon)
                    return p
                }
                src.shape = feats.isEmpty ? nil : MLNShapeCollectionFeature(shapes: feats)
            }
        }

        private func pinImage() -> UIImage {
            let cfg = UIImage.SymbolConfiguration(pointSize: 30, weight: .bold)
            return UIImage(systemName: "mappin.circle.fill", withConfiguration: cfg)?
                .withTintColor(.systemRed, renderingMode: .alwaysOriginal) ?? UIImage()
        }

        private func arrowImage() -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { _ in
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 4, y: 3)); p.addLine(to: CGPoint(x: 10, y: 7)); p.addLine(to: CGPoint(x: 4, y: 11))
                p.lineWidth = 2.6; p.lineCapStyle = .round; p.lineJoinStyle = .round
                UIColor.white.setStroke(); p.stroke()
            }
        }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let map else { return }
            let c = map.convert(g.location(in: map), toCoordinateFrom: map)
            parent.onTap(LonLat(c.longitude, c.latitude))
        }
    }
}

/// "Combo" for loops built from several trails, "My route" for routes drawn on the phone.
struct KindBadge: View {
    var trail: Trail
    var body: some View {
        if trail.isCombo || trail.isCustom {
            Text(trail.isCombo ? "Combo" : "My route")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.brand.opacity(0.15), in: Capsule())
                .foregroundStyle(Color.brand)
                .accessibilityIdentifier("kindBadge")
        }
    }
}
