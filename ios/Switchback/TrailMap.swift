import MapLibre
import SwiftUI
import SwitchbackCore
import UIKit

enum MapColors {
    static let trail = UIColor(red: 0.17, green: 0.50, blue: 0.24, alpha: 1)
    static let walked = UIColor(red: 0.10, green: 0.45, blue: 0.95, alpha: 1)
    static let casing = UIColor.white
}

/// One map view used for Explore, trail previews and navigation.
struct TrailMap: UIViewRepresentable {
    enum Mode: Equatable { case explore, detail, navigate }

    var mode: Mode
    var trails: [Trail] = []
    var focus: Trail? = nil
    var walked: [LonLat] = []
    var showsUser = true
    var locateToken = 0
    var cameraBounds: [Double]? = nil         // fit to this bbox once
    var bottomInset: CGFloat = 0              // height of a panel covering the bottom of the map
    var areaParts: [[Double]] = []            // numbered boxes for a download split into parts
    var hillshade = true
    var contours = true
    var onSelectTrail: (String) -> Void = { _ in }
    /// explore: every trail and loop under a tap (pins at that trailhead and lines there), nearest first, and
    /// where the tap was. When set, used instead of onSelectTrail.
    var onSelectTrails: (([String], LonLat) -> Void)? = nil
    var onLongPress: ((LonLat) -> Void)? = nil  // explore: press and hold drops a pin
    /// explore: a named place (cave, peak, arch...) was tapped: its name, kind and point
    var onSelectPlace: ((String, String, LonLat) -> Void)? = nil
    var onRegionChange: ([Double], Double) -> Void = { _, _ in }
    var onMapReady: (MLNMapView) -> Void = { _ in }
    var northLock = false                     // navigate: false turns the map with the phone, true keeps north up
    var routeReversed = false                 // navigate: arrows point back to the start on the way back
    var onFollowChange: (Bool) -> Void = { _ in }  // navigate: false once the map is panned away from you
    var pins: [UserPin] = []                  // the user's own pins
    var landmarks: [Landmark] = []            // viewpoints, peaks, springs, waterfalls, arches on the trail
    var cueMarker: LonLat? = nil              // navigate: where the next turn is
    var marker: LonLat? = nil                 // detail: the spot picked on the elevation chart
    /// 3D: the map tilts and shows buildings in 3D (MapLibre on iPhone draws no raised terrain).
    var buildings3D = false
    /// Aerial photos under the trails: USGS in the US, Sentinel-2 cloudless elsewhere.
    var satellite = false
    /// A small map inside a scrolling page: one finger scrolls the page, two fingers move and zoom the map.
    var twoFingerPan = false
    /// A tap on the map (not on a control): the trail page opens the map full screen.
    var onTapMap: (() -> Void)? = nil
    /// Changing it fits the camera to `cameraBounds` again ("Fit trail").
    var fitToken = 0
    /// explore: changing it moves the camera to `focus`, framed above the card (`focusInset` from the bottom).
    var focusToken = 0
    var focusInset: CGFloat = 0
    /// explore: a tap that hits no trail, pin or place (closes the card).
    var onTapEmpty: (() -> Void)? = nil
    /// navigate, off route: the way back (dotted) and a new way to the finish she can pick (dashed)
    var guide: [LonLat] = []
    var newWay: [LonLat] = []

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: Config.styleURL)
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        map.compassViewPosition = .topLeft
        map.compassViewMargins = CGPoint(x: 10, y: 44)   // below the scale bar, not on top of it
        map.showsScale = mode == .explore
        map.scaleBarPosition = .topLeft
        if mode == .navigate { map.compassView.compassVisibility = .hidden }  // the screen has its own compass button
        map.minimumZoomLevel = 2
        map.maximumZoomLevel = 17
        map.showsUserLocation = showsUser
        map.setCenter(CLLocationCoordinate2D(latitude: 34.87, longitude: -111.76), zoomLevel: 10, animated: false)
        if mode == .explore {
            let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
            for g in map.gestureRecognizers ?? [] where g is UITapGestureRecognizer { tap.require(toFail: g) }
            map.addGestureRecognizer(tap)
            let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held(_:)))
            hold.minimumPressDuration = 0.5
            map.addGestureRecognizer(hold)
        }
        if twoFingerPan {
            // one-finger drags go to the page; two fingers pan (pinch still zooms). Tilting is off so its
            // two-finger drag doesn't compete with the pan.
            map.isPitchEnabled = false
            for g in map.gestureRecognizers ?? [] {
                if let p = g as? UIPanGestureRecognizer, !(g is UIScreenEdgePanGestureRecognizer), p.maximumNumberOfTouches > 1 || p.minimumNumberOfTouches == 1 {
                    p.minimumNumberOfTouches = 2
                }
            }
        }
        if onTapMap != nil {
            let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tappedMap(_:)))
            for g in map.gestureRecognizers ?? [] where (g as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 { tap.require(toFail: g) }
            map.addGestureRecognizer(tap)
        }
        if mode == .navigate {
            map.userTrackingMode = northLock ? .follow : .followWithHeading
            context.coordinator.appliedLock = northLock
            // 30 frames a second is smooth enough for walking and saves battery on long hikes
            map.preferredFramesPerSecond = MLNMapViewPreferredFramesPerSecond(rawValue: 30)
        }
        context.coordinator.map = map
        // the imagery credit, shown on the map while the photos are
        let credit = UILabel()
        credit.text = "Imagery: USGS The National Map · Sentinel-2 cloudless by EOX (Copernicus Sentinel data 2024)"
        credit.font = .systemFont(ofSize: 9)
        credit.textColor = .white
        credit.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        credit.numberOfLines = 2
        credit.isHidden = true
        credit.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(credit)
        NSLayoutConstraint.activate([
            credit.leadingAnchor.constraint(equalTo: map.leadingAnchor, constant: 6),
            credit.trailingAnchor.constraint(lessThanOrEqualTo: map.trailingAnchor, constant: -40),
            credit.bottomAnchor.constraint(equalTo: map.safeAreaLayoutGuide.bottomAnchor, constant: -4),
        ])
        context.coordinator.credit = credit
        let ready = onMapReady
        DispatchQueue.main.async { ready(map) }
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        // keep the position dot and the camera centre in the part of the map that isn't covered
        // Explore: the map never moves when the panel moves; the panel height is used only when centring on
        // her location or on a trail. Navigate and the trail page keep the camera clear of their panels.
        if mode != .explore, abs(map.contentInset.bottom - bottomInset) > 1 {
            map.automaticallyAdjustsContentInset = false
            var inset = map.contentInset
            inset.bottom = bottomInset
            map.setContentInset(inset, animated: false, completionHandler: nil)
            if map.userTrackingMode != .none {
                let mode = map.userTrackingMode
                map.userTrackingMode = .none
                map.userTrackingMode = mode
            }
        }
        c.refreshData()
        c.refreshOverlays()
        c.applyLayerVisibility()
        if mode == .navigate, northLock != c.appliedLock {
            c.appliedLock = northLock
            if northLock {
                map.userTrackingMode = .follow
                map.setDirection(0, animated: true)
            } else {
                map.userTrackingMode = .followWithHeading
            }
        }
        if locateToken != c.lastLocateToken {
            c.lastLocateToken = locateToken
            if mode == .explore {
                if let loc = map.userLocation?.location {
                    if map.zoomLevel < 13 { map.setZoomLevel(13, animated: false) }
                    let cam = MLNMapCamera(lookingAtCenter: loc.coordinate, altitude: map.camera.altitude, pitch: map.camera.pitch, heading: map.camera.heading)
                    map.setCamera(cam, withDuration: 0.4, animationTimingFunction: nil,
                                  edgePadding: UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0), completionHandler: nil)
                }
            } else {
                if let loc = map.userLocation?.location {
                    map.setCenter(loc.coordinate, zoomLevel: max(map.zoomLevel, 13), animated: true)
                }
                map.userTrackingMode = mode == .navigate ? (northLock ? .follow : .followWithHeading) : .follow
            }
            if mode == .navigate && northLock { map.setDirection(0, animated: true) }
        }
        if fitToken != c.lastFitToken {
            c.lastFitToken = fitToken
            c.fittedBounds = nil
        }
        if let b = cameraBounds, b != c.fittedBounds, b.count == 4 {
            c.pendingBounds = b
            c.applyFit()
        }
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var parent: TrailMap

        /// The map already follows her location while it shows the blue dot; its readings feed the elevation
        /// readout, so the readout costs no extra location updates.
        func mapView(_ mapView: MLNMapView, didUpdate userLocation: MLNUserLocation?) {
            guard let l = userLocation?.location else { return }
            AltitudeMeter.shared.add(l)
        }
        weak var map: MLNMapView?
        #if PROTECTED_PLANET
        @MainActor lazy var boundaries = PPOverlay()
        #endif
        var styleLoaded = false
        var lastLocateToken = 0
        var lastFitToken = 0

        @objc func tappedMap(_ g: UITapGestureRecognizer) { parent.onTapMap?() }
        weak var credit: UILabel?
        var appliedLock = false
        private var shownRoute: String?
        var fittedBounds: [Double]?
        var pendingBounds: [Double]?

        /// Fit the camera once the map has a size; before layout the fit is ignored.
        func applyFit() {
            guard let map, let b = pendingBounds else { return }
            guard map.bounds.width > 10, map.bounds.height > 10 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.applyFit() }
                return
            }
            pendingBounds = nil
            fittedBounds = b
            // pad very small trails so the map doesn't zoom past street level
            let padLon = max(0, 0.004 - (b[2] - b[0])) / 2, padLat = max(0, 0.003 - (b[3] - b[1])) / 2
            let bounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: b[1] - padLat, longitude: b[0] - padLon),
                                             ne: CLLocationCoordinate2D(latitude: b[3] + padLat, longitude: b[2] + padLon))
            let inset = min(40, map.bounds.width / 8)
            map.setVisibleCoordinateBounds(bounds, edgePadding: UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset), animated: false)
        }
        private var shownTrailIds: [String] = []
        private var shownParts: [[Double]] = []
        private var shownLayers: (Bool, Bool, Bool, Bool)?
        private var shownTilt: Bool?
        private var shownPins: [UserPin] = []
        private var shownLandmarks: [Landmark] = []
        private var shownCue: LonLat?
        private var shownMarker: LonLat?

        private func symbolImage(_ name: String, fill: UIColor, size: CGFloat = 30) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
                let r = CGRect(x: 1, y: 1, width: size - 2, height: size - 2)
                fill.setFill(); UIBezierPath(ovalIn: r).fill()
                UIColor.white.setStroke(); let ring = UIBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)); ring.lineWidth = 2; ring.stroke()
                let cfg = UIImage.SymbolConfiguration(pointSize: size * 0.42, weight: .bold)
                if let img = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                    img.draw(in: CGRect(x: (size - img.size.width) / 2, y: (size - img.size.height) / 2, width: img.size.width, height: img.size.height))
                }
            }
        }

        /// Pins, the next-turn marker and the chart marker, drawn on every kind of map.
        func addOverlayLayers(_ style: MLNStyle) {
            let marks = MLNShapeSource(identifier: "sb-landmarks", shape: nil, options: nil)
            style.addSource(marks)
            for k in LandmarkKind.all {
                let l = Landmark(along: 0, kind: k, name: "", coord: LonLat(0, 0))
                style.setImage(symbolImage(l.symbol, fill: UIColor(red: 0.20, green: 0.38, blue: 0.62, alpha: 1), size: 24), forName: "sb-lm-\(k)")
            }
            let lmLayer = MLNSymbolStyleLayer(identifier: "sb-landmarks", source: marks)
            lmLayer.iconImageName = NSExpression(format: "mgl_join({'sb-lm-', kind})")
            lmLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            lmLayer.text = NSExpression(forKeyPath: "name")
            lmLayer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
            lmLayer.textFontSize = NSExpression(forConstantValue: 11)
            lmLayer.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.6)))
            lmLayer.textHaloColor = NSExpression(forConstantValue: UIColor.white)
            lmLayer.textHaloWidth = NSExpression(forConstantValue: 1.2)
            lmLayer.textOptional = NSExpression(forConstantValue: true)
            lmLayer.minimumZoomLevel = 12
            style.addLayer(lmLayer)

            let pins = MLNShapeSource(identifier: "sb-user-pins", shape: nil, options: nil)
            style.addSource(pins)
            for k in PinKind.allCases {
                style.setImage(symbolImage(k.symbol, fill: UIColor(red: 0.85, green: 0.35, blue: 0.10, alpha: 1)), forName: "sb-pin-\(k.rawValue)")
            }
            let pinLayer = MLNSymbolStyleLayer(identifier: "sb-user-pins", source: pins)
            pinLayer.iconImageName = NSExpression(format: "mgl_join({'sb-pin-', kind})")
            pinLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            pinLayer.text = NSExpression(forKeyPath: "note")
            pinLayer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
            pinLayer.textFontSize = NSExpression(forConstantValue: 11)
            pinLayer.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.8)))
            pinLayer.textHaloColor = NSExpression(forConstantValue: UIColor.white)
            pinLayer.textHaloWidth = NSExpression(forConstantValue: 1.2)
            pinLayer.textOptional = NSExpression(forConstantValue: true)
            style.addLayer(pinLayer)

            let cue = MLNShapeSource(identifier: "sb-cue", shape: nil, options: nil)
            style.addSource(cue)
            style.setImage(symbolImage("arrow.triangle.turn.up.right.diamond.fill", fill: UIColor(red: 0.10, green: 0.33, blue: 0.17, alpha: 1), size: 34), forName: "sb-cue")
            let cueLayer = MLNSymbolStyleLayer(identifier: "sb-cue", source: cue)
            cueLayer.iconImageName = NSExpression(forConstantValue: "sb-cue")
            cueLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            style.addLayer(cueLayer)

            let mark = MLNShapeSource(identifier: "sb-marker", shape: nil, options: nil)
            style.addSource(mark)
            let m = MLNCircleStyleLayer(identifier: "sb-marker", source: mark)
            m.circleColor = NSExpression(forConstantValue: UIColor.systemOrange)
            m.circleRadius = NSExpression(forConstantValue: 8)
            m.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
            m.circleStrokeWidth = NSExpression(forConstantValue: 3)
            style.addLayer(m)
        }

        func refreshOverlays() {
            guard styleLoaded, let style = map?.style else { return }
            if parent.landmarks != shownLandmarks, let src = style.source(withIdentifier: "sb-landmarks") as? MLNShapeSource {
                shownLandmarks = parent.landmarks
                let feats: [MLNShape & MLNFeature] = parent.landmarks.map { l in
                    let f = MLNPointFeature()
                    f.coordinate = CLLocationCoordinate2D(latitude: l.coord.lat, longitude: l.coord.lon)
                    f.attributes = ["kind": l.kind, "name": l.name]
                    return f
                }
                src.shape = feats.isEmpty ? nil : MLNShapeCollectionFeature(shapes: feats)
            }
            if parent.pins != shownPins, let src = style.source(withIdentifier: "sb-user-pins") as? MLNShapeSource {
                shownPins = parent.pins
                let feats: [MLNShape & MLNFeature] = parent.pins.map { p in
                    let f = MLNPointFeature()
                    f.coordinate = CLLocationCoordinate2D(latitude: p.coord.lat, longitude: p.coord.lon)
                    f.attributes = ["kind": p.kind.rawValue, "note": p.note]
                    return f
                }
                src.shape = feats.isEmpty ? nil : MLNShapeCollectionFeature(shapes: feats)
            }
            if parent.cueMarker != shownCue, let src = style.source(withIdentifier: "sb-cue") as? MLNShapeSource {
                shownCue = parent.cueMarker
                src.shape = parent.cueMarker.map { c in
                    let f = MLNPointFeature(); f.coordinate = CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon); return f
                }
            }
            if parent.marker != shownMarker, let src = style.source(withIdentifier: "sb-marker") as? MLNShapeSource {
                shownMarker = parent.marker
                src.shape = parent.marker.map { c in
                    let f = MLNPointFeature(); f.coordinate = CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon); return f
                }
            }
        }

        func applyLayerVisibility() {
            guard styleLoaded, let style = map?.style else { return }
            let want = (parent.hillshade, parent.contours, parent.buildings3D, parent.satellite)
            if let s = shownLayers, s == want { return }
            shownLayers = want
            style.layer(withIdentifier: "sb-hillshade")?.isVisible = want.0
            for id in ["sb-contours", "sb-contour-labels"] { style.layer(withIdentifier: id)?.isVisible = want.1 }
            for l in style.layers where l is MLNFillExtrusionStyleLayer { l.isVisible = want.2 }
            for id in ["sb-sat-world", "sb-sat-us"] { style.layer(withIdentifier: id)?.isVisible = want.3 }
            credit?.isHidden = !want.3
            if shownTilt != want.2, let map {
                let first = shownTilt == nil
                shownTilt = want.2
                if !(first && !want.2) {
                    let cam = map.camera
                    cam.pitch = want.2 ? 55 : 0
                    map.setCamera(cam, animated: !first)
                }
            }
        }
        private var shownWalkedCount = -1
        private var shownFocus: String?
        private var shownFocusToken = 0
        private var shownDir: String?
        private var shownGuide: [LonLat]?
        private var shownNewWay: [LonLat]?

        init(_ p: TrailMap) { parent = p }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            styleLoaded = true
            addLayers(style)
            shownTrailIds = []; shownWalkedCount = -1; shownFocus = nil; shownParts = []; shownLayers = nil; shownRoute = nil; shownDir = nil
            shownGuide = nil; shownNewWay = nil
            shownTilt = nil
            shownPins = []; shownCue = nil; shownMarker = nil
            addOverlayLayers(style)
            #if PROTECTED_PLANET
            if !parent.twoFingerPan { boundaries.styleLoaded(mapView, style, explore: parent.mode == .explore && parent.onSelectTrails != nil) }
            #endif
            refreshData()
            refreshOverlays()
            applyLayerVisibility()
            if pendingBounds == nil, let b = fittedBounds, parent.mode != .explore { pendingBounds = b }
            applyFit()
        }

        #if PROTECTED_PLANET
        func mapViewDidBecomeIdle(_ mapView: MLNMapView) { boundaries.rendered() }
        #endif

        func mapView(_ mapView: MLNMapView, didChange mode: MLNUserTrackingMode, animated: Bool) {
            let following = mode != .none, report = parent.onFollowChange
            DispatchQueue.main.async { report(following) }
        }

        private func arrowImage() -> UIImage {
            let size = CGSize(width: 14, height: 14)
            return UIGraphicsImageRenderer(size: size).image { _ in
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 4, y: 3)); p.addLine(to: CGPoint(x: 10, y: 7)); p.addLine(to: CGPoint(x: 4, y: 11))
                p.lineWidth = 2.6; p.lineCapStyle = .round; p.lineJoinStyle = .round
                UIColor.white.setStroke(); p.stroke()
            }
        }

        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            #if PROTECTED_PLANET
            if !parent.twoFingerPan { boundaries.moved() }
            #endif
            let b = mapView.visibleCoordinateBounds
            parent.onRegionChange([b.sw.longitude, b.sw.latitude, b.ne.longitude, b.ne.latitude], mapView.zoomLevel)
        }

        private func pillImage() -> UIImage {
            let size = CGSize(width: 40, height: 28)
            let img = UIGraphicsImageRenderer(size: size).image { ctx in
                let r = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
                let path = UIBezierPath(roundedRect: r, cornerRadius: 13)
                UIColor.white.setFill(); path.fill()
                UIColor(white: 0.75, alpha: 1).setStroke(); path.lineWidth = 1; path.stroke()
            }
            return img.resizableImage(withCapInsets: UIEdgeInsets(top: 13, left: 14, bottom: 13, right: 14), resizingMode: .stretch)
        }

        private func zoomStops(_ stops: [NSNumber: NSNumber]) -> NSExpression {
            NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", stops)
        }

        /// Aerial photos, hidden until switched on, drawn over the land and water fills but under roads,
        /// labels and trails, so those stay readable on top.
        private func addSatellite(_ style: MLNStyle) {
            let below = style.layers.first { l in
                guard let line = l as? MLNLineStyleLayer else { return l is MLNSymbolStyleLayer }
                let id = line.identifier.lowercased()
                return id.contains("road") || id.contains("highway") || id.contains("transport") || id.contains("path")
                    || id.contains("tunnel") || id.contains("bridge") || id.contains("boundary")
            }
            // Sentinel-2 cloudless, 10 m, everywhere (CC BY-NC-SA 4.0, credit required)
            let world = MLNRasterTileSource(identifier: "sb-sat-world", tileURLTemplates: [
                "https://tiles.maps.eox.at/wmts/1.0.0/s2cloudless-2024_3857/default/GoogleMapsCompatible/{z}/{y}/{x}.jpg"],
                options: [.tileSize: 256, .maximumZoomLevel: 14,
                          .attributionHTMLString: "Sentinel-2 cloudless - https://s2maps.eu by EOX IT Services GmbH (Contains modified Copernicus Sentinel data 2024)"])
            // USGS NAIP orthoimagery, about 1 m, in the US only (public domain)
            let us = MLNRasterTileSource(identifier: "sb-sat-us", tileURLTemplates: [
                "https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}"],
                options: [.tileSize: 256, .maximumZoomLevel: 16,
                          .coordinateBounds: NSValue(mlnCoordinateBounds: MLNCoordinateBounds(
                              sw: CLLocationCoordinate2D(latitude: 24.4, longitude: -125.0),
                              ne: CLLocationCoordinate2D(latitude: 49.5, longitude: -66.8))),
                          .attributionHTMLString: "USGS The National Map: Orthoimagery"])
            style.addSource(world); style.addSource(us)
            for src in [world, us] {
                let l = MLNRasterStyleLayer(identifier: src.identifier, source: src)
                l.isVisible = false
                if let below { style.insertLayer(l, below: below) } else { style.addLayer(l) }
            }
        }

        func addLayers(_ style: MLNStyle) {
            addSatellite(style)
            let trails = MLNShapeSource(identifier: "sb-trails", shape: nil, options: nil)
            style.addSource(trails)
            let walked = MLNShapeSource(identifier: "sb-walked", shape: nil, options: nil)
            style.addSource(walked)

            let minZ: Float = parent.mode == .explore ? 11 : 0
            let casing = MLNLineStyleLayer(identifier: "sb-trail-casing", source: trails)
            casing.minimumZoomLevel = minZ
            casing.lineColor = NSExpression(forConstantValue: MapColors.casing)
            casing.lineWidth = zoomStops([11: 3, 14: 6, 17: 9])
            casing.lineCap = NSExpression(forConstantValue: "round")
            casing.lineJoin = NSExpression(forConstantValue: "round")
            casing.lineOpacity = NSExpression(forConstantValue: 0.85)
            style.addLayer(casing)
            let line = MLNLineStyleLayer(identifier: "sb-trail-line", source: trails)
            line.minimumZoomLevel = minZ
            line.lineColor = NSExpression(forConstantValue: MapColors.trail)
            line.lineWidth = zoomStops([11: 1.5, 14: 3.5, 17: 5.5])
            line.lineCap = NSExpression(forConstantValue: "round")
            line.lineJoin = NSExpression(forConstantValue: "round")
            style.addLayer(line)

            let walkedLine = MLNLineStyleLayer(identifier: "sb-walked-line", source: walked)
            walkedLine.lineColor = NSExpression(forConstantValue: MapColors.walked)
            walkedLine.lineWidth = zoomStops([11: 2, 14: 4, 17: 6])
            walkedLine.lineCap = NSExpression(forConstantValue: "round")
            walkedLine.lineJoin = NSExpression(forConstantValue: "round")
            style.addLayer(walkedLine)

            if parent.mode == .navigate {
                for (id, color, dash) in [("sb-newway", UIColor.systemPurple, [2.0, 1.5]), ("sb-guide", UIColor.systemOrange, [0.1, 1.8])] {
                    let src = MLNShapeSource(identifier: id, shape: nil, options: nil)
                    style.addSource(src)
                    let l = MLNLineStyleLayer(identifier: id + "-line", source: src)
                    l.lineColor = NSExpression(forConstantValue: color)
                    l.lineWidth = zoomStops([11: 3, 14: 5, 17: 7])
                    l.lineCap = NSExpression(forConstantValue: "round")
                    l.lineDashPattern = NSExpression(forConstantValue: dash)
                    style.addLayer(l)
                }
            }

            if parent.mode == .explore {
                // one point per trailhead with how many hikes start there; zoom clusters add those counts up
                let heads = MLNShapeSource(identifier: "sb-heads", shape: nil, options: [
                    .clustered: true, .clusterRadius: 60, .maximumZoomLevelForClustering: 12,
                    .clusterProperties: ["total": [NSExpression(format: "sum:({$featureAccumulated, total})"),
                                                   NSExpression(forKeyPath: "count")]],
                ])
                style.addSource(heads)
                style.setImage(pillImage(), forName: "sb-pill")
                let bubbles = MLNSymbolStyleLayer(identifier: "sb-clusters", source: heads)
                bubbles.predicate = NSPredicate(format: "cluster == YES")
                bubbles.text = NSExpression(format: "mgl_join({CAST(total, 'NSString'), ' trails'})")
                bubbles.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
                bubbles.textFontSize = NSExpression(forConstantValue: 12.5)
                bubbles.textColor = NSExpression(forConstantValue: UIColor(white: 0.1, alpha: 1))
                bubbles.iconImageName = NSExpression(forConstantValue: "sb-pill")
                bubbles.iconTextFit = NSExpression(forConstantValue: "both")
                bubbles.iconTextFitPadding = NSExpression(forConstantValue: NSValue(uiEdgeInsets: UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)))
                bubbles.iconAllowsOverlap = NSExpression(forConstantValue: true)
                bubbles.textAllowsOverlap = NSExpression(forConstantValue: true)
                style.addLayer(bubbles)
                // the hike that's showing, drawn over the others
                let focusSrc = MLNShapeSource(identifier: "sb-focus", shape: nil, options: nil)
                style.addSource(focusSrc)
                let fCase = MLNLineStyleLayer(identifier: "sb-focus-casing", source: focusSrc)
                fCase.lineColor = NSExpression(forConstantValue: UIColor.white)
                fCase.lineWidth = zoomStops([9: 4, 14: 9, 17: 12])
                fCase.lineCap = NSExpression(forConstantValue: "round"); fCase.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(fCase)
                let fLine = MLNLineStyleLayer(identifier: "sb-focus-line", source: focusSrc)
                fLine.lineColor = NSExpression(forConstantValue: UIColor(red: 0.05, green: 0.55, blue: 0.20, alpha: 1))
                fLine.lineWidth = zoomStops([9: 2.5, 14: 5.5, 17: 8])
                fLine.lineCap = NSExpression(forConstantValue: "round"); fLine.lineJoin = NSExpression(forConstantValue: "round")
                style.addLayer(fLine)

                let pins = MLNCircleStyleLayer(identifier: "sb-pins", source: heads)
                pins.predicate = NSPredicate(format: "cluster != YES")
                pins.circleColor = NSExpression(forConstantValue: UIColor.white)
                pins.circleRadius = zoomStops([8: 5, 14: 8])
                pins.circleStrokeColor = NSExpression(forConstantValue: MapColors.trail)
                pins.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
                style.addLayer(pins)
                // a trailhead with several hikes: a filled green dot with the number, unlike the white zoom pills
                let multi = MLNCircleStyleLayer(identifier: "sb-pins-multi", source: heads)
                multi.predicate = NSPredicate(format: "cluster != YES AND count > 1")
                multi.circleColor = NSExpression(forConstantValue: MapColors.trail)
                multi.circleRadius = zoomStops([8: 8, 14: 11])
                multi.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
                multi.circleStrokeWidth = NSExpression(forConstantValue: 2)
                style.addLayer(multi)
                let num = MLNSymbolStyleLayer(identifier: "sb-pins-count", source: heads)
                num.predicate = NSPredicate(format: "cluster != YES AND count > 1")
                num.text = NSExpression(format: "CAST(count, 'NSString')")
                num.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
                num.textFontSize = NSExpression(forConstantValue: 11)
                num.textColor = NSExpression(forConstantValue: UIColor.white)
                num.textAllowsOverlap = NSExpression(forConstantValue: true)
                num.textIgnoresPlacement = NSExpression(forConstantValue: true)
                style.addLayer(num)
                let selected = MLNCircleStyleLayer(identifier: "sb-selected", source: heads)
                selected.predicate = NSPredicate(format: "id == ''")
                selected.circleColor = NSExpression(forConstantValue: MapColors.trail)
                selected.circleRadius = NSExpression(forConstantValue: 9)
                selected.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
                selected.circleStrokeWidth = NSExpression(forConstantValue: 3)
                style.addLayer(selected)

                let parts = MLNShapeSource(identifier: "sb-parts", shape: nil, options: nil)
                style.addSource(parts)
                let fill = MLNFillStyleLayer(identifier: "sb-parts-fill", source: parts)
                fill.fillColor = NSExpression(forConstantValue: MapColors.trail)
                fill.fillOpacity = NSExpression(forConstantValue: 0.10)
                style.addLayer(fill)
                let edge = MLNLineStyleLayer(identifier: "sb-parts-edge", source: parts)
                edge.lineColor = NSExpression(forConstantValue: MapColors.trail)
                edge.lineWidth = NSExpression(forConstantValue: 2)
                edge.lineDashPattern = NSExpression(forConstantValue: [3, 2])
                style.addLayer(edge)
                let label = MLNSymbolStyleLayer(identifier: "sb-parts-label", source: parts)
                label.text = NSExpression(forKeyPath: "n")
                label.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
                label.textFontSize = NSExpression(forConstantValue: 22)
                label.textColor = NSExpression(forConstantValue: MapColors.trail)
                label.textHaloColor = NSExpression(forConstantValue: UIColor.white)
                label.textHaloWidth = NSExpression(forConstantValue: 2)
                label.textAllowsOverlap = NSExpression(forConstantValue: true)
                style.addLayer(label)
            } else {
                if parent.mode == .navigate {
                    let route = MLNShapeSource(identifier: "sb-route", shape: nil, options: nil)
                    style.addSource(route)
                    style.setImage(arrowImage(), forName: "sb-arrow")
                    let arrows = MLNSymbolStyleLayer(identifier: "sb-route-arrows", source: route)
                    arrows.symbolPlacement = NSExpression(forConstantValue: "line")
                    arrows.symbolSpacing = NSExpression(forConstantValue: 70)
                    arrows.iconImageName = NSExpression(forConstantValue: "sb-arrow")
                    arrows.iconAllowsOverlap = NSExpression(forConstantValue: true)
                    arrows.iconRotationAlignment = NSExpression(forConstantValue: "map")
                    arrows.minimumZoomLevel = 13
                    style.addLayer(arrows)
                }
                let start = MLNShapeSource(identifier: "sb-start", shape: nil, options: nil)
                style.addSource(start)
                let s = MLNCircleStyleLayer(identifier: "sb-start-dot", source: start)
                s.circleColor = NSExpression(forConstantValue: MapColors.trail)
                s.circleRadius = NSExpression(forConstantValue: 7)
                s.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
                s.circleStrokeWidth = NSExpression(forConstantValue: 3)
                style.addLayer(s)
            }
            if parent.mode != .navigate {
                // which way round a loop goes, on the trail page's map and the selected loop on Explore
                let dir = MLNShapeSource(identifier: "sb-dir", shape: nil, options: nil)
                style.addSource(dir)
                if style.image(forName: "sb-arrow") == nil { style.setImage(arrowImage(), forName: "sb-arrow") }
                let arrows = MLNSymbolStyleLayer(identifier: "sb-dir-arrows", source: dir)
                arrows.symbolPlacement = NSExpression(forConstantValue: "line")
                arrows.symbolSpacing = NSExpression(forConstantValue: 80)
                arrows.iconImageName = NSExpression(forConstantValue: "sb-arrow")
                arrows.iconAllowsOverlap = NSExpression(forConstantValue: true)
                arrows.iconRotationAlignment = NSExpression(forConstantValue: "map")
                arrows.minimumZoomLevel = 12.5
                style.addLayer(arrows)
            }
        }

        func refreshData() {
            guard styleLoaded, let style = map?.style else { return }
            let list: [Trail]
            switch parent.mode {
            case .explore: list = parent.trails
            case .detail, .navigate: list = parent.focus.map { [$0] } ?? []
            }
            let ids = list.map(\.id)
            if ids != shownTrailIds, let src = style.source(withIdentifier: "sb-trails") as? MLNShapeSource {
                shownTrailIds = ids
                var feats: [MLNShape & MLNFeature] = []
                for t in list {
                    for seg in t.display where seg.count > 1 {
                        var c = seg.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                        let f = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                        f.attributes = ["id": t.id]
                        feats.append(f)
                    }
                }
                src.shape = MLNShapeCollectionFeature(shapes: feats)
                if parent.mode == .explore, let heads = style.source(withIdentifier: "sb-heads") as? MLNShapeSource {
                    // hikes that start within about 20 m of each other share one pin
                    var groups: [String: [Trail]] = [:]
                    var order: [String] = []
                    for t in list {
                        let k = "\(Int((t.start.lon * 5000).rounded())),\(Int((t.start.lat * 5000).rounded()))"
                        if groups[k] == nil { order.append(k) }
                        groups[k, default: []].append(t)
                    }
                    let pts: [MLNPointFeature] = order.map { k in
                        let g = groups[k]!
                        let p = MLNPointFeature()
                        p.coordinate = CLLocationCoordinate2D(latitude: g[0].start.lat, longitude: g[0].start.lon)
                        p.attributes = ["id": g[0].id, "ids": g.map(\.id).joined(separator: ","), "name": g[0].name,
                                        "count": g.count, "total": g.count]
                        return p
                    }
                    heads.shape = MLNShapeCollectionFeature(shapes: pts.map { $0 as MLNShape & MLNFeature })
                }
                if parent.mode != .explore, let t = parent.focus, let start = style.source(withIdentifier: "sb-start") as? MLNShapeSource {
                    let p = MLNPointFeature()
                    p.coordinate = CLLocationCoordinate2D(latitude: t.start.lat, longitude: t.start.lon)
                    start.shape = p
                }
            }
            if parent.mode == .explore, shownFocus != parent.focus?.id,
               let sel = style.layer(withIdentifier: "sb-selected") as? MLNCircleStyleLayer {
                shownFocus = parent.focus?.id
                sel.predicate = NSPredicate(format: "ids CONTAINS %@ AND cluster != YES", parent.focus?.id ?? "#none#")
                if let src = style.source(withIdentifier: "sb-focus") as? MLNShapeSource {
                    var feats: [MLNShape & MLNFeature] = []
                    for seg in parent.focus?.display ?? [] where seg.count > 1 {
                        var c = seg.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                        feats.append(MLNPolylineFeature(coordinates: &c, count: UInt(c.count)))
                    }
                    src.shape = feats.isEmpty ? nil : MLNShapeCollectionFeature(shapes: feats)
                }
            }
            if parent.mode == .explore, parent.focusToken != shownFocusToken, let map, let t = parent.focus {
                shownFocusToken = parent.focusToken
                let b = t.bbox.count == 4 ? t.bbox : [t.start.lon, t.start.lat, t.start.lon, t.start.lat]
                let pad = UIEdgeInsets(top: 70, left: 40, bottom: parent.focusInset + 30, right: 40)
                if b[2] - b[0] < 0.0005 && b[3] - b[1] < 0.0005 {
                    map.setCenter(CLLocationCoordinate2D(latitude: t.start.lat, longitude: t.start.lon), zoomLevel: 13, animated: false)
                    let off = (parent.focusInset - 70) / 2   // keep the point above the card
                    let c = map.convert(CGPoint(x: map.bounds.midX, y: map.bounds.midY + off), toCoordinateFrom: map)
                    map.setCenter(c, animated: true)
                } else {
                    let bounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: b[1], longitude: b[0]),
                                                     ne: CLLocationCoordinate2D(latitude: b[3], longitude: b[2]))
                    map.setVisibleCoordinateBounds(bounds, edgePadding: pad, animated: true, completionHandler: nil)
                }
            }
            if parent.mode == .explore, parent.areaParts != shownParts, let src = style.source(withIdentifier: "sb-parts") as? MLNShapeSource {
                shownParts = parent.areaParts
                var feats: [MLNShape & MLNFeature] = []
                for (i, b) in parent.areaParts.enumerated() {
                    var ring = [CLLocationCoordinate2D(latitude: b[1], longitude: b[0]), CLLocationCoordinate2D(latitude: b[1], longitude: b[2]),
                                CLLocationCoordinate2D(latitude: b[3], longitude: b[2]), CLLocationCoordinate2D(latitude: b[3], longitude: b[0]),
                                CLLocationCoordinate2D(latitude: b[1], longitude: b[0])]
                    let f = MLNPolygonFeature(coordinates: &ring, count: UInt(ring.count))
                    f.attributes = ["n": "\(i + 1)"]
                    feats.append(f)
                }
                src.shape = feats.isEmpty ? nil : MLNShapeCollectionFeature(shapes: feats)
                if !parent.areaParts.isEmpty, let map {
                    let all = parent.areaParts
                    let bounds = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: all.map { $0[1] }.min()!, longitude: all.map { $0[0] }.min()!),
                                                     ne: CLLocationCoordinate2D(latitude: all.map { $0[3] }.max()!, longitude: all.map { $0[2] }.max()!))
                    map.setVisibleCoordinateBounds(bounds, edgePadding: UIEdgeInsets(top: 50, left: 20, bottom: map.bounds.height * 0.45 + 20, right: 20), animated: true)
                }
            }
            // direction arrows for a loop (a reversed loop's id ends in its own suffix, so a flip redraws them)
            let dirKey = parent.mode == .navigate ? nil : parent.focus.map { "\($0.id)-\($0.coords.count)" }
            if parent.mode != .navigate, dirKey != shownDir, let src = style.source(withIdentifier: "sb-dir") as? MLNShapeSource {
                shownDir = dirKey
                if let t = parent.focus, t.routeType == .loop, t.routeLabel == "Loop", t.coords.count > 2 {
                    var c = t.coords.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    src.shape = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                } else { src.shape = nil }
            }
            let routeKey = parent.focus.map { "\($0.id)-\(parent.routeReversed)" }
            if parent.mode == .navigate, routeKey != shownRoute, let src = style.source(withIdentifier: "sb-route") as? MLNShapeSource {
                shownRoute = routeKey
                if let t = parent.focus, t.coords.count > 1 {
                    var c = (parent.routeReversed ? Array(t.coords.reversed()) : t.coords).map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    src.shape = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                } else { src.shape = nil }
            }
            for (id, pts) in [("sb-guide", parent.guide), ("sb-newway", parent.newWay)] {
                let shown = id == "sb-guide" ? shownGuide : shownNewWay
                guard shown != pts, let src = style.source(withIdentifier: id) as? MLNShapeSource else { continue }
                if id == "sb-guide" { shownGuide = pts } else { shownNewWay = pts }
                if pts.count > 1 {
                    var c = pts.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    src.shape = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                } else { src.shape = nil }
            }
            if parent.walked.count != shownWalkedCount, let src = style.source(withIdentifier: "sb-walked") as? MLNShapeSource {
                shownWalkedCount = parent.walked.count
                if parent.walked.count > 1 {
                    var c = parent.walked.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    src.shape = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                } else {
                    src.shape = nil
                }
            }
        }

        @objc func held(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let map, let cb = parent.onLongPress else { return }
            let c = map.convert(g.location(in: map), toCoordinateFrom: map)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            cb(LonLat(c.longitude, c.latitude))
        }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let map else { return }
            let pt = g.location(in: map)
            let rect = CGRect(x: pt.x - 22, y: pt.y - 22, width: 44, height: 44)
            // a named place is one point: tapping it opens that place, not the trails around it
            if let cb = parent.onSelectPlace,
               let f = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["sb-landmarks"]).first,
               let name = f.attribute(forKey: "name") as? String, !name.isEmpty {
                cb(name, f.attribute(forKey: "kind") as? String ?? "", LonLat(f.coordinate.longitude, f.coordinate.latitude))
                return
            }
            let clusters = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["sb-clusters"])
            if let c = clusters.first {
                map.setCenter(c.coordinate, zoomLevel: min(map.zoomLevel + 2, 15), animated: true)
                return
            }
            let hits = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["sb-pins", "sb-pins-multi", "sb-trail-line"])
            var ids: [String] = []
            for f in hits {
                let more = (f.attribute(forKey: "ids") as? String)?.split(separator: ",").map(String.init)
                    ?? (f.attribute(forKey: "id") as? String).map { [$0] } ?? []
                for i in more where !ids.contains(i) { ids.append(i) }
            }
            guard let first = ids.first else { parent.onTapEmpty?(); return }
            let c = map.convert(pt, toCoordinateFrom: map)
            if let many = parent.onSelectTrails { many(ids, LonLat(c.longitude, c.latitude)) } else { parent.onSelectTrail(first) }
        }
    }
}
