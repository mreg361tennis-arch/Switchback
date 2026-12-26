import CoreLocation
import MapKit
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

    /// The page's name and figures, and its visible text as hints (park, trails and landmarks its description
    /// names). The hints are used for this one match and never kept.
    func readTrailPage() async -> (AllTrailsPage, TrailMatcher.Hints)? {
        guard let s = try? await view.evaluateJavaScript(Self.readScript) as? String, let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return nil }
        var url = o["url"] ?? ""
        if var c = URLComponents(string: url) { c.query = nil; c.fragment = nil; url = c.string ?? url }
        let text = o["text"] ?? ""
        guard let page = AllTrailsPage.read(url: url, h1: o["h1"] ?? "", title: o["title"] ?? "", description: o["desc"] ?? "", text: text)
        else { return nil }
        // the top of the page: name, park, figures and the description (reviews come later)
        return (page, TrailMatcher.Hints(text: (o["desc"] ?? "") + "\n" + String(text.prefix(3000))))
    }

    func openInSwitchback(store: DataStore, app: AppState) async {
        guard !matching, !exporting else { return }
        matching = true; message = nil; details = nil; offerApp = false
        defer { matching = false }
        guard let read = await readTrailPage() else {
            message = "Switchback couldn't read a trail name on this page. Open a trail's own page, then tap again."
            return
        }
        let (page, h0) = read
        var hints = h0
        // her own export of this hike, imported before: that's AllTrails' route itself
        if let mine = store.exportRoute(for: page.url) {
            store.setMatchNote("Your route from AllTrails' GPX export of \(page.name).", for: mine.id)
            show(mine.id, app: app)
            return
        }
        // where the trail is: the town the page names, else the spot where all the names in its title are found
        // together (our map, Apple's map search, then her web search keys); never the nearest name alone
        var place = await Self.geocode(page.near)
        if place == nil {
            message = "Finding where \(page.name) is…"
            switch await locate(page, store: store) {
            case .one(let p): place = p; message = nil
            case .several(let ps):
                var towns: [String] = []
                for p in ps.prefix(3) { towns.append(await Self.town(p) ?? String(format: "%.3f, %.3f", p.lat, p.lon)) }
                message = "\(page.name) fits more than one place: near \(towns.joined(separator: " and near ")). Move the map to the one you mean, then tap again."
                return
            case .none:
                message = "Switchback couldn't tell where \(page.name) is: the page names no town, and its names weren't found together on our map or in map search. Use GPX puts AllTrails' exact route on a card."
                return
            }
        }
        if let p = place, let a = store.area(at: p) { await store.openArea(a.id) }
        let hits = store.areaNames.filter { !$0.trailId.isEmpty && TrailMatcher.nameScore(page.name, $0.name) >= 0.5 }
        // load the squares holding trails of this name near there (two at most)
        if let p = place {
            var ids: [String] = []
            for h in hits.sorted(by: { Geo.distance(p, $0.coord) < Geo.distance(p, $1.coord) }) where Geo.distance(p, h.coord) <= 40_000 {
                if !h.areaId.isEmpty, !ids.contains(h.areaId) { ids.append(h.areaId) }
                if ids.count == 2 { break }
            }
            for a in ids { await store.openArea(a) }
        }
        let pool = store.matchPool(near: place)
        // an import of hers that fits by name and distance (imported before, or shared with no page known):
        // one fits, it's linked and opened; several, she picks once
        let mine = store.importsFitting(page, near: place)
        if mine.count == 1 {
            store.linkExport(page.url, to: mine[0].id)
            store.setMatchNote("Your route from a GPX file, linked to AllTrails' \(page.name) by name and distance. Unlink it on its page.", for: mine[0].id)
            show(mine[0].id, app: app)
            return
        }
        if mine.count > 1 {
            choicePage = page; choices = Array(mine.prefix(3))
            return
        }

        lastPlace = place
        // checkpoints: public map points (trailheads, springs, summits, caves) the page names, near the hike
        if let p = place { hints.places = store.places.filter { Geo.distance($0.coord, p) <= 25_000 } }
        switch TrailMatcher.decide(page, among: pool, hints: hints) {
        case .sure(let t):
            store.setMatchNote(MatchCheck.note(page, t, how: "our route has AllTrails' name and about its distance", others: pool, land: store.landAreas), for: t.id)
            store.setMatchPage(page, for: t.id)
            if let u = URL(string: page.url) { AllTrailsMatch.pin(u, for: t) }
            show(t.id, app: app)
        case .lengthDiffers(let t):
            store.setMatchNote("Our \(t.name) has AllTrails' name but not its distance, so AllTrails' route may start elsewhere or turn around sooner. "
                               + ProbableRoute.compare(page, t), for: t.id)
            store.setMatchPage(page, for: t.id)
            if let u = URL(string: page.url) { AllTrailsMatch.pin(u, for: t) }
            show(t.id, app: app)
        case .climbDiffers(let t):
            store.setMatchNote("Our \(t.name) has AllTrails' name and distance, but the climb doesn't agree, so it isn't verified as AllTrails' route. "
                               + ProbableRoute.compare(page, t), for: t.id)
            store.setMatchPage(page, for: t.id)
            if let u = URL(string: page.url) { AllTrailsMatch.pin(u, for: t) }
            show(t.id, app: app)
        case .choose(let ts):
            choicePage = page
            choices = ts
        case .none:
            await makeCard(page, place: place, pool: pool, store: store, app: app)
        }
    }

    /// She picked one of the close choices.
    func pick(_ t: Trail, store: DataStore, app: AppState) {
        guard let page = choicePage else { return }
        choices = []; choicePage = nil
        if t.isImported { store.linkExport(page.url, to: t.id) }   // her own route: remembered for this page
        if t.subtitle == "Built to match" {
            // one of the routes built for this page: it becomes the page's card
            var t = t; t.id = "at-" + Self.hashId(page.url)
            store.putCard(t)
            store.setMatchPage(page, for: t.id)
            if let u = URL(string: page.url) { AllTrailsMatch.pin(u, for: t) }
            show(t.id, app: app)
            return
        }
        store.setMatchNote("You picked this as AllTrails' \(page.name). " + ProbableRoute.compare(page, t), for: t.id)
        store.setMatchPage(page, for: t.id)
        if let u = URL(string: page.url) { AllTrailsMatch.pin(u, for: t) }
        show(t.id, app: app)
    }

    /// None of the choices: a new card, as when nothing matched.
    func noneOfThese(store: DataStore, app: AppState) async {
        guard let page = choicePage else { return }
        choices = []; choicePage = nil
        await makeCard(page, place: lastPlace, pool: store.matchPool(near: lastPlace), store: store, app: app, offerBuilt: false)
    }

    /// A new card: a probable route from our trails, else live from OpenStreetMap, else AllTrails' figures and Add route.
    private func makeCard(_ page: AllTrailsPage, place: LonLat?, pool: [Trail], store: DataStore, app: AppState,
                          offerBuilt: Bool = true) async {
        let id = "at-" + Self.hashId(page.url)
        // a card made earlier opens again only if it's where the hike is now placed (an earlier one may be wrong)
        if let old = store.imports.first(where: { $0.id == id }), old.noRoute != true,
           let p = place, Geo.distance(old.start, p) <= 25_000 { show(old.id, app: app); return }
        var card: Trail?
        var liveDown = false
        let near = place ?? pool.first?.start
        // 2. a hike built on our trails to the page's name and figures: one that fits everything is the card,
        // several are a choice, a partial one is only a probable route
        var partial: HikeBuilder.Built?
        if offerBuilt, let p = near, let b = store.matchBuilder(at: p) {
            message = "Building \(page.name) from our trails…"
            let ps = store.places.filter { Geo.distance($0.coord, p) <= 40_000 }
            let land = store.landAreas
            let plain = store.routeBuilder(at: p)
            let built = await Task.detached(priority: .userInitiated) {
                let cut = HikeBuilder.build(page, at: p, places: ps, builder: b, land: land, id: id).map { r in
                    var r = r
                    if let pl = plain, let pcs = r.trail.pieces { r.trail.pieces = pl.renumber(pcs) }   // the data's own edge numbers
                    return r
                }
                // and on the data's own network, so no hike that fit before is lost
                guard let pl = plain, pl !== b else { return cut }
                return HikeBuilder.merge(cut, HikeBuilder.build(page, at: p, places: ps, builder: pl, land: land, id: id))
            }.value
            let fits = built.filter(\.fits)
            if fits.count == 1 { card = fits[0].trail }
            if fits.count > 1 {
                message = nil
                choicePage = page; choices = fits.prefix(3).enumerated().map { i, f in var t = f.trail; t.id = id + "-\(i)"; return t }
                return
            }
            partial = built.first { $0.coverage >= 0.5 }
        }
        // 3. a probable route: to a place the name gives, from our trails, a partly fitting built one, else live
        if card != nil {
        } else if let p = near, let made = ProbableRoute.toNamedPlace(page, places: store.places.filter { Geo.distance($0.coord, p) <= 25_000 },
                                                               trails: pool, builder: store.routeBuilder(at: p), id: id) {
            // part of a longer trail, to a place the name gives ("Fremont Saddle via Peralta")
            card = made.trail
        } else if let made = ProbableRoute.fromOurTrails(page, among: pool, id: id) {
            var t = made.0
            ProbableRoute.label(&t, page: page, from: made.1, live: false)
            card = t
        } else if var t = partial?.trail {
            t.subtitle = "Probable route"
            t.matchNote = (t.matchNote ?? "").replacingOccurrences(of: "Built to match, not verified", with: "Probable route, not verified")
                + " It doesn't fit the page in every way."
            card = t
        } else if let p = place {
            message = "Looking for \(page.name) on OpenStreetMap…"
            switch await LiveOSM.probable(page, near: p, id: id) {
            case .trail(var t):
                ProbableRoute.label(&t, page: page, from: nil, live: true)
                card = t
            case .unavailable: liveDown = true
            case .none: break
            }
        }
        // 3. no route found: AllTrails' figures, and Add route
        if card == nil, let p = place {
            var t = ProbableRoute.noRouteCard(page, at: p, id: id)
            if liveDown {
                t.matchNote = "OpenStreetMap's live lookup isn't available right now, so this card has no route yet. "
                    + "Open the page again later, or use Add route."
            }
            card = t
        }
        guard let t = card else {
            message = "Switchback couldn't tell where \(page.name) is, so it made no card."
            return
        }
        message = nil
        store.putCard(t)
        store.setMatchPage(page, for: t.id)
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

    /// Where the hike is, from the names in its title, found together within a few km.
    func locate(_ page: AllTrailsPage, store: DataStore) async -> HikeLocator.Result {
        let parts = HikeLocator.parts(page.name)
        guard !parts.isEmpty else { return .none }
        let loaded = store.matchPool(near: nil)
        var pts: [[LonLat]] = parts.map { part in
            loaded.filter { HikeLocator.fits(part, $0.name) }.map(\.start)
                + store.places.filter { HikeLocator.fits(part, $0.name) }.map(\.coord)
                + store.areaNames.filter { HikeLocator.fits(part, $0.name) }.map(\.coord)
        }
        var r = HikeLocator.spots(pts)
        if case .one = r { return r }
        // Apple's map search, near the page's park or state
        for (i, part) in parts.enumerated() { pts[i] += await Self.mapSearch(part + (page.region.map { ", \($0)" } ?? "")) }
        r = HikeLocator.spots(pts)
        if case .one = r { return r }
        // her web search keys: the answer's words name trails and places; our map places them; nothing is kept
        let names = Array(Set(loaded.map(\.name) + store.places.map(\.name) + store.areaNames.map(\.name)))
        for text in [await WebLookup.tavily(page), await WebLookup.exa(page)] {
            guard let text else { continue }
            let said = HikeLocator.mentioned(in: text, among: names)
            let at = loaded.filter { said.contains($0.name) }.map(\.start) + store.places.filter { said.contains($0.name) }.map(\.coord)
                + store.areaNames.filter { said.contains($0.name) }.map(\.coord)
            switch r {
            case .several(let ss):
                let near = ss.filter { s in at.contains { Geo.distance($0, s) <= 5_000 } }
                if near.count == 1 { return .one(near[0]) }
            case .none:
                let again = HikeLocator.spots(pts.map { $0 + at })
                if case .one = again { return again }
            case .one: return r
            }
        }
        return r
    }

    /// Apple's map search for a name: a few points, used only to place the hike, never as its route.
    static func mapSearch(_ q: String) async -> [LonLat] {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        guard let res = try? await MKLocalSearch(request: req).start() else { return [] }
        return res.mapItems.prefix(5).compactMap { i in
            let c = i.placemark.coordinate
            return c.latitude == 0 && c.longitude == 0 ? nil : LonLat(c.longitude, c.latitude)
        }
    }

    static func town(_ p: LonLat) async -> String? {
        let pm = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: p.lat, longitude: p.lon)).first
        return pm?.locality ?? pm?.subAdministrativeArea
    }

    static func geocode(_ q: String?) async -> LonLat? {
        guard let q, !q.isEmpty else { return nil }
        guard let l = (try? await CLGeocoder().geocodeAddressString(q))?.first?.location else { return nil }
        return LonLat(l.coordinate.longitude, l.coordinate.latitude)
    }
}

/// Trails with a given name near a place, straight from OpenStreetMap, where we have no area built.
enum LiveOSM {
    /// overpass-api.de is run for the OpenStreetMap community: one small query per card, one retry after a pause.
    static let endpoints = ["https://overpass-api.de/api/interpreter"]

    enum Answer { case trail(Trail), none, unavailable }

    static func probable(_ page: AllTrailsPage, near p: LonLat, id: String) async -> Answer {
        let words = TrailMatcher.tokens(page.name).filter { $0.count >= 4 }.prefix(4)
        guard !words.isEmpty else { return .none }
        let re = words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let q = "[out:json][timeout:25];way[\"highway\"~\"^(path|footway|track|bridleway|steps)$\"][\"name\"~\"\(re)\",i]"
            + "(around:15000,\(p.lat),\(p.lon));out geom;"
        guard let ways = await fetch(q) else { return .unavailable }
        // only ways whose name is mostly words of the page's name ("Dogwood Trail" for "Dogwood Trail", not "Dogwood Ridge")
        let pt = Set(TrailMatcher.tokens(page.name))
        let named = ways.filter { TrailMatcher.covers(pt, $0.name) }.map(\.line)
        let line = ProbableRoute.join(named, near: p)
        guard line.count >= 2, Geo.length(line) > 100 else { return .none }
        let eles = await Terrain.heights(line)
        return ProbableRoute.walk(line, eles, page: page, id: id).map { .trail($0) } ?? .none
    }

    /// nil when no server gave a real answer (busy, down, offline): never read as "no trail there".
    private static func fetch(_ q: String) async -> [(name: String, line: [LonLat])]? {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        let body = ("data=" + (q.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).data(using: .utf8)
        for e in endpoints {
            guard let u = URL(string: e) else { continue }
            for attempt in 0..<2 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 4_000_000_000) }
                var req = URLRequest(url: u, timeoutInterval: 30)
                req.httpMethod = "POST"
                req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.httpBody = body
                guard let (d, r) = try? await URLSession.shared.data(for: req) else { continue }
                let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { if code == 429 || code >= 500 { continue } else { break } }
                // a timed-out or overloaded query comes back 200 with a "remark" and no elements
                guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      let els = o["elements"] as? [[String: Any]], o["remark"] == nil else { continue }
                return els.compactMap { el in
                    guard let name = (el["tags"] as? [String: Any])?["name"] as? String, let g = el["geometry"] as? [[String: Any]] else { return nil }
                    let line = g.compactMap { pt -> LonLat? in
                        guard let lat = (pt["lat"] as? NSNumber)?.doubleValue, let lon = (pt["lon"] as? NSNumber)?.doubleValue else { return nil }
                        return LonLat(lon, lat)
                    }
                    return line.count >= 2 ? (name, line) : nil
                }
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
    @EnvironmentObject var app: AppState
    var trail: Trail
    var compact = false
    @State private var picking = false
    @State private var problem: String?
    @State private var working = false

    private var icon: String {
        let note = store.matchNote(trail) ?? ""
        if trail.noRoute == true { return "exclamationmark.circle" }
        // the tick only for a strict match, or her own GPX route
        return note.hasPrefix("Matched") || note.hasPrefix("Your route") ? "checkmark.circle" : "questionmark.circle"
    }
    /// "Our route · AllTrails says 2.3 mi, 314 ft"
    private func shortLine(_ note: String) -> String {
        let kind = trail.noRoute == true ? "No route yet" : trail.subtitle == "Probable route" ? "Probable route, not verified"
            : trail.subtitle == "Built to match" ? "Built to match, not verified"
            : trail.subtitle?.hasPrefix("Our route to") == true ? "Route to a named place, not verified"
            : note.hasPrefix("Matched") ? "Matched" : note.hasPrefix("Your route") ? "Your GPX route"
            : note.hasPrefix("You picked") ? "Your pick, not verified" : "Our route, not verified"
        guard let p = store.matchPage(trail), !p.figuresLine.isEmpty else { return kind }
        let f = [p.miles.map { String(format: "%.1f mi", $0) }, p.gainFeet.map { "\(Int($0.rounded())) ft" }].compactMap { $0 }
        return kind + " · AllTrails says " + f.joined(separator: ", ")
    }

    var body: some View {
        if let note = store.matchNote(trail) {
            VStack(alignment: .leading, spacing: 8) {
                if compact {
                    // one short line on the map's card; the whole note is on the trail page
                    Label(shortLine(note), systemImage: icon)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityIdentifier("matchNote")
                } else {
                    Label(note, systemImage: icon)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("matchNote")
                }
                if trail.noRoute == true {
                    Button { picking = true } label: {
                        Label(working ? "Adding route…" : "Add route", systemImage: "plus.circle.fill")
                            .font(.headline).frame(maxWidth: .infinity).frame(height: 44)
                            .background(Color.brand, in: Capsule()).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(working)
                    .accessibilityIdentifier("addRoute")
                } else if !compact, !trail.isImported, let page = store.matchPage(trail), let mi = page.miles,
                          abs(trail.lengthM / 1609.344 - mi) >= 0.1 {
                    // our trail at AllTrails' distance: a new card, labeled as a probable route
                    Button {
                        let id = "at-" + AllTrailsBrowser.hashId(page.url)
                        if let t = ProbableRoute.version(of: trail, page: page, id: id) {
                            store.putCard(t)
                            store.setMatchPage(page, for: t.id)
                            if let u = URL(string: page.url) { AllTrailsMatch.pin(u, for: t) }
                            app.tab = .explore
                            app.openTrailId = t.id
                        } else { problem = "Switchback couldn't make that version." }
                    } label: {
                        Label(String(format: "Make a %.1f mi version, as on AllTrails", mi), systemImage: "arrow.uturn.backward")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityIdentifier("makeAllTrailsVersion")
                }
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            }
            .copyPicker(isPresented: $picking, types: [UTType(filenameExtension: "gpx") ?? .xml, .xml]) { urls in
                guard let u = urls.first, let data = try? Data(contentsOf: u) else { problem = "Switchback couldn't open that file."; return }
                working = true
                Task { @MainActor in
                    problem = await store.attachRoute(data, to: trail)
                    working = false
                }
            }
        }
    }
}


/// Two or three of our routes about as likely to be AllTrails' trail: each on the map in its own color, with
/// its figures beside AllTrails', so a doubtful match is never shown as sure.
struct MatchChoiceSheet: View {
    let page: AllTrailsPage
    let choices: [Trail]
    let pick: (Trail) -> Void
    let none: () -> Void
    @Environment(\.dismiss) private var dismiss
    private let colors: [Color] = [.brand, .orange, .purple]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Map {
                    ForEach(Array(choices.prefix(3).enumerated()), id: \.offset) { i, t in
                        MapPolyline(coordinates: t.coords.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
                            .stroke(colors[i], lineWidth: 4)
                        Annotation("", coordinate: CLLocationCoordinate2D(latitude: t.start.lat, longitude: t.start.lon)) {
                            Text("\(i + 1)").font(.caption.weight(.bold)).foregroundStyle(.white)
                                .frame(width: 22, height: 22).background(colors[i], in: Circle())
                        }
                    }
                }
                .mapStyle(.standard(elevation: .realistic))
                .frame(height: 240)
                List {
                    Section {
                        ForEach(Array(choices.prefix(3).enumerated()), id: \.offset) { i, t in
                            Button { pick(t) } label: {
                                HStack(spacing: 12) {
                                    Text("\(i + 1)").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                                        .frame(width: 26, height: 26).background(colors[i], in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(t.name).font(.headline).foregroundStyle(.primary)
                                        Text("\(t.lengthText) · \(Units.feet(t.gainM)) · \(t.routeLabel)")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                        if let p = t.parking?.name, !p.isEmpty {
                                            Text("Starts at \(p)").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    Text("Open").font(.subheadline.weight(.semibold)).foregroundStyle(Color.brand)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("matchChoice\(i + 1)")
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Which one is AllTrails' \(page.name)?").font(.headline).foregroundStyle(.primary).textCase(nil)
                            if !page.figuresLine.isEmpty {
                                Text("AllTrails: \(page.figuresLine)").font(.subheadline).foregroundStyle(.secondary).textCase(nil)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    Section {
                        Button { none() } label: { Label("None of these: make a new card", systemImage: "plus.rectangle.on.rectangle") }
                    }
                }
            }
            .navigationTitle("Pick the route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}

/// Her own web search keys (Tavily first, then Exa), pasted in Settings and kept in the Keychain. Each answer is
/// read once for this one match and dropped (their terms bar keeping it); only names our own map confirms count.
enum WebLookup {
    static func query(_ page: AllTrailsPage) -> String {
        "\(page.name) hike \(page.region ?? "") trailhead and trails"
    }

    static func tavily(_ page: AllTrailsPage) async -> String? {
        guard let key = KeyStore.load(service: KeyStore.tavilyService), let u = URL(string: "https://api.tavily.com/search") else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query(page), "max_results": 5, "include_answer": true, "search_depth": "basic"])
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        let results = (o["results"] as? [[String: Any]] ?? []).compactMap { $0["content"] as? String }
        return ([o["answer"] as? String ?? ""] + results).joined(separator: "\n")
    }

    static func exa(_ page: AllTrailsPage) async -> String? {
        guard let key = KeyStore.load(service: KeyStore.exaService), let u = URL(string: "https://api.exa.ai/search") else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query(page), "numResults": 5,
                                                                   "contents": ["text": ["maxCharacters": 1500]]])
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return (o["results"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
}
