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

    func openInSwitchback(store: DataStore, app: AppState, fresh: Bool = false, picked: (LonLat, String, AllTrailsPage)? = nil) async {
        guard !matching, !exporting else { return }
        matching = true; message = nil; details = nil; offerApp = false
        storeRef = store
        defer { matching = false }
        lookupStarted = Date(); lookup = nil; freshLookup = fresh; webNames = nil; webStartBy = nil; webCache = [:]; lateCheck = nil; webAnswers = []; coordVerdict = nil; webNamesPlaced = nil
        var readNow: (AllTrailsPage, TrailMatcher.Hints)?
        if let pk = picked {
            // her pick: the page she chose it for; its description only if that page is still the one open
            let r = await readTrailPage()
            readNow = (pk.2, r.map { $0.0.url == pk.2.url ? $0.1 : TrailMatcher.Hints(text: "") } ?? TrailMatcher.Hints(text: ""))
        } else {
            readNow = await readTrailPage()
        }
        guard let read = readNow else {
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
        var by = place != nil ? "the page's town, on Apple's map" : ""
        var webUsed = false
        pickedNote = nil; pickedSure = false
        if let pk = picked {
            // she picked the place from places that fit its name (0.7.6): the whole match runs there; the card says so,
            // and stays "Place not verified" unless our route there has AllTrails' name, distance and climb
            place = pk.0; by = "your pick from places that fit its name"; webUsed = true; pickedNote = pk.1
        }
        if place == nil {
            message = "Finding where \(page.name) is…"
            let found = await locate(page, store: store, hints: hints)
            by = found.by; webUsed = found.web
            let webSaid = PlaceReport.web(webAnswers, coords: coordVerdict, namesPlaced: webNamesPlaced)
            switch found.result {
            case .one(let p): place = p; message = nil
            case .several(let ps):
                // her pick opens the card there (0.7.6): the best supported places first, three at most
                var cards: [Trail] = []
                for (i, p) in ps.prefix(PlaceChoice.shown).enumerated() {
                    let town = await Self.town(p) ?? String(format: "%.3f, %.3f", p.lat, p.lon)
                    cards.append(PlaceChoice.card(page, at: p, town: town, index: i, id: "at-" + Self.hashId(page.url)))
                }
                placeChoiceNote = PlaceChoice.note(page, count: ps.count) + " " + webSaid
                placeChoiceBy = found.by
                message = nil
                choicePage = page; choicesAreGuesses = false; choicesArePlaces = true; choices = cards
                return
            case .unconfirmed(let p):
                // her rule: no close match makes a card anyway, here labeled as a place not verified, with no route line
                let t = await Self.town(p) ?? String(format: "%.3f, %.3f", p.lat, p.lon)
                unverifiedCard(page, at: p, town: t, by: found.by, webSaid: webSaid, store: store, app: app)
                return
            case .none:
                // her rule, a card every time (0.7.6): AllTrails' figures, "Place not found", no pin, no route, no
                // directions; Use GPX gives it the exact route. It isn't saved: a card with no place can't go on the
                // map, in lists or downloads until the GPX file gives it one
                message = nil
                notFound = PlaceNotFound(page: page, why: "Its names weren't found together on your map, in the trail-name list or in Apple's map search, and the page names no town. " + webSaid)
                return
            }
        }
        // a second check on the web, when she has it on (Settings › Hike look-up): the map's place stands unless the
        // web points somewhere else where the title's names are also found; then she chooses
        var web = picked != nil ? "not checked: you picked the place" : webUsed ? "placed it" : (webAnswers.isEmpty ? "not checked (switched off)" : PlaceReport.web(webAnswers, coords: coordVerdict, namesPlaced: webNamesPlaced))
        // the card opens before the web check only when the page's town and every name in the title agree on one place;
        // the check then runs behind it, and a late disagreement goes on the card (never a silent change of route)
        let everyHike = UserDefaults.standard.object(forKey: LookupSettings.webEveryHike) as? Bool ?? true
        if !webUsed, everyHike, WebLookup.hasKey, let p = place, by.hasPrefix("the page's town"), townAndTitleAgree(page, at: p, store: store) {
            lateCheck = (page, p)
            web = "checking after the card opened"
        } else if !webUsed, everyHike, let p = place {
            message = "Checking \(page.name) on the web…"
            switch await webSecondCheck(page, at: p, store: store) {
            case .agreed: web = "agreed"
            case .noKey: web = "not checked (no Tavily or Exa key)"
            case .nothing: web = "not checked (no answer, or nothing to compare)"
            case .failedChecks: web = "pointed elsewhere, but that place failed the checks, so the map's place stands"
            case .elsewhere(let q):
                // both places on the choice sheet (0.7.6): her pick runs the match there
                let a = await Self.town(p) ?? String(format: "%.3f, %.3f", p.lat, p.lon), b = await Self.town(q) ?? String(format: "%.3f, %.3f", q.lat, q.lon)
                let id = "at-" + Self.hashId(page.url)
                placeChoiceNote = "The map puts it near \(a), but the web points near \(b), and its names fit both. Pick the one you mean."
                placeChoiceBy = by
                message = nil
                choicePage = page; choicesAreGuesses = false; choicesArePlaces = true
                choices = [PlaceChoice.card(page, at: p, town: a, index: 0, id: id), PlaceChoice.card(page, at: q, town: b, index: 1, id: id)]
                return
            }
            message = nil
        }
        lookup = LookupInfo(by: by, web: web, seconds: 0)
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
            choicePage = page; choicesAreGuesses = false; choices = Array(mine.prefix(3))
            return
        }

        lastPlace = place
        // checkpoints: public map points (trailheads, springs, summits, caves) the page names, near the hike
        if let p = place { hints.places = store.places.filter { Geo.distance($0.coord, p) <= 25_000 } }
        switch TrailMatcher.decide(page, among: pool, hints: hints) {
        case .sure(let t):
            pickedSure = true
            store.setMatchNote(MatchCheck.note(page, t, how: "our route has AllTrails' name and about its distance", others: pool, land: store.landAreas, near: place), for: t.id)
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
            choicePage = page; choicesAreGuesses = false
            choices = ts
        case .none:
            await makeCard(page, place: place, pool: pool, store: store, app: app, hints: hints)
        }
    }

    /// She picked one of the close choices.
    func pick(_ t: Trail, store: DataStore, app: AppState) {
        guard let page = choicePage else { return }
        let guesses = choicesAreGuesses
        if choicesArePlaces {
            // one of several places that fit: the whole match runs there (its route if one fits), as if the page had
            // named that place; the card says she picked it
            let n = choices.count
            choices = []; choicePage = nil; choicesArePlaces = false
            let note = PlaceChoice.pickedNote(town: t.locality, of: n, page: page, by: placeChoiceBy)
            Task { @MainActor in await self.openInSwitchback(store: store, app: app, fresh: true, picked: (t.start, note, page)) }
            return
        }
        choices = []; choicePage = nil; choicesAreGuesses = false
        if t.isImported { store.linkExport(page.url, to: t.id) }   // her own route: remembered for this page
        if t.subtitle == "Built to match" {
            // one of the routes built for this page: it becomes the page's card
            var t = t; t.id = "at-" + Self.hashId(page.url)
            if guesses {
                // picked from best guesses: the card stays a best guess
                t.subtitle = "Probable route"
                t.matchNote = "Best guess, not verified: you picked this loop, but no start is named for \(page.name), so it may not be AllTrails' route. "
                    + (t.matchNote ?? "").replacingOccurrences(of: "Built to match, not verified", with: "Probable route, not verified")
            }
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
        if choicesArePlaces {
            choices = []; choicePage = nil; choicesArePlaces = false
            notFound = PlaceNotFound(page: page, why: "None of the places that fit its name was the one you meant.")
            return
        }
        choices = []; choicePage = nil; choicesAreGuesses = false
        await makeCard(page, place: lastPlace, pool: store.matchPool(near: lastPlace), store: store, app: app, offerBuilt: false)
    }

    /// A new card: a probable route from our trails, else live from OpenStreetMap, else AllTrails' figures and Add route.
    private func makeCard(_ page: AllTrailsPage, place: LonLat?, pool: [Trail], store: DataStore, app: AppState,
                          offerBuilt: Bool = true, hints: TrailMatcher.Hints? = nil) async {
        let id = "at-" + Self.hashId(page.url)
        // a card made earlier opens again only if it's where the hike is now placed (an earlier one may be wrong)
        if !freshLookup, let old = store.imports.first(where: { $0.id == id }), old.noRoute != true,
           let p = place, Geo.distance(old.start, p) <= 25_000 { show(old.id, app: app); return }
        var card: Trail?
        var liveDown = false
        let near = place ?? pool.first?.start
        // 2. a hike built on our trails to the page's name and figures: one that fits everything is the card,
        // several are a choice, a partial one is only a probable route
        var partial: HikeBuilder.Built?
        var figuresOnlyLoop = false   // figures only: a loop with no known start (when Sharon chose that), or no reachable start
        if offerBuilt, let p = near, let b = store.matchBuilder(at: p) {
            message = "Building \(page.name) from our trails…"
            let ps = store.places.filter { Geo.distance($0.coord, p) <= 40_000 }
            let land = store.landAreas
            let plain = store.routeBuilder(at: p)
            func buildWith(_ web: LookupNames?) async -> [HikeBuilder.Built] {
                await Task.detached(priority: .userInitiated) {
                    let cut = HikeBuilder.build(page, at: p, places: ps, builder: b, land: land, id: id, web: web).map { r in
                        var r = r
                        if let pl = plain, let pcs = r.trail.pieces { r.trail.pieces = pl.renumber(pcs) }   // the data's own edge numbers
                        return r
                    }
                    // and on the data's own network, so no hike that fit before is lost
                    guard let pl = plain, pl !== b else { return cut }
                    return HikeBuilder.merge(cut, HikeBuilder.build(page, at: p, places: ps, builder: pl, land: land, id: id, web: web))
                }.value
            }
            var built = await buildWith(webNames)
            // 0.7.5 web step for the start: only when our map (trailheads, car parks, road ends, government points) gives
            // no fitting walk. Tavily basic, then Tavily deeper, then Exa; the whole web part capped at 30 s. The web's point
            // is checked in code and then replaced by our own car park or road end; it is never kept.
            let cap = lookupStarted.addingTimeInterval(WebStartCheck.capSeconds)
            if !built.contains(where: \.fits), WebLookup.hasKey, Date() < cap {
                message = "Searching trail guides…"
                if case .found(let st, let by) = await findStart(page, here: p, builder: b, places: ps, until: cap) {
                    var w = webNames ?? LookupNames()
                    w.start = st
                    webNames = w
                    webStartBy = by
                    built = await buildWith(w)
                }
            } else if built.filter(\.fits).count == 1, !webCache.isEmpty, let mapFit = built.first(where: \.fits),
                      case .found(let st, let by) = await findStart(page, here: p, builder: b, places: ps, until: cap, cachedOnly: true),
                      case .differ = WebStartCheck.compare(ours: mapFit.trail.start, web: st) {
                // the web's checked start is more than 300 m from ours: both are offered, she picks
                var w = webNames ?? LookupNames()
                w.start = st
                let fromWeb = await buildWith(w).filter { $0.fits && Geo.distance($0.trail.start, st) <= 300 }
                if let wf = fromWeb.first {
                    webStartBy = by
                    built = [mapFit, wf]
                }
            }
            // a loop page: only routes that end where they start
            let kept = built.filter { !ProbableRoute.loopBroken(page, $0.trail) }
            let fits = kept.filter { $0.fits }
            if fits.count == 1 { card = fits[0].trail }
            // a loop whose start nobody names: several fits are a choice of best guesses (or, if Sharon chooses
            // figures only for such loops, no route at all)
            let guesses = fits.count > 1 && fits.allSatisfy(\.loopStartUnknown)
            if guesses, HikeBuilder.loopsWithoutStart == .figuresOnly {
                // no choice and no best guess: AllTrails' figures only (handled below with card == nil)
            } else if fits.count > 1 {
                message = nil
                choicesAreGuesses = guesses
                choicePage = page; choices = fits.prefix(3).enumerated().map { i, f in var t = f.trail; t.id = id + "-\(i)"; return t }
                return
            }
            partial = HikeBuilder.bestGuess(kept, near: p, pageGainFeet: page.gainFeet, pageLengthM: page.lengthM)
            if HikeBuilder.loopsWithoutStart == .figuresOnly, kept.contains(where: \.loopStartUnknown) { figuresOnlyLoop = true }
            // the named hike was built but starts where nobody can arrive (no trailhead, car park or road end of ours):
            // AllTrails' figures only, not another guess from the live map
            // the page's text names trails of ours (her rule: a hint only, never shown, kept or sent): a walk on those, as a
            // labeled best guess
            if partial == nil, fits.isEmpty, let h = hints, !h.text.isEmpty {
                let land2 = land
                var g = await Task.detached(priority: .userInitiated) {
                    HikeBuilder.fromDescription(h.text, page: page, at: p, places: ps, builder: b, land: land2, id: id)
                }.value
                if let pl = plain, let pcs = g?.trail.pieces { g?.trail.pieces = pl.renumber(pcs) }
                if g != nil { partial = g }
            }
            if partial == nil, fits.isEmpty, let top = kept.first, top.noReachableStart, top.coverage >= 0.99 { figuresOnlyLoop = true }
        }
        // 3. a probable route: to a place the name gives, from our trails, a partly fitting built one, else live
        if card != nil || figuresOnlyLoop {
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
        // a loop page never gets a line that doesn't come back to its start, whichever way it was made
        var noLoop = false
        if let c = card, ProbableRoute.loopBroken(page, c) { card = nil; noLoop = true }
        // 3. no route found: AllTrails' figures, and Add route
        if card == nil, let p = place {
            var t = ProbableRoute.noRouteCard(page, at: p, id: id)
            if noLoop {
                t.matchNote = "AllTrails lists this hike as a loop, and no loop through its trails was found on our map, so this card "
                    + "has no route. The distance and climb are AllTrails' figures. Add a GPX file to put the route on this card."
            } else if liveDown {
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

    /// A card opened at a place she picked: says so; unless our route there fits by name, distance and climb, it is
    /// "Place not verified" whatever line it has, and Navigate asks first.
    private func markPicked(_ id: String, note: String, sure: Bool, store: DataStore) {
        // a route that fits fully keeps its own note first, so its label reads as matched (0.7.7: it read "Your pick,
        // not verified"); the pick is said after it. Otherwise the pick comes first and the card says not verified
        func joined(_ old: String?) -> String {
            sure ? ((old ?? "") + " " + note + " Our route there has AllTrails' name, distance and climb.").trimmingCharacters(in: .whitespaces)
                 : "Place not verified: " + note + " " + (old ?? "")
        }
        if var c = store.imports.first(where: { $0.id == id }) {
            if !sure { c.subtitle = c.noRoute == true ? "Place not verified" : (c.subtitle ?? "Probable route") }
            c.matchNote = joined(c.matchNote)
            store.putCard(c)
        } else if let t = store.trails.first(where: { $0.id == id }) {
            store.setMatchNote(joined(store.matchNote(t)), for: id)
        }
        if !sure { store.setWebNotice("You picked where this hike is from places that fit its name; it isn't verified. Check where it is before you go.", for: id) }
    }

    /// One spot, but nothing besides its name agreed there: a card with AllTrails' figures, no route line, labeled
    /// "Place not verified" with what the spot rests on; Use GPX puts the exact route on it, and Navigate asks first.
    private func unverifiedCard(_ page: AllTrailsPage, at p: LonLat, town: String, by: String, webSaid: String, store: DataStore, app: AppState) {
        let id = "at-" + Self.hashId(page.url)
        var t = ProbableRoute.noRouteCard(page, at: p, id: id)
        t.subtitle = "Place not verified"
        t.matchNote = "Place not verified: \(page.name) is put near \(town) only by \(by.isEmpty ? "its name" : by); "
            + "nothing else agreed there (no trail of ours with its distance, and no second source). " + webSaid
            + " The distance and climb are AllTrails' figures, and there is no route line. Use GPX puts AllTrails' exact route on this card."
        message = nil
        store.putCard(t)
        store.setMatchPage(page, for: t.id)
        store.setWebNotice("The place of \(page.name) isn't verified: it rests only on \(by.isEmpty ? "its name" : by). Check where it is before you go.", for: t.id)
        lookup = LookupInfo(by: by.isEmpty ? "its name only (not verified)" : by + " (not verified)", web: webSaid, seconds: 0)
        show(t.id, app: app)
    }

    /// Every name in the title is on our map within 15 km of the page's town.
    private func townAndTitleAgree(_ page: AllTrailsPage, at p: LonLat, store: DataStore) -> Bool {
        let parts = HikeLocator.parts(page.name)
        guard !parts.isEmpty else { return false }
        let loaded = store.matchPool(near: p)
        return parts.allSatisfy { part in ours(part, store: store, loaded: loaded).contains { Geo.distance($0, p) <= 15_000 } }
    }

    /// The web check behind an open card: the place, then the start. A disagreement goes at the top of the card and
    /// Navigate asks before starting; the route itself is never changed here.
    private func runLateCheck(_ page: AllTrailsPage, at p: LonLat, cardId: String, store: DataStore) {
        store.webChecking.insert(cardId)
        Task { @MainActor in
            defer { store.webChecking.remove(cardId) }
            switch await webSecondCheck(page, at: p, store: store) {
            case .elsewhere(let q):
                let b = await Self.town(q) ?? String(format: "%.3f, %.3f", q.lat, q.lon)
                store.setWebNotice("The web places \(page.name) near \(b), not here. Check the place before you hike it.", for: cardId)
                return
            default: break
            }
            guard let t = store.trail(cardId), let b = store.matchBuilder(at: t.start) else { return }
            let ps = store.places.filter { Geo.distance($0.coord, p) <= 40_000 }
            if case .found(let st, _) = await findStart(page, here: p, builder: b, places: ps,
                                                        until: Date().addingTimeInterval(WebStartCheck.capSeconds), cachedOnly: true),
               case .differ(let d) = WebStartCheck.compare(ours: t.start, web: st) {
                store.setWebNotice("The web's trailhead is \(Int((d / 1609.344 * 10).rounded()) == 0 ? "\(Int(d)) m" : String(format: "%.1f mi", d / 1609.344)) "
                                   + "from this route's start. Check where to start before you hike it.", for: cardId)
            }
        }
    }

    private func show(_ id: String, app: AppState) {
        message = nil
        if let note = pickedNote, let st = storeRef {
            pickedNote = nil
            markPicked(id, note: note, sure: pickedSure, store: st)
        }
        if let lc = lateCheck, let st = storeRef { lateCheck = nil; runLateCheck(lc.0, at: lc.1, cardId: id, store: st) }
        if var l = lookup {
            l.seconds = Date().timeIntervalSince(lookupStarted)
            if let by = webStartBy { l.web += "; start from the web (\(by)), checked on your map and moved to its car park or road end" }
            LookupInfo.save(l, for: id)
            lookup = nil
        }
        app.openTrailId = id
        app.tab = .explore
    }

    static func hashId(_ s: String) -> String {
        var h: UInt64 = 1469598103934665603
        for c in s.lowercased().utf8 { h = (h ^ UInt64(c)) &* 1099511628211 }
        return String(h, radix: 36)
    }

    /// Where the hike is, from the names in its title, found together within a few km: our map, then Apple's map
    /// search, then her web keys (a model reads only the names their text holds), then, with no web answer, the
    /// model's own names as search terms only. Only points in the page's state count. A spot found by name alone
    /// needs something else to agree: a trail of ours there with the name and about the distance, Apple's search
    /// or the web; otherwise it's unconfirmed. Says what placed it.
    func locate(_ page: AllTrailsPage, store: DataStore, hints: TrailMatcher.Hints? = nil) async -> (result: HikeLocator.Result, by: String, web: Bool) {
        let parts = HikeLocator.parts(page.name)
        guard !parts.isEmpty else { return (.none, "", false) }
        let loaded = store.matchPool(near: nil)
        let stateAt: (LonLat) -> String? = { p in store.area(at: p).map { String($0.id.prefix(2)) } }
        // the name list (0.7.6): every state and the other countries in the search files, other names included, kept to
        // the page's state or country; a source of its own
        let index = TrailSearchStore.shared.index
        // the park the page prints (0.7.7): candidates outside it (with a margin) rank last and never decide when one inside exists
        let park = await Self.parkArea(page, store: store)
        let idxPts: [[LonLat]] = parts.map { park?.keep(index.named($0, region: page.region).map(\.coord)) ?? index.named($0, region: page.region).map(\.coord) }
        let idxAll = idxPts.flatMap { $0 }
        let ourPts = zip(HikeLocator.inState(parts.map { ours($0, store: store, loaded: loaded) }, state: page.region, stateAt: stateAt), idxPts)
            .map { park?.keep($0 + $1) ?? ($0 + $1) }
        let mapOnlyAll = HikeLocator.inState(parts.map { ours($0, store: store, loaded: loaded) }, state: page.region, stateAt: stateAt).flatMap { $0 }
        let mapOnly = park?.keep(mapOnlyAll) ?? mapOnlyAll
        var applePts: [[LonLat]]?
        func apple() async -> [[LonLat]] {
            if let a = applePts { return a }
            var a: [[LonLat]] = []
            for part in parts {
                let pts = await Self.mapSearch(part + (page.park.map { ", \($0)" } ?? "") + (page.region.map { ", \($0)" } ?? ""), state: page.region)
                a.append(park?.keep(pts) ?? pts)
            }
            applePts = a
            return a
        }
        // the page's description (her rule: read on the phone only, never shown, kept or sent): names in it that the name
        // list or our map has near a spot. Support only: never enough on its own.
        let desc = (hints?.text ?? "")
        let titleWords = Set(TrailMatcher.tokens(page.name))
        func namesNear(_ s: LonLat) -> [String] {
            let near = index.trailsNear(s, within: 8_000, limit: 200).map(\.name) + store.places.filter { Geo.distance($0.coord, s) <= 8_000 }.map(\.name)
            return near.filter { n in !Set(TrailMatcher.tokens(n)).isSubset(of: titleWords) }
        }
        // the hike's other candidate places (every point its names are found at, 5 km or more from the spot): names
        // near those prove nothing about the spot
        func elsewhere(_ s: LonLat) -> [String] {
            let all = mapOnly + idxAll + (applePts ?? []).flatMap { $0 }
            var others: [LonLat] = []
            for p in all where Geo.distance(p, s) > 5_000 && !others.contains(where: { Geo.distance($0, p) <= 5_000 }) {
                others.append(p); if others.count == 8 { break }
            }
            return others.flatMap { namesNear($0) }
        }
        // support only (DescriptionSupport): two different specific names near the spot, as whole words, and none
        // found at the other candidate places
        func describedNear(_ s: LonLat) -> Bool {
            guard !desc.isEmpty else { return false }
            return DescriptionSupport.supports(desc, near: namesNear(s), elsewhere: elsewhere(s), title: page.name)
        }
        func describedCount(_ s: LonLat) -> Int {
            desc.isEmpty ? 0 : DescriptionSupport.names(in: desc, near: namesNear(s), elsewhere: [], title: page.name).count
        }
        // enough to trust a spot: one of our trails with the name and distance, or independent sources agreeing
        // (PlaceAgreement): our map and the name list are one source, both being OpenStreetMap; Apple and the web are
        // others; a title naming two or more places found together, or the description's names, only support one.
        // Returns what agreed, in words, or nil.
        func trusted(_ s: LonLat, web: [LonLat] = []) async -> String? {
            if let pk = park, !pk.contains(s) { return nil }   // outside the page's park: never sure
            if HikeLocator.trailFits(page, at: s, trails: loaded) { return "your map: a trail with this name and distance" }
            let ap = await apple().flatMap { $0 }
            // 5 km, not 10: a town a few miles off (Lake Louise for Moraine Lake) must not pass for the trail
            let osm = HikeLocator.agrees(s, mapOnly, within: 5_000) || HikeLocator.agrees(s, idxAll, within: 5_000)
            return PlaceAgreement.trusted(osm: osm, apple: HikeLocator.agrees(s, ap, within: 5_000),
                                          web: HikeLocator.agrees(s, web, within: 5_000), described: describedNear(s),
                                          titleParts: parts.count).map(PlaceAgreement.said)
        }
        // several places: the best supported first (OpenStreetMap, Apple, the web agreeing there), for her to pick
        func ranked(_ ps: [LonLat], web: [LonLat] = []) async -> [LonLat] {
            let ap = await apple().flatMap { $0 }
            let osmPts = mapOnly + idxAll
            // sources agreeing first; the description's names only break ties
            let score = ps.map { p in [osmPts, ap, web].filter { HikeLocator.agrees(p, $0, within: 5_000) }.count * 100 + min(describedCount(p), 99) }
            // inside the page's park first, whatever else agrees
            let inPark = ps.map { park?.contains($0) ?? true }
            return ps.indices.sorted { inPark[$0] != inPark[$1] ? inPark[$0] : score[$0] != score[$1] ? score[$0] > score[$1] : $0 < $1 }.map { ps[$0] }
        }
        var pending: LonLat?
        var pendingBy = ""
        // 1. our map and the name list
        var r = HikeLocator.spots(ourPts)
        if case .one(let s) = r {
            if HikeLocator.trailFits(page, at: s, trails: loaded) { return (r, "your map: a trail with this name and distance", false) }
            if let by = await trusted(s) { return (r, by, false) }
            pending = s; pendingBy = HikeLocator.agrees(s, idxAll) ? "the trail-name list" : "your map"
        }
        // 2. Apple's map search, near the page's park or state
        let pts = zip(ourPts, await apple()).map { $0 + $1 }
        r = HikeLocator.spots(pts)
        if case .one(let s) = r, pending == nil || Geo.distance(s, pending!) > 5_000 {
            if let by = await trusted(s) { return (r, by, false) }
            if pending == nil { pending = s; pendingBy = "Apple's map search" }
        }
        // 3. her web search keys: coordinates the results print (two sites, or one with the name list or map), then the
        // names a model pulls from the text; nothing is kept
        var answered = false
        let cap = lookupStarted.addingTimeInterval(WebStartCheck.capSeconds)
        let anchors = idxAll + ourPts.flatMap { $0 } + (applePts ?? []).flatMap { $0 }
        for src in ["Tavily", "Exa"] {
            // one search and one read serve both placing the hike and its start (WebStartFlow reuses them)
            guard let f = await webFetch(src, page: page, until: cap), !f.results.isEmpty else { continue }
            answered = true
            // printed coordinates, in the page's state or country (checked on Apple's map for a point outside our squares)
            let sights = WebCoords.sightings(f.results)
            let verdicts = WebCoords.verdict(sights, anchors: anchors)
            var agreed: [(LonLat, [String])] = []
            for v in verdicts { if case .agreed(let p, let sites) = v, await inRegion(p, page: page, stateAt: stateAt) { agreed.append((p, sites)) } }
            if let pk = park, agreed.contains(where: { pk.contains($0.0) }) { agreed = agreed.filter { pk.contains($0.0) } }
            coordVerdict = agreed.first.map { .agreed($0.0, sites: $0.1) } ?? verdicts.first(where: { if case .disagreed = $0 { return true }; return false }) ?? .none
            var at: [LonLat] = []
            if agreed.isEmpty {
                let text = f.results.map(\.text).joined(separator: "\n")
                at = await webPoints(text, answer: f.answer, page: page, store: store, loaded: loaded, stateAt: stateAt)
                webNamesPlaced = !at.isEmpty
            }
            switch WebPlacing.decide(agreed: agreed, namePoints: at, pending: pending) {
            case .byCoords(let p, let sites):
                let how = sites.count >= 2 ? "coordinates printed on \(sites.joined(separator: " and ")) (\(src))" : "coordinates printed on \(sites[0]) (\(src)), near the trail-name list's place"
                // printed coordinates make the place sure only when they are the start (0.7.7): a page calls the point the
                // trailhead, parking or start, or our map has a trailhead or parking there, or the walk is so short that start
                // and destination are one place. Otherwise the point may be the lake, summit or hut the walk goes to.
                let atTrailhead = store.places.contains { ($0.kind == "trailhead" || $0.kind == "parking") && Geo.distance($0.coord, p) <= 300 }
                if WebCoords.tiedToStart(p, sights) || atTrailhead || WebCoords.isShort(page) { return (.one(p), how, true) }
                return (.unconfirmed(p), how + "; possibly where the hike goes, not where it starts", true)
            case .several(let ps): return (.several(await ranked(ps, web: ps)), "", true)
            case .confirmed(let p): return (.one(p), "\(pendingBy), confirmed on the web (\(src))", true)
            case .unsettled: break
            }
            switch r {
            case .several(let ss):
                let near = ss.filter { s in at.contains { Geo.distance($0, s) <= 5_000 } }
                if near.count == 1, let by = await trusted(near[0], web: at) { return (.one(near[0]), by + " (\(src))", true) }
            case .none:
                if case .one(let c) = HikeLocator.spots(pts.map { $0 + at }), let by = await trusted(c, web: at) {
                    return (.one(c), by + " (\(src))", true)
                }
            default: break
            }
        }
        // 4. no web answer: the model's own names, only as search terms; the title must still be found at that spot,
        // the spot has to pass the same test, and two such spots are hers to choose
        if !answered, pending == nil, let names = await WebNames.recall(page) {
            var cands: [LonLat] = []
            for n in names.all {
                cands += ours(n, store: store, loaded: loaded)
                cands += await Self.mapSearch(n + (page.region.map { ", \($0)" } ?? ""), state: page.region)
            }
            switch HikeLocator.confirmAt(cands, parts: pts) {
            case .one(let c):
                if let by = await trusted(c) { return (.one(c), "the AI's search terms, checked by " + by, false) }
                pending = c; pendingBy = "the AI's search terms"
            case .several(let cs): return (.several(await ranked(cs)), "", false)
            default: break
            }
        }
        if let p = pending { return (.unconfirmed(p), pendingBy, answered) }
        if case .several(let ps) = r { return (.several(await ranked(ps)), "", answered) }
        return (r, "", answered)
    }

    /// A web point lies where the page says the hike is: in the page's US state (our squares, else Apple's map), or in
    /// its country.
    private func inRegion(_ p: LonLat, page: AllTrailsPage, stateAt: (LonLat) -> String?) async -> Bool {
        guard let want = page.region, !want.isEmpty else { return true }
        if USState.code(want) != nil, let s = stateAt(p) { return USState.code(s) == USState.code(want) }
        guard let pm = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: p.lat, longitude: p.lon)).first else { return false }
        if USState.code(want) != nil { return USState.code(pm.administrativeArea) == USState.code(want) }
        return PlaceRegion.matches(page: want, place: pm.country ?? "") || (pm.administrativeArea ?? "").lowercased() == want.lowercased()
    }

    /// Where a name is on our map: loaded trails, map places and the name list.
    private func ours(_ name: String, store: DataStore, loaded: [Trail]) -> [LonLat] {
        loaded.filter { HikeLocator.fits(name, $0.name) }.map(\.start)
            + store.places.filter { HikeLocator.fits(name, $0.name) }.map(\.coord)
            + store.areaNames.filter { HikeLocator.fits(name, $0.name) }.map(\.coord)
    }

    /// The places a web answer's text names, placed on our map (and Apple's for a trailhead it names), in the
    /// page's state only.
    private func webPoints(_ text: String, answer: String?, page: AllTrailsPage, store: DataStore, loaded: [Trail],
                           stateAt: @escaping (LonLat) -> String?) async -> [LonLat] {
        func mine(_ ps: [LonLat]) -> [LonLat] { HikeLocator.inState([ps], state: page.region, stateAt: stateAt)[0] }
        var at: [LonLat] = []
        if let n = answer.flatMap({ LookupNames.parse($0, sourceText: text) }) {
            webNames = n
            for name in n.trails + [n.trailhead].compactMap({ $0 }) { at += mine(ours(name, store: store, loaded: loaded)) }
            // a town the text names no longer counts (0.7.6): a town a few miles off isn't where the trail is
            for name in [n.trailhead].compactMap({ $0 }) {
                at += await Self.mapSearch(name + (page.region.map { ", \($0)" } ?? ""), state: page.region)
            }
            if !at.isEmpty { return at }
        }
        // the model didn't answer: the names of ours the text mentions
        let names = Array(Set(loaded.map(\.name) + store.places.map(\.name) + store.areaNames.map(\.name)))
        let said = Set(HikeLocator.mentioned(in: text, among: names))
        return mine(loaded.filter { said.contains($0.name) }.map(\.start) + store.places.filter { said.contains($0.name) }.map(\.coord)
            + store.areaNames.filter { said.contains($0.name) }.map(\.coord))
    }

    enum SecondCheck { case agreed, elsewhere(LonLat), failedChecks, nothing, noKey }

    /// One search per source per look-up, read once: placing the hike, the second check and the start all use it.
    func webFetch(_ src: String, page: AllTrailsPage, until: Date) async -> (results: [WebResult], answer: String?)? {
        if let c = webCache[src] { return c }
        guard Date() < until else {
            if !webAnswers.contains(where: { $0.0 == src }) { webAnswers.append((src, WebLookup.hasKey(src) ? .late : .noKey)) }
            return nil
        }
        let call: WebLookup.Call
        switch src {
        case "Tavily": call = await WebLookup.tavilyStart(page, depth: "basic", until: until)
        case "Tavily, deeper search": call = await WebLookup.tavilyStart(page, depth: "advanced", until: until)
        default: call = await WebLookup.exaStart(page, until: until)
        }
        webAnswers.removeAll { $0.0 == src }
        webAnswers.append((src, call.answer))
        guard let r = call.results else { return nil }
        let a = r.isEmpty || Date() >= until ? nil : await WebNames.readStart(r, page: page, until: until)
        webCache[src] = (r, a)
        return (r, a)
    }

    /// The web's start: Tavily basic, then deeper only if basic gave no usable point, then Exa; searches done for
    /// placing are reused. The start is our own car park or road end by the web's checked point.
    func findStart(_ page: AllTrailsPage, here: LonLat, builder: RouteBuilder, places: [Place], until: Date, cachedOnly: Bool = false) async -> WebOutcome {
        let srcs = ["Tavily", "Tavily, deeper search", "Exa"].filter { !cachedOnly || webCache[$0] != nil }
        return await WebStartFlow.run(tries: srcs.map { s in (s, { await self.webFetch(s, page: page, until: until) }) },
                                      hasKey: WebLookup.hasKey, until: until) { p in
            WebStartCheck.ourStart(for: p, page: page, here: here, builder: builder, places: places)
        }
    }

    /// The web as a second check on a place the map gave: Tavily, Exa if Tavily fails. Offline or failing, the
    /// map's answer stands.
    func webSecondCheck(_ page: AllTrailsPage, at p: LonLat, store: DataStore) async -> SecondCheck {
        guard WebLookup.hasKey else { return .noKey }
        let cap = Date().addingTimeInterval(WebStartCheck.capSeconds)
        var f = await webFetch("Tavily", page: page, until: cap)
        if f?.results.isEmpty ?? true { f = await webFetch("Exa", page: page, until: cap) }
        guard let got = f, !got.results.isEmpty else { return .nothing }
        let text = got.results.map(\.text).joined(separator: "\n")
        let loaded = store.matchPool(near: nil)
        let stateAt: (LonLat) -> String? = { q in store.area(at: q).map { String($0.id.prefix(2)) } }
        let web = await webPoints(text, answer: got.answer, page: page, store: store, loaded: loaded, stateAt: stateAt)
        switch HikeLocator.webCheck(p, web: web) {
        case .agreed: return .agreed
        case .nothing: return .nothing
        case .elsewhere(let ws):
            // only where every part of the title is also found does the web's place count
            let pts = HikeLocator.inState(HikeLocator.parts(page.name).map { ours($0, store: store, loaded: loaded) },
                                          state: page.region, stateAt: stateAt)
            // the web's place counts only where the title is found and something besides the web agrees there
            guard case .one(let q) = HikeLocator.confirmAt(ws, parts: pts), Geo.distance(q, p) > 10_000 else { return .failedChecks }
            var ap: [LonLat] = []
            for part in HikeLocator.parts(page.name) { ap += await Self.mapSearch(part + (page.region.map { ", \($0)" } ?? ""), state: page.region) }
            if HikeLocator.trailFits(page, at: q, trails: loaded) || HikeLocator.agrees(q, ap) { return .elsewhere(q) }
            return .failedChecks
        }
    }

    /// Apple's map search for a name: a few points, used only to place the hike, never as its route. With a state,
    /// only results in that state.
    static func mapSearch(_ q: String, state: String? = nil) async -> [LonLat] {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        guard let res = try? await MKLocalSearch(request: req).start() else { return [] }
        let want = USState.code(state)
        return res.mapItems.prefix(5).compactMap { i in
            let c = i.placemark.coordinate, pm = i.placemark
            if c.latitude == 0 && c.longitude == 0 { return nil }
            if let w = want, USState.code(pm.administrativeArea) != w { return nil }
            // outside the US: the page's province, region or country (0.7.6); a bare town or region never counts
            if want == nil, let st = state, PlaceRegion.country(ofPage: st) != nil,
               !PlaceRegion.matches(page: st, place: pm.administrativeArea ?? "") && !PlaceRegion.matches(page: st, place: pm.country ?? "") { return nil }
            if PlaceKind.isOnlyAPlace(name: i.name, locality: pm.locality, subArea: pm.subAdministrativeArea, area: pm.administrativeArea, country: pm.country) { return nil }
            return LonLat(c.longitude, c.latitude)
        }
    }

    /// The park the page prints, from our own sources: a park in the loaded squares with that name, then Apple's map
    /// search (its circle). nil when there's no park name or it can't be found: placing then works as before.
    static func parkArea(_ page: AllTrailsPage, store: DataStore) async -> ParkArea? {
        guard let name = page.park, !name.isEmpty else { return nil }
        let key = Set(TrailMatcher.tokens(name))
        if let p = store.parks.first(where: { Set(TrailMatcher.tokens($0.name)) == key }), p.bbox.count == 4 {
            return ParkArea(name: name, bbox: p.bbox, by: "your map")
        }
        // the trail-name list: a park with two or more trails has an entry, boxed around all its trails
        if let h = TrailSearchStore.shared.index.named(name, region: page.region)
            .first(where: { $0.placeKind == "Park" && Set(TrailMatcher.tokens($0.name)) == key && $0.box.count == 4 }) {
            return ParkArea(name: name, bbox: h.box, by: "the trail-name list")
        }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = name + (page.region.map { ", \($0)" } ?? "")
        guard let res = try? await MKLocalSearch(request: req).start() else { return nil }
        for i in res.mapItems.prefix(5) {
            guard let n = i.name, Set(TrailMatcher.tokens(n)) == key else { continue }
            let c = i.placemark.coordinate
            let r = (i.placemark.region as? CLCircularRegion)?.radius ?? 25_000
            return ParkArea(name: name, bbox: ParkArea.box(LonLat(c.longitude, c.latitude), radiusM: min(max(r, 3_000), 150_000)), by: "Apple's map search")
        }
        return nil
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

    /// The trail ways (or a hiking route's ways) with exactly this name in a box, for a search result outside our squares.
    /// nil when no server gave a real answer.
    static func named(_ name: String, box b: [Double], route: Bool) async -> [[LonLat]]? {
        // a regex inside an Overpass string: its backslashes doubled, its quotes escaped
        let esc = NSRegularExpression.escapedPattern(for: name).replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let n = "^" + esc + "$"
        let bb = "(\(b[1]),\(b[0]),\(b[3]),\(b[2]))"
        let q = "[out:json][timeout:25];(way[\"highway\"~\"^(path|footway|track|bridleway|steps)$\"][\"name\"~\"\(n)\",i]\(bb);"
            + (route ? "relation[\"route\"~\"^(hiking|foot)$\"][\"name\"~\"\(n)\",i]\(bb);way(r)\(bb);" : "") + ");out geom;"
        return await fetch(q, anyName: true).map { $0.map(\.line) }
    }

    /// nil when no server gave a real answer (busy, down, offline): never read as "no trail there".
    private static func fetch(_ q: String, anyName: Bool = false) async -> [(name: String, line: [LonLat])]? {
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
                    guard let g = el["geometry"] as? [[String: Any]] else { return nil }
                    guard let name = (el["tags"] as? [String: Any])?["name"] as? String ?? (anyName ? "" : nil) else { return nil }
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
        let kind = note.hasPrefix("Place not verified") ? "Your pick, place not verified" : trail.noRoute == true ? "No route yet" : trail.subtitle == "Probable route" ? "Probable route, not verified"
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
                if let w = store.webNotice(trail) {
                    Label(w, systemImage: "exclamationmark.triangle.fill")
                        .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("webNotice")
                } else if store.webChecking.contains(trail.id) {
                    Label("Web check still running", systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("webChecking")
                }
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
    var guesses = false
    /// several places fit the hike's name (0.7.6): each choice is a place, labeled with its town
    var placesNote: String? = nil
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
                                        if placesNote != nil, let town = t.locality {
                                            Text("Near \(town)").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                        } else if let p = t.parking?.name, !p.isEmpty {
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
                            Text(placesNote != nil ? "Where is AllTrails' \(page.name)?" : guesses ? "Best guesses for AllTrails' \(page.name)" : "Which one is AllTrails' \(page.name)?")
                                .font(.headline).foregroundStyle(.primary).textCase(nil)
                            if let n = placesNote {
                                Text(n).font(.subheadline).foregroundStyle(.secondary).textCase(nil)
                            }
                            if guesses {
                                Text("No start is named for this loop, so none of these may be right.")
                                    .font(.subheadline).foregroundStyle(.orange).textCase(nil)
                            }
                            if !page.figuresLine.isEmpty {
                                Text("AllTrails: \(page.figuresLine)").font(.subheadline).foregroundStyle(.secondary).textCase(nil)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    Section {
                        Button { none() } label: {
                            Label(placesNote != nil ? "None of these places" : "None of these: make a new card", systemImage: "plus.rectangle.on.rectangle")
                        }
                        .accessibilityIdentifier("matchChoiceNone")
                    }
                }
            }
            .navigationTitle(placesNote != nil ? "Pick the place" : "Pick the route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}

/// Her own web search keys (Tavily first, then Exa), pasted in Settings and kept in the Keychain. Each answer is
/// read once for this one match and dropped (their terms bar keeping it); only names our own map confirms count.
enum WebLookup {
    static var hasKey: Bool { KeyStore.load(service: KeyStore.tavilyService) != nil || KeyStore.load(service: KeyStore.exaService) != nil }
    static func hasKey(_ src: String) -> Bool {
        KeyStore.load(service: src.hasPrefix("Tavily") ? KeyStore.tavilyService : KeyStore.exaService) != nil
    }

    /// "Spur Cross, Metate, Boca Grande, and Dragonfly Loop, Cave Creek, Arizona: 4.9 mile loop hike. Trailhead, parking,
    /// and order of trails walked". Only the page's name, its town and state, distance and type: never its description.
    static func query(_ page: AllTrailsPage) -> String {
        var q = page.name
        for part in [page.park, page.near, page.region].compactMap({ $0 }) where !part.isEmpty && !q.localizedCaseInsensitiveContains(part) { q += ", " + part }
        let type = page.routeType.map { $0 == "Out & back" ? "out-and-back" : $0.lowercased() } ?? ""
        let len = page.miles.map { String(format: "%.1f mile ", $0) } ?? ""
        return q + ": \(len)\(type.isEmpty ? "" : type + " ")hike. Trailhead, parking, and order of trails walked"
    }

    /// Land managers first (their pages name trailheads and trails as signed); a general search when they say nothing.
    static let managers = ["nps.gov", "fs.usda.gov", "blm.gov", "usgs.gov", "recreation.gov", "azstateparks.com", "mostateparks.com",
                           "stateparks.utah.gov", "mdc.mo.gov", "maricopacountyparks.net", "pima.gov", "stlouiscountymo.gov"]

    /// The start search (0.7.5): the main trail's name, the town or park and state, "trailhead parking GPS coordinates".
    /// Quotes only around a single name; climb stays out of the search (it goes to the reading step).
    static func startQuery(_ page: AllTrailsPage) -> String {
        var main = page.name
        if let r = main.range(of: #"\s+via\s+"#, options: [.regularExpression, .caseInsensitive]) { main = String(main[..<r.lowerBound]) }
        let combined = main.range(of: #"(,|\band\b|\bto\b|&)"#, options: [.regularExpression, .caseInsensitive]) != nil
        var q = combined ? main : "\"\(main)\""
        for part in [page.park, page.near, page.region].compactMap({ $0 }) where !part.isEmpty && !q.localizedCaseInsensitiveContains(part) { q += " " + part }
        return q + " trailhead parking GPS coordinates"
    }

    /// What a search call gave: its results (nil when it gave none) and what happened, for the message and card.
    typealias Call = (results: [WebResult]?, answer: WebAnswer)

    /// The answer's status: the key turned down, out of searches, late, failed, or results.
    static func status(_ r: URLResponse?, error: Bool) -> WebAnswer? {
        WebAnswer.from(status: (r as? HTTPURLResponse)?.statusCode, error: error)
    }

    static func tavilyStart(_ page: AllTrailsPage, depth: String, until: Date) async -> Call {
        guard let key = KeyStore.load(service: KeyStore.tavilyService), let u = URL(string: "https://api.tavily.com/search") else { return (nil, .noKey) }
        guard until.timeIntervalSinceNow > 1 else { return (nil, .late) }
        var req = URLRequest(url: u, timeoutInterval: max(3, until.timeIntervalSinceNow))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": startQuery(page), "max_results": 5, "search_depth": depth,
                                                                   "include_raw_content": false, "exclude_domains": ["alltrails.com"]])
        let got = try? await URLSession.shared.data(for: req)
        if let bad = status(got?.1, error: got == nil) { return (nil, bad) }
        guard let d = got?.0, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return (nil, .failed(200)) }
        let res = (o["results"] as? [[String: Any]] ?? []).compactMap { x -> WebResult? in
            guard let url = x["url"] as? String, let t = x["content"] as? String, !url.lowercased().contains("alltrails.") else { return nil }
            return WebResult(url: url, text: t)
        }
        return (res, .results(res.count))
    }

    static func exaStart(_ page: AllTrailsPage, until: Date) async -> Call {
        guard let key = KeyStore.load(service: KeyStore.exaService), let u = URL(string: "https://api.exa.ai/search") else { return (nil, .noKey) }
        guard until.timeIntervalSinceNow > 1 else { return (nil, .late) }
        var req = URLRequest(url: u, timeoutInterval: max(3, until.timeIntervalSinceNow))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": startQuery(page), "numResults": 5, "excludeDomains": ["alltrails.com"],
                                                                   "contents": ["text": ["maxCharacters": 1500]]])
        let got = try? await URLSession.shared.data(for: req)
        if let bad = status(got?.1, error: got == nil) { return (nil, bad) }
        guard let d = got?.0, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return (nil, .failed(200)) }
        let res = (o["results"] as? [[String: Any]] ?? []).compactMap { x -> WebResult? in
            guard let url = x["url"] as? String, let t = x["text"] as? String, !url.lowercased().contains("alltrails.") else { return nil }
            return WebResult(url: url, text: t)
        }
        return (res, .results(res.count))
    }

    static func tavily(_ page: AllTrailsPage) async -> String? {
        guard let key = KeyStore.load(service: KeyStore.tavilyService), let u = URL(string: "https://api.tavily.com/search") else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        func ask(_ domains: [String]?) async -> [String]? {
            var body: [String: Any] = ["query": query(page), "max_results": 5, "include_answer": domains == nil, "search_depth": "basic"]
            if let domains { body["include_domains"] = domains }
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            let results = (o["results"] as? [[String: Any]] ?? []).compactMap { $0["content"] as? String }
            return [o["answer"] as? String ?? ""].filter { !$0.isEmpty } + results
        }
        // one credit each: the land managers' pages, then the whole web only when they don't mention the hike's name
        let words = Set(TrailMatcher.tokens(page.name).filter { $0.count >= 4 && !["trail", "loop", "hike"].contains($0) })
        if let m = await ask(managers), m.contains(where: { r in words.contains { r.lowercased().contains($0) } }) {
            return m.joined(separator: "\n")
        }
        return await ask(nil)?.joined(separator: "\n")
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


/// Settings › Hike look-up switches.
enum LookupSettings {
    /// on: the web checks every new hike's place when online, even when the map found one spot
    static let webEveryHike = "lookupWebEveryHike"
    /// on: the card's small line on what placed the hike, whether the web agreed and the seconds taken
    static let showDetails = "lookupShowDetails"
}

/// How a hike from an AllTrails page was placed: what placed it, what the web said, seconds taken. Kept per card,
/// on this phone; never the search text.
struct LookupInfo: Codable, Equatable {
    var by: String
    var web: String
    var seconds: Double

    var line: String { "Placed by \(by.isEmpty ? "the page" : by), \(String(format: "%.1f", seconds)) s" }
    var detail: String {
        "What placed it: \(by.isEmpty ? "the page" : by).\nThe web: \(web).\nLook-up took \(String(format: "%.1f", seconds)) seconds."
    }

    private static let key = "lookupInfo"
    static func save(_ l: LookupInfo, for id: String) {
        var d = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        d[id] = try? JSONEncoder().encode(l)
        UserDefaults.standard.set(d, forKey: key)
    }
    static func load(for t: Trail) -> LookupInfo? {
        let id = t.isReversed ? String(t.id.dropLast(Trail.reverseSuffix.count)) : t.id
        return ((UserDefaults.standard.dictionary(forKey: key) as? [String: Data])?[id]).flatMap { try? JSONDecoder().decode(LookupInfo.self, from: $0) }
    }
}

/// Her OpenRouter model, as a reader: it pulls names out of web results (it has no web of its own and can
/// make things up, so a name counts only if the text holds it). With no web answer, its own names are only search
/// terms. A short wait; no key, a timeout or an unreadable answer means going on without it.
enum WebNames {
    static var model: String {
        let m = UserDefaults.standard.string(forKey: "summaryModel") ?? ""
        return m.isEmpty ? OpenRouter.defaultModel : m
    }

    static func read(_ text: String, page: AllTrailsPage) async -> LookupNames? {
        let prompt = """
        Below are web search results about the hike "\(page.name)"\(page.region.map { " in \($0)" } ?? ""). Using ONLY the text below, \
        reply with JSON only: {"town": string or null, "trailhead": string or null, "trails": [strings]}. town is the town or area \
        the hike is near, trailhead is the name of the trailhead or parking area it starts from, trails are the names of the trails \
        it uses, in the order they are walked from the trailhead. \
        Copy names exactly as the text writes them. If the text doesn't say, use null or an empty list. No coordinates.

        TEXT:
        \(text.prefix(8_000))
        """
        guard let a = await ask(prompt) else { return nil }
        return LookupNames.parse(a, sourceText: text)
    }

    /// The start reading (Sharon's prompt of Dec 27, with the changes she was told): one read returns the names and
    /// the trailhead's parking point as the results write it. Code then checks the numbers against that result's text.
    static func readStart(_ results: [WebResult], page: AllTrailsPage, until: Date) async -> String? {
        let res = results.enumerated().map { i, r in "[\(i + 1)] \(r.url)\n\(r.text.prefix(1500))" }.joined(separator: "\n\n")
        let prompt = """
        You are a strict extractor for a hiking app. Find the trailhead parking coordinates for this hike in the search \
        results below, and the names around it.
        TARGET: name "\(page.name)"; area \([page.near, page.region].compactMap { $0 }.joined(separator: ", ")); \
        distance \(page.miles.map { String(format: "%.1f mi", $0) } ?? "unknown"); climb \(page.gainFeet.map { "\(Int($0)) ft" } ?? "unknown"); \
        type \(page.routeType ?? "unknown").
        RULES:
        1. The result must be about this hike: the name and the area must match. Distance and climb only break ties \
        between results (sites give one-way or other versions), never a reason to reject.
        2. Only coordinates the text labels as the trailhead, parking area, access point or start. Never a summit, \
        viewpoint, waterfall, visitor center (unless it is the trailhead) or the middle of a park.
        3. Only numbers that appear in the text exactly (decimal degrees, or degrees-minutes-seconds converted from \
        numbers in the text). Never estimate, average or recall coordinates.
        4. Do not rank sources: an official page can be wrong. Prefer a point two results agree on. If results give \
        different start points for this hike, give the best-supported one and list each other in "others".
        5. If no labeled trailhead or parking coordinates appear, or the result may be another hike, status NOT_FOUND \
        with null coordinates. Null is a success; a guess is a failure.
        Reply with JSON only: {"status": "FOUND" or "NOT_FOUND", "latitude": number or null, "longitude": number or null, \
        "location_type": "trailhead_parking" or "trailhead_sign" or "road_access" or null, "source_url": string or null, \
        "town": string or null, "trailhead": string or null, "trails": [strings in walking order], "verification_note": \
        "one sentence quoting the matching text", "others": [{"latitude": number, "longitude": number, "source_url": string}]}
        RESULTS:
        \(res.prefix(9_000))
        """
        return await ask(prompt, maxTokens: 400, until: until)
    }

    static func recall(_ page: AllTrailsPage) async -> LookupNames? {
        let prompt = """
        For the hike "\(page.name)"\(page.region.map { " in \($0)" } ?? ""), reply with JSON only: {"town": string or null, \
        "trailhead": string or null, "trails": [strings]}: the town or area it is near, the trailhead it starts from and the trails \
        it uses. Use null or an empty list for anything you are not sure of. No coordinates.
        """
        guard let a = await ask(prompt) else { return nil }
        return LookupNames.parse(a, sourceText: nil)
    }

    private static func ask(_ prompt: String, maxTokens: Int = 200, until: Date? = nil) async -> String? {
        guard let key = KeyStore.load(), let u = URL(string: "https://openrouter.ai/api/v1/chat/completions") else { return nil }
        var req = URLRequest(url: u, timeoutInterval: until.map { max(3, min(15, $0.timeIntervalSinceNow)) } ?? 12)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Switchback", forHTTPHeaderField: "X-Title")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "messages": [["role": "user", "content": prompt]],
                                                                   "temperature": 0, "max_tokens": maxTokens, "reasoning": ["enabled": false]])
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return ((o["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
    }
}

/// No place found for a hike (0.7.6): a card with AllTrails' figures, "Place not found", no pin, no route and no
/// directions. Kept only while open: a card with no place can't go on the map, in lists or downloads, so it is saved
/// only once a GPX file gives it its route.
struct PlaceNotFound: Identifiable {
    let page: AllTrailsPage
    let why: String
    var id: String { page.url }
}

struct PlaceNotFoundSheet: View {
    let notFound: PlaceNotFound
    let exportGPX: () -> Void
    let openGPX: (Data) -> Void
    @State private var picking = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(notFound.page.name).font(.title2.weight(.bold))
                        Label("Place not found", systemImage: "mappin.slash").font(.headline).foregroundStyle(.orange)
                            .accessibilityIdentifier("placeNotFoundLabel")
                        if !notFound.page.figuresLine.isEmpty {
                            Text("AllTrails: \(notFound.page.figuresLine)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Text("Switchback couldn't tell where this hike is, so this card has no pin, no route and no directions. "
                         + notFound.why).font(.subheadline)
                }
                Section {
                    Button { picking = true } label: { Label("Use GPX", systemImage: "doc.badge.plus") }
                        .accessibilityIdentifier("useGPXButton")
                    Button { exportGPX() } label: { Label("Export GPX from AllTrails (Plus or Peak)", systemImage: "square.and.arrow.down") }
                } footer: {
                    Text("A GPX file puts AllTrails' exact route on a card, in the right place.")
                }
            }
            .navigationTitle("Trail card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .copyPicker(isPresented: $picking, types: gpxTypes) { urls in
                guard let u = urls.first, let data = try? Data(contentsOf: u) else { return }
                openGPX(data)
            }
        }
        .presentationDetents([.large])
    }
}
