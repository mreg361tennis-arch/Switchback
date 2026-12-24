import CoreLocation
import SwiftUI
import SwitchbackCore
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Open in Switchback: reads the open AllTrails trail page's name and figures (never its route line, waypoints
/// or map data), then opens our own card for that trail. A close match opens our trail as it is, with how it
/// compares. Otherwise a new card: a probable route built from our trails, or from OpenStreetMap trails with
/// that name where we have no area built, at the page's distance. When nothing is found, a card with
/// AllTrails' figures and an Add route button for a GPX file.
extension AllTrailsBrowser {
    private static let readScript = """
    (() => {
      const h = document.querySelector('h1');
      const m = document.querySelector('meta[name="description"]') || document.querySelector('meta[property="og:description"]');
      return JSON.stringify({ h1: h ? h.innerText : '', title: document.title || '', desc: m ? (m.getAttribute('content') || '') : '',
        text: document.body ? document.body.innerText.slice(0, 30000) : '', url: location.href });
    })()
    """

    func readTrailPage() async -> AllTrailsPage? {
        guard let s = try? await view.evaluateJavaScript(Self.readScript) as? String, let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return nil }
        var url = o["url"] ?? ""
        if var c = URLComponents(string: url) { c.query = nil; c.fragment = nil; url = c.string ?? url }
        return AllTrailsPage.read(url: url, h1: o["h1"] ?? "", title: o["title"] ?? "", description: o["desc"] ?? "", text: o["text"] ?? "")
    }

    func openInSwitchback(store: DataStore, app: AppState) async {
        guard !matching, !exporting else { return }
        matching = true; message = nil; details = nil; offerApp = false
        defer { matching = false }
        guard let page = await readTrailPage() else {
            message = "Switchback couldn't read a trail name on this page. Open a trail's own page, then tap again."
            return
        }
        let id = "at-" + Self.hashId(page.url)

        // where the trail is: the town the page names, else our trail of that name nearest the map she last used
        var place = await Self.geocode(page.near)
        if let p = place, let a = store.area(at: p) { await store.openArea(a.id) }
        let hits = store.areaNames.filter { !$0.trailId.isEmpty && TrailMatcher.nameScore(page.name, $0.name) >= 0.5 }
        if place == nil {
            let ref = store.lastCenter ?? LonLat(-111.76, 34.87)
            place = hits.min { Geo.distance(ref, $0.coord) < Geo.distance(ref, $1.coord) }?.coord
                ?? store.matchPool(near: nil).filter { TrailMatcher.nameScore(page.name, trail: $0) >= 0.5 }
                    .min { Geo.distance(ref, $0.start) < Geo.distance(ref, $1.start) }?.start
        }
        if place == nil, let r = page.region { place = await Self.geocode("\(page.name), \(r)") }
        // load the squares holding trails of this name near there (two at most)
        if let p = place {
            var ids: [String] = []
            for h in hits.sorted(by: { Geo.distance(p, $0.coord) < Geo.distance(p, $1.coord) }) where Geo.distance(p, h.coord) <= 40_000 {
                if !ids.contains(h.areaId) { ids.append(h.areaId) }
                if ids.count == 2 { break }
            }
            for a in ids { await store.openArea(a) }
        }
        let pool = store.matchPool(near: place)

        // 1. a close match: our own trail, as it is
        if let c = TrailMatcher.best(page, among: pool) {
            store.setMatchNote("Our route, matched to AllTrails' \(page.name) by name and distance. " + ProbableRoute.compare(page, c.trail), for: c.trail.id)
            if let u = URL(string: page.url) { AllTrailsMatch.pin(u, for: c.trail) }
            show(c.trail.id, app: app)
            return
        }
        // the same page opened before: its card
        if let old = store.imports.first(where: { $0.id == id }), old.noRoute != true { show(old.id, app: app); return }

        // 2. a new card with a probable route: from our trails, else live from OpenStreetMap
        var card: Trail?
        if let made = ProbableRoute.fromOurTrails(page, among: pool, id: id) {
            var t = made.0
            ProbableRoute.label(&t, page: page, from: made.1, live: false)
            card = t
        } else if let p = place {
            message = "Looking for \(page.name) on OpenStreetMap…"
            if var t = await LiveOSM.probable(page, near: p, id: id) {
                ProbableRoute.label(&t, page: page, from: nil, live: true)
                card = t
            }
        }
        // 3. no route found: AllTrails' figures, and Add route
        if card == nil, let p = place { card = ProbableRoute.noRouteCard(page, at: p, id: id) }
        guard let t = card else {
            message = "Switchback couldn't tell where \(page.name) is, so it made no card."
            return
        }
        message = nil
        store.putCard(t)
        if let u = URL(string: page.url) { AllTrailsMatch.pin(u, for: t) }
        show(t.id, app: app)
    }

    private func show(_ id: String, app: AppState) {
        message = nil
        app.openTrailId = id
        app.tab = .explore
    }

    static func hashId(_ s: String) -> String {
        var h: UInt64 = 1469598103934665603
        for c in s.lowercased().utf8 { h = (h ^ UInt64(c)) &* 1099511628211 }
        return String(h, radix: 36)
    }

    static func geocode(_ q: String?) async -> LonLat? {
        guard let q, !q.isEmpty else { return nil }
        guard let l = (try? await CLGeocoder().geocodeAddressString(q))?.first?.location else { return nil }
        return LonLat(l.coordinate.longitude, l.coordinate.latitude)
    }
}

/// Trails with a given name near a place, straight from OpenStreetMap, where we have no area built.
enum LiveOSM {
    static let endpoints = ["https://maps.mail.ru/osm/tools/overpass/api/interpreter", "https://overpass-api.de/api/interpreter"]

    static func probable(_ page: AllTrailsPage, near p: LonLat, id: String) async -> Trail? {
        let words = TrailMatcher.tokens(page.name).filter { $0.count >= 4 }.prefix(4)
        guard !words.isEmpty else { return nil }
        let re = words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let q = "[out:json][timeout:25];way[\"highway\"~\"^(path|footway|track|bridleway|steps)$\"][\"name\"~\"\(re)\",i]"
            + "(around:15000,\(p.lat),\(p.lon));out geom;"
        guard let ways = await fetch(q) else { return nil }
        // only ways whose name is mostly words of the page's name ("Dogwood Trail" for "Dogwood Trail", not "Dogwood Ridge")
        let pt = Set(TrailMatcher.tokens(page.name))
        let named = ways.filter { TrailMatcher.covers(pt, $0.name) }.map(\.line)
        let line = ProbableRoute.join(named, near: p)
        guard line.count >= 2, Geo.length(line) > 100 else { return nil }
        let eles = await Terrain.heights(line)
        return ProbableRoute.walk(line, eles, page: page, id: id)
    }

    private static func fetch(_ q: String) async -> [(name: String, line: [LonLat])]? {
        for e in endpoints {
            guard let u = URL(string: e) else { continue }
            var req = URLRequest(url: u, timeoutInterval: 30)
            req.httpMethod = "POST"
            req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
            req.httpBody = ("data=" + (q.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).data(using: .utf8)
            guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let els = o["elements"] as? [[String: Any]] else { continue }
            return els.compactMap { el in
                guard let name = (el["tags"] as? [String: Any])?["name"] as? String, let g = el["geometry"] as? [[String: Any]] else { return nil }
                let line = g.compactMap { pt -> LonLat? in
                    guard let lat = (pt["lat"] as? NSNumber)?.doubleValue, let lon = (pt["lon"] as? NSNumber)?.doubleValue else { return nil }
                    return LonLat(lon, lat)
                }
                return line.count >= 2 ? (name, line) : nil
            }
        }
        return nil
    }
}

/// Heights from the free AWS Terrain Tiles (terrarium, zoom 13, about 19 m a pixel at the equator).
enum Terrain {
    static func heights(_ pts: [LonLat]) async -> [Double?] {
        let z = 13, n = Double(1 << z)
        var tiles: [String: [UInt8]] = [:], failed: Set<String> = []
        var out: [Double?] = []
        for p in pts {
            let x = (p.lon + 180) / 360 * n
            let lr = p.lat * .pi / 180
            let y = (1 - log(tan(lr) + 1 / cos(lr)) / .pi) / 2 * n
            let key = "\(Int(x))/\(Int(y))"
            if tiles[key] == nil && !failed.contains(key) {
                if tiles.count >= 24 { out.append(nil); continue }
                if let px = await tile(z, Int(x), Int(y)) { tiles[key] = px } else { failed.insert(key) }
            }
            guard let px = tiles[key] else { out.append(nil); continue }
            let ix = min(255, Int((x - floor(x)) * 256)), iy = min(255, Int((y - floor(y)) * 256))
            let i = (iy * 256 + ix) * 4
            out.append(Double(px[i]) * 256 + Double(px[i + 1]) + Double(px[i + 2]) / 256 - 32768)
        }
        return out
    }

    private static func tile(_ z: Int, _ x: Int, _ y: Int) async -> [UInt8]? {
        guard let u = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(z)/\(x)/\(y).png") else { return nil }
        guard let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200,
              let cg = UIImage(data: d)?.cgImage else { return nil }
        var px = [UInt8](repeating: 0, count: 256 * 256 * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 256 * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            return true
        }
        return ok ? px : nil
    }
}


/// On a card opened from an AllTrails page: how it compares, and for a card Switchback made, a way to put a
/// GPX file's route on it. `compact` is the short form for the card at the bottom of the map.
struct AllTrailsCardNote: View {
    @EnvironmentObject var store: DataStore
    var trail: Trail
    var compact = false
    @State private var picking = false
    @State private var problem: String?
    @State private var working = false

    private var madeFromPage: Bool { trail.isImported && trail.source == "alltrails" && trail.matchNote != nil }

    var body: some View {
        if let note = store.matchNote(trail) {
            VStack(alignment: .leading, spacing: 8) {
                Label(note, systemImage: trail.noRoute == true ? "exclamationmark.circle" : "point.topleft.down.to.point.bottomright.curvepath")
                    .font(compact ? .caption : .subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(compact ? 2 : nil)
                    .accessibilityIdentifier("matchNote")
                if trail.noRoute == true {
                    Button { picking = true } label: {
                        Label(working ? "Adding route…" : "Add route", systemImage: "plus.circle.fill")
                            .font(.headline).frame(maxWidth: .infinity).frame(height: 44)
                            .background(Color.brand, in: Capsule()).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(working)
                    .accessibilityIdentifier("addRoute")
                } else if madeFromPage && !compact {
                    Button { picking = true } label: {
                        Label("Use a GPX file for the route", systemImage: "doc.badge.plus").font(.subheadline.weight(.semibold))
                    }
                    .accessibilityIdentifier("replaceRoute")
                }
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml]) { r in
                guard case .success(let u) = r else { return }
                let scoped = u.startAccessingSecurityScopedResource()
                let data = try? Data(contentsOf: u)
                if scoped { u.stopAccessingSecurityScopedResource() }
                guard let data else { problem = "Switchback couldn't open that file."; return }
                working = true
                Task { @MainActor in
                    problem = await store.attachRoute(data, to: trail)
                    working = false
                }
            }
        }
    }
}
