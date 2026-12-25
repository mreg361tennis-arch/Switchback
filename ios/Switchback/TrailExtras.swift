import Charts
import SwiftUI
import SwitchbackCore
import UIKit

// MARK: - saved extras (photos, Wikipedia text, park alerts), kept on the phone for offline use

struct CommonsPhoto: Codable, Hashable, Identifiable {
    var title: String
    var file: String          // local file name of the saved thumbnail
    var author: String
    var license: String
    var page: String          // the photo's Commons page
    var nameMatch: Bool
    /// The trail whose folder holds the file (a loop shows its part trails' photos), and its name for the label.
    var owner: String? = nil
    var trailName: String? = nil
    var id: String { (owner ?? "") + title }
}

struct WikiText: Codable, Hashable {
    var site: String          // "Wikipedia" or "Wikivoyage"
    var title: String
    var extract: String
    var url: String
}

struct ParkAlert: Codable, Hashable, Identifiable {
    var title: String
    var category: String
    var text: String
    var url: String
    var id: String { title }
}

struct TrailExtrasCache: Codable {
    /// 2 = photos checked by PhotoPick (Dec 23 2026); older caches are refreshed so a wrong photo goes away
    static let currentVersion = 2
    var version: Int? = nil
    var fetched: Date
    var photos: [CommonsPhoto] = []
    var about: WikiText?
    var guide: WikiText?
    var alerts: [ParkAlert]? = nil
    var alertsPark: String? = nil
    var alertsFetched: Date? = nil
    /// true when only the first photo was fetched (preloaded from search); the rest come when the page opens
    var partial: Bool? = nil
    /// The trailhead forecast (Open-Meteo), kept an hour and shown with its time when offline.
    var weather: [WeatherDay]? = nil
    var weatherFetched: Date? = nil
}

struct WeatherDay: Codable, Hashable {
    var date: String          // "2026-12-23", the trailhead's own day
    var high: Double          // °F
    var low: Double
    var rainChance: Int?      // %
    var uv: Double?
    var sunrise: String?      // "07:31", local to the trailhead
    var sunset: String?
    var code: Int?            // WMO weather code
}

@MainActor
final class TrailExtras: ObservableObject {
    @Published private(set) var cache: TrailExtrasCache?
    @Published private(set) var loading = false
    @Published private(set) var rain: [Int: Double] = [:]
    @Published private(set) var note: String?
    /// Seconds from opening the page to the first photo on screen, shown with the photo credit.
    @Published private(set) var firstPhotoSeconds: Double?
    let trail: Trail

    init(trail: Trail) {
        self.trail = trail
        cache = try? JSONDecoder().decode(TrailExtrasCache.self, from: Data(contentsOf: Self.cacheURL(trail.id)))
    }

    static var root: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("extras")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func cacheURL(_ id: String) -> URL { root.appendingPathComponent("\(id).json") }
    static func folder(_ id: String) -> URL {
        let u = root.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func image(_ p: CommonsPhoto) -> UIImage? {
        UIImage(contentsOfFile: Self.folder(p.owner ?? trail.id).appendingPathComponent(p.file).path)
    }

    private func save() {
        guard let c = cache, let d = try? JSONEncoder().encode(c) else { return }
        try? d.write(to: Self.cacheURL(trail.id), options: .atomic)
    }

    /// Refreshes photos and text at most once a week; what was saved stays usable offline. The photo lookup,
    /// the Wikipedia text and the park alerts run side by side; the best photo shows as soon as it arrives and
    /// the others join it as they come. A loop uses the photos of the trails it is made of.
    func refresh(park: Park?, parts: [Trail] = []) async {
        guard !Config.isOfflineTest else { return }
        let started = Date()
        if !(cache?.photos ?? []).isEmpty { firstPhotoSeconds = 0 }   // shown from what was saved
        let stale = cache.map { $0.version != TrailExtrasCache.currentVersion || Date().timeIntervalSince($0.fetched) > 7 * 86_400 } ?? true
        let photosDue = stale || cache?.partial == true
        if photosDue || !parts.isEmpty {
            loading = true
            async let wiki: (WikiText?, WikiText?)? = stale ? (try? await fetchWiki(park: park)) : nil
            if !parts.isEmpty {
                await loadPartPhotos(parts, started: started)
            } else if photosDue {
                await loadPhotos(park: park, started: started)
            }
            var c = cache ?? TrailExtrasCache(fetched: Date())
            if let w = await wiki { c.about = w.0; c.guide = w.1 }
            if stale { c.fetched = Date() }
            c.version = TrailExtrasCache.currentVersion
            cache = c
            save()
            loading = false
        }
        if let park, let key = KeyStore.load(service: KeyStore.npsService), park.isNPS {
            let fresh = cache?.alertsFetched.map { Date().timeIntervalSince($0) < 6 * 3600 } ?? false
            if !(fresh && cache?.alertsPark == park.name) {
                if let alerts = try? await fetchAlerts(park: park, key: key) {
                    var c = cache ?? TrailExtrasCache(fetched: Date())
                    c.alerts = alerts; c.alertsPark = park.name; c.alertsFetched = Date()
                    cache = c
                    save()
                }
            }
        }
        let fresh = cache?.weatherFetched.map { Date().timeIntervalSince($0) < 3600 } ?? false
        if !fresh, let w = try? await fetchWeather() {
            rain = w.1
            var c = cache ?? TrailExtrasCache(fetched: Date())
            c.weather = w.0; c.weatherFetched = Date()
            cache = c
            save()
        }
    }

    // MARK: photos

    private func loadPhotos(park: Park?, started: Date) async {
        var names = NameMatch.words(trail.name)
        for n in [park?.name ?? ""] + (trail.landmarks ?? []).map(\.name) { names.formUnion(NameMatch.words(n)) }
        // nil = no answer (offline or Commons down): keep whatever was saved
        guard let cands = await Self.lookup(trail: trail, names: names) else { return }
        var c = cache ?? TrailExtrasCache(fetched: Date())
        c.version = TrailExtrasCache.currentVersion
        guard let best = cands.first else { c.photos = []; c.partial = false; cache = c; save(); return }
        if let p = await Self.download(best, owner: trail.id, index: 0) {
            c.photos = [p]
            cache = c
            if firstPhotoSeconds == nil { firstPhotoSeconds = Date().timeIntervalSince(started) }
        } else {
            c.photos = []
        }
        // the rest, three at a time, each added as it arrives
        let rest = Array(cands.dropFirst().prefix(9).enumerated())
        let owner = trail.id
        await withTaskGroup(of: CommonsPhoto?.self) { group in
            var next = 0
            while next < min(3, rest.count) {
                let (i, cand) = rest[next]; next += 1
                group.addTask { await TrailExtras.download(cand, owner: owner, index: i + 1) }
            }
            while let p = await group.next() {
                if let p { c.photos.append(p); cache = c }
                if next < rest.count {
                    let (i, cand) = rest[next]; next += 1
                    group.addTask { await TrailExtras.download(cand, owner: owner, index: i + 1) }
                }
            }
        }
        c.partial = false
        cache = c
        save()
    }

    /// A loop shows its part trails' photos, labelled by trail; a part with none saved gets its first photo now.
    private func loadPartPhotos(_ parts: [Trail], started: Date) async {
        var missing: [Trail] = []
        for p in parts where Self.loadCache(p.id) == nil { missing.append(p) }
        await withTaskGroup(of: Void.self) { group in
            for p in missing.prefix(3) { group.addTask { await TrailExtras.fetchFirst(p) } }
        }
        var c = cache ?? TrailExtrasCache(fetched: Date())
        var photos: [CommonsPhoto] = []
        let lists = parts.map { p in (Self.loadCache(p.id)?.photos ?? []).map { ph -> CommonsPhoto in
            var q = ph; q.owner = ph.owner ?? p.id; q.trailName = p.name; return q } }
        // one from each part first, then the rest in turn
        var i = 0
        while photos.count < 10 && lists.contains(where: { i < $0.count }) {
            for l in lists where i < l.count && photos.count < 10 { photos.append(l[i]) }
            i += 1
        }
        c.photos = photos
        c.partial = false
        cache = c
        if !photos.isEmpty && firstPhotoSeconds == nil { firstPhotoSeconds = Date().timeIntervalSince(started) }
    }

    /// Keeps saved photos and text under about 400 trails, clearing the least recently fetched first; never a
    /// saved trail's.
    static func prune(keep: Set<String>, max: Int = 400) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter({ $0.pathExtension == "json" }), files.count > max else { return }
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        let old = files.map { ($0, date($0)) }.sorted { $0.1 < $1.1 }
        var extra = files.count - max
        for (u, _) in old where extra > 0 {
            let id = u.deletingPathExtension().lastPathComponent
            if keep.contains(id) { continue }
            try? fm.removeItem(at: u)
            try? fm.removeItem(at: root.appendingPathComponent(id, isDirectory: true))
            extra -= 1
        }
    }

    static func loadCache(_ id: String) -> TrailExtrasCache? {
        guard let c = try? JSONDecoder().decode(TrailExtrasCache.self, from: Data(contentsOf: cacheURL(id))),
              c.version == TrailExtrasCache.currentVersion else { return nil }
        return c
    }

    /// The first (best) photo only, for search preloading and a loop's part trails. Saves a partial cache.
    static func fetchFirst(_ t: Trail, preload: Bool = false) async {
        // no answer (offline, Low Data Mode): save nothing, so it is tried again later
        guard let cands = await lookup(trail: t, names: NameMatch.words(t.name), preload: preload), !Task.isCancelled
        else { return }
        var c = TrailExtrasCache(fetched: Date())
        c.version = TrailExtrasCache.currentVersion
        c.partial = true
        if let best = cands.first, let p = await download(best, owner: t.id, index: 0, preload: preload) { c.photos = [p] }
        guard !Task.isCancelled, let d = try? JSONEncoder().encode(c) else { return }
        try? d.write(to: cacheURL(t.id), options: .atomic)
    }

    /// Geotagged Commons photos near the start, the middle, the far end and the named landmark (asked at once), checked by
    /// PhotoPick and best first.
    /// nil when neither lookup got an answer.
    static func lookup(trail: Trail, names: Set<String>, preload: Bool = false) async -> [(CommonsPhoto, URL, Int)]? {
        func query(_ p: LonLat) async -> [String: [String: Any]]? {
            var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
            c.queryItems = [.init(name: "action", value: "query"), .init(name: "format", value: "json"),
                            .init(name: "generator", value: "geosearch"), .init(name: "ggscoord", value: "\(p.lat)|\(p.lon)"),
                            .init(name: "ggsradius", value: "600"), .init(name: "ggsnamespace", value: "6"),
                            .init(name: "ggslimit", value: "30"), .init(name: "prop", value: "imageinfo"),
                            .init(name: "iiprop", value: "url|extmetadata"), .init(name: "iiurlwidth", value: "640"),
                            .init(name: "iiextmetadatafilter", value: "Artist|LicenseShortName|Categories|ImageDescription|ObjectName")]
            guard let obj = try? await Net.json(c.url!, timeout: 10, preload: preload) else { return nil }
            return ((obj["query"] as? [String: Any])?["pages"] as? [String: [String: Any]]) ?? [:]
        }
        let mid = trail.coords.isEmpty ? trail.start : trail.coords[trail.coords.count / 2]
        async let a = query(trail.start)
        async let b = query(mid)
        // and the far end (the turnaround of an out and back) and the landmark the name gives (the rock itself)
        let far = trail.coords.max { Geo.distance($0, trail.start) < Geo.distance($1, trail.start) } ?? trail.start
        let nameWords = NameMatch.words(trail.name)
        let mark = (trail.landmarks ?? []).first { !NameMatch.words($0.name).isDisjoint(with: nameWords) }?.coord
        func maybe(_ p: LonLat?) async -> [String: [String: Any]]? {
            guard let p else { return [:] }
            return await query(p)
        }
        let farQ: LonLat? = Geo.distance(far, mid) > 400 ? far : nil
        let markQ: LonLat? = mark.flatMap { m in Geo.distance(m, far) > 400 && Geo.distance(m, mid) > 400 ? m : nil }
        async let c = maybe(farQ)
        async let d = maybe(markQ)
        let ra = await a, rb = await b, rc = await c, rd = await d
        if ra == nil && rb == nil { return nil }
        var pages: [String: [String: Any]] = [:]
        for part in [ra, rb, rc, rd] {
            for (_, v) in part ?? [:] { if let t = v["title"] as? String, pages[t] == nil { pages[t] = v } }
        }
        let key = NameMatch.words(trail.name)
        var rows: [(CommonsPhoto, URL, Int)] = []
        for (title, v) in pages {
            guard let info = (v["imageinfo"] as? [[String: Any]])?.first,
                  let thumb = (info["thumburl"] as? String).flatMap(URL.init(string:)) else { continue }
            let meta = info["extmetadata"] as? [String: Any] ?? [:]
            func val(_ k: String) -> String { ((meta[k] as? [String: Any])?["value"] as? String).map(NameMatch.stripHTML) ?? "" }
            guard let score = PhotoPick.score(title: title, categories: val("Categories"),
                                              description: val("ImageDescription") + " " + val("ObjectName"), names: names)
            else { continue }   // a lichen or a bird near the trail is worse than no photo
            let page = info["descriptionurl"] as? String ?? "https://commons.wikimedia.org/wiki/\(title)"
            let match = !key.isDisjoint(with: NameMatch.words(title))
            rows.append((CommonsPhoto(title: title, file: "", author: val("Artist").isEmpty ? "Unknown" : val("Artist"),
                                      license: val("LicenseShortName"), page: page, nameMatch: match), thumb, score))
        }
        rows.sort { a, b in
            if a.2 != b.2 { return a.2 > b.2 }
            return a.0.title < b.0.title
        }
        return rows
    }

    /// One photo, with a short time limit: a slow one is skipped rather than holding the others up.
    static func download(_ cand: (CommonsPhoto, URL, Int), owner: String, index: Int, preload: Bool = false) async -> CommonsPhoto? {
        guard let data = try? await Net.data(cand.1, timeout: 8, preload: preload) else { return nil }
        var q = cand.0
        q.file = "photo-\(index).jpg"
        q.owner = owner
        try? data.write(to: folder(owner).appendingPathComponent(q.file), options: .atomic)
        return q
    }

    // Wikipedia article about the trail, its park or a landmark on it; Wikivoyage for the nearest town.
    private func fetchWiki(park: Park?) async throws -> (WikiText?, WikiText?) {
        let names = [trail.name, park?.name ?? ""] + (trail.landmarks ?? []).map(\.name)
        let keys = names.filter { !$0.isEmpty }.map { NameMatch.words($0) }.filter { !$0.isEmpty }
        let near = try await geosearch(host: "en.wikipedia.org", at: trail.start, radius: 5000)
        var about: WikiText?
        outer: for k in keys {
            for title in near where k.isSubset(of: NameMatch.words(title)) {
                about = try await extract(host: "en.wikipedia.org", site: "Wikipedia", title: title)
                break outer
            }
        }
        let voy = try await geosearch(host: "en.wikivoyage.org", at: trail.start, radius: 10_000)
        let guide = try await voy.first.asyncMap { try await extract(host: "en.wikivoyage.org", site: "Wikivoyage", title: $0) }
        return (about, guide ?? nil)
    }

    private func geosearch(host: String, at p: LonLat, radius: Int) async throws -> [String] {
        var c = URLComponents(string: "https://\(host)/w/api.php")!
        c.queryItems = [.init(name: "action", value: "query"), .init(name: "format", value: "json"),
                        .init(name: "list", value: "geosearch"), .init(name: "gscoord", value: "\(p.lat)|\(p.lon)"),
                        .init(name: "gsradius", value: "\(radius)"), .init(name: "gslimit", value: "20")]
        let obj = try await Net.json(c.url!)
        return (((obj["query"] as? [String: Any])?["geosearch"] as? [[String: Any]]) ?? []).compactMap { $0["title"] as? String }
    }

    private func extract(host: String, site: String, title: String) async throws -> WikiText? {
        var c = URLComponents(string: "https://\(host)/w/api.php")!
        c.queryItems = [.init(name: "action", value: "query"), .init(name: "format", value: "json"),
                        .init(name: "prop", value: "extracts|info"), .init(name: "exintro", value: "1"),
                        .init(name: "explaintext", value: "1"), .init(name: "inprop", value: "url"),
                        .init(name: "redirects", value: "1"), .init(name: "titles", value: title)]
        let obj = try await Net.json(c.url!)
        guard let page = ((obj["query"] as? [String: Any])?["pages"] as? [String: [String: Any]])?.values.first,
              let text = page["extract"] as? String, !text.isEmpty else { return nil }
        let short = text.count > 900 ? String(text.prefix(900)) + "…" : text
        return WikiText(site: site, title: page["title"] as? String ?? title, extract: short,
                        url: page["fullurl"] as? String ?? "https://\(host)/wiki/\(title)")
    }

    // NPS alerts, with the user's own free NPS key sent in a header (never in the address).
    private func fetchAlerts(park: Park, key: String) async throws -> [ParkAlert] {
        var c = URLComponents(string: "https://developer.nps.gov/api/v1/parks")!
        c.queryItems = [.init(name: "q", value: park.name), .init(name: "limit", value: "5"), .init(name: "fields", value: "fullName")]
        let parks = try await Net.json(c.url!, headers: ["X-Api-Key": key])
        let list = parks["data"] as? [[String: Any]] ?? []
        let want = NameMatch.words(park.name)
        guard let code = list.first(where: { want.isSubset(of: NameMatch.words($0["fullName"] as? String ?? "")) })?["parkCode"] as? String
        else { return [] }
        var a = URLComponents(string: "https://developer.nps.gov/api/v1/alerts")!
        a.queryItems = [.init(name: "parkCode", value: code), .init(name: "limit", value: "10")]
        let obj = try await Net.json(a.url!, headers: ["X-Api-Key": key])
        return (obj["data"] as? [[String: Any]] ?? []).map {
            ParkAlert(title: $0["title"] as? String ?? "", category: $0["category"] as? String ?? "",
                      text: $0["description"] as? String ?? "", url: $0["url"] as? String ?? "")
        }
    }

    // Open-Meteo, free and keyless (non-commercial, under 10,000 calls a day, CC BY 4.0): three days at the
    // trailhead, and today's hourly rain chance for the busyness estimate. One call, only for the open trail.
    private func fetchWeather() async throws -> ([WeatherDay], [Int: Double]) {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [.init(name: "latitude", value: String(format: "%.3f", trail.start.lat)),
                        .init(name: "longitude", value: String(format: "%.3f", trail.start.lon)),
                        .init(name: "hourly", value: "precipitation_probability"),
                        .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,uv_index_max,sunrise,sunset"),
                        .init(name: "temperature_unit", value: "fahrenheit"),
                        .init(name: "forecast_days", value: "3"), .init(name: "timezone", value: "auto")]
        let obj = try await Net.json(c.url!, timeout: 10)
        let h = obj["hourly"] as? [String: Any] ?? [:]
        let times = h["time"] as? [String] ?? [], probs = h["precipitation_probability"] as? [Any] ?? []
        var rain: [Int: Double] = [:]
        for (t, p) in zip(times.prefix(24), probs) {
            if let hour = Int(t.suffix(5).prefix(2)), let v = (p as? NSNumber)?.doubleValue { rain[hour] = v / 100 }
        }
        let d = obj["daily"] as? [String: Any] ?? [:]
        func nums(_ k: String) -> [Double?] { (d[k] as? [Any] ?? []).map { ($0 as? NSNumber)?.doubleValue } }
        func strs(_ k: String) -> [String?] { (d[k] as? [Any] ?? []).map { ($0 as? String).map { String($0.suffix(5)) } } }
        let dates = d["time"] as? [String] ?? []
        let hi = nums("temperature_2m_max"), lo = nums("temperature_2m_min"), pr = nums("precipitation_probability_max")
        let uv = nums("uv_index_max"), code = nums("weather_code"), up = strs("sunrise"), down = strs("sunset")
        var days: [WeatherDay] = []
        for (i, date) in dates.enumerated() {
            guard i < hi.count, i < lo.count, let h = hi[i], let l = lo[i] else { continue }
            days.append(WeatherDay(date: date, high: h, low: l, rainChance: i < pr.count ? pr[i].map { Int($0) } : nil,
                                   uv: i < uv.count ? uv[i] : nil, sunrise: i < up.count ? up[i] : nil,
                                   sunset: i < down.count ? down[i] : nil, code: i < code.count ? code[i].map { Int($0) } : nil))
        }
        return (days, rain)
    }
}

/// Three days at the trailhead. Hidden until there is a forecast; offline it shows the last one with its time.
struct WeatherSection: View {
    @ObservedObject var extras: TrailExtras

    var body: some View {
        if let days = extras.cache?.weather, !days.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Weather at the trailhead").font(.headline)
                HStack(spacing: 10) {
                    ForEach(days.prefix(3), id: \.date) { d in
                        VStack(spacing: 4) {
                            Text(dayName(d.date)).font(.caption.weight(.semibold))
                            Image(systemName: symbol(d.code)).font(.title3).symbolRenderingMode(.multicolor)
                            Text("\(Int(d.high.rounded()))° / \(Int(d.low.rounded()))°").font(.subheadline.weight(.medium)).monospacedDigit()
                            if let r = d.rainChance { Text("\(r)% rain").font(.caption2).foregroundStyle(.secondary) }
                            if let u = d.uv { Text("UV \(Int(u.rounded()))").font(.caption2).foregroundStyle(.secondary) }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                if let t = days.first, let up = t.sunrise, let down = t.sunset {
                    Label("Sunrise \(clock(up)) · Sunset \(clock(down))", systemImage: "sunrise").font(.subheadline)
                }
                HStack {
                    Text("Weather data by Open-Meteo.com")
                    if let f = extras.cache?.weatherFetched, Date().timeIntervalSince(f) > 3 * 3600 {
                        Text("· from \(f.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("weatherSection")
        }
    }

    private func dayName(_ iso: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        guard let d = f.date(from: iso) else { return iso }
        if Calendar.current.isDateInToday(d) { return "Today" }
        let g = DateFormatter(); g.dateFormat = "EEE"
        return g.string(from: d)
    }

    /// "07:31" at the trailhead, shown in the phone's 12- or 24-hour style.
    private func clock(_ hm: String) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
        guard let d = f.date(from: hm) else { return hm }
        return d.formatted(date: .omitted, time: .shortened)
    }

    private func symbol(_ code: Int?) -> String {
        switch code ?? 0 {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.sun.fill"
        }
    }
}

enum Net {
    /// For preloading only: stays off the network in Low Data Mode.
    static let preloadSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.allowsConstrainedNetworkAccess = false
        c.allowsExpensiveNetworkAccess = true
        c.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: c)
    }()

    static func data(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 20, preload: Bool = false) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (d, r) = try await (preload ? preloadSession : URLSession.shared).data(for: req)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return d
    }
    static func json(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 20, preload: Bool = false) async throws -> [String: Any] {
        (try JSONSerialization.jsonObject(with: try await data(url, headers: headers, timeout: timeout, preload: preload)) as? [String: Any]) ?? [:]
    }
}

enum NameMatch {
    static func words(_ s: String) -> Set<String> {
        let stop: Set<String> = ["trail", "the", "loop", "trailhead", "of", "and", "national", "forest", "file", "jpg", "jpeg", "png", "arizona", "via"]
        let w = s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
        return Set(String(w).split(separator: " ").map(String.init).filter { $0.count > 2 && !stop.contains($0) })
    }
    static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension Optional {
    func asyncMap<T>(_ f: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let v = self else { return nil }
        return try await f(v)
    }
}

extension Park {
    var isNPS: Bool {
        let d = designation.lowercased()
        return d.contains("national park") || d.contains("national monument") || d.contains("national historic")
            || d.contains("national recreation") || d.contains("national preserve")
    }
}

// MARK: - views

struct PhotoStrip: View {
    @ObservedObject var extras: TrailExtras
    @State private var shown: CommonsPhoto?

    var body: some View {
        if let photos = extras.cache?.photos, !photos.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(photos) { p in
                            if let img = extras.image(p) {
                                Button { shown = p } label: {
                                    Image(uiImage: img).resizable().scaledToFill().frame(width: 150, height: 110).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("photoStrip")
                Text(photos.contains(where: \.nameMatch) ? "Photos from Wikimedia Commons. Tap one for its author and license."
                     : "Photos taken near this trail, from Wikimedia Commons. Tap one for its author and license.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .sheet(item: $shown) { p in
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if let img = extras.image(p) { Image(uiImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)) }
                            Text(p.title.replacingOccurrences(of: "File:", with: "")).font(.headline)
                            Text("By \(p.author)\(p.license.isEmpty ? "" : " · \(p.license)")").font(.subheadline)
                            if let u = URL(string: p.page) { Link("Open on Wikimedia Commons", destination: u) }
                        }
                        .padding()
                    }
                    .toolbar { Button("Done") { shown = nil } }
                }
                .presentationDetents([.medium, .large])
            }
        } else if extras.loading {
            HStack { ProgressView(); Text("Looking for photos…").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct GettingThereSection: View {
    var trail: Trail
    @EnvironmentObject var store: DataStore
    @State private var askDrive = false

    private var destination: LonLat { trail.parking?.coord ?? nearestParking?.coord ?? trail.start }
    /// When the trail's start has no road or car park of its own: the nearest one, and the walk from it.
    private var nearestParking: NearestParking.Pick? {
        guard trail.parking == nil else { return nil }
        let th = store.places.filter({ $0.kind == "trailhead" && Geo.distance($0.coord, trail.start) < 300 })
            .min(by: { Geo.distance($0.coord, trail.start) < Geo.distance($1.coord, trail.start) })
        if th?.drivable != false && th != nil { return nil }
        // no trailhead with a road or car park at the start (a trail's own far end, a backcountry junction): the nearest parking
        let at = th?.coord ?? trail.start
        return NearestParking.pick(for: at, places: store.places, trails: store.trails, builder: store.routeBuilder(at: at))
    }
    private var shuttleStop: String? { SedonaShuttle.stop(names: [trail.name, trail.parking?.name ?? ""]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Getting there").font(.headline)
            if let p = trail.parking {
                Text("\(p.name.isEmpty ? "Public parking" : p.name), \(Units.shortDistance(p.distM)) from the trail start (OpenStreetMap).")
                    .font(.subheadline)
            } else if let pk = nearestParking {
                Text("The trailhead has no car park. Directions go to the nearest parking, \(pk.name). " + NearestParking.walkLine(pk, to: "the trailhead"))
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("No mapped public parking within a third of a mile; directions go to the trail start.").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button { askDrive = true } label: { Label("Drive to trailhead", systemImage: "car.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("driveButton")
                ShareLink(item: HikeMessage.text(trail: trail.name, start: Date(),
                                                 backBy: Date().addingTimeInterval(Double(trail.minutes) * 60 + 1800),
                                                 location: nil, trailhead: destination)) {
                    Label("Text my hike", systemImage: "message.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("textMyHike")
            }
            if let stop = shuttleStop {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Sedona Shuttle stop: \(stop)", systemImage: "bus.fill").font(.subheadline.weight(.semibold))
                    Text("Free trailhead shuttle from park-and-ride lots. Service days and trailhead lot rules change by season, so check today's schedule before you drive. Stop list: \(SedonaShuttle.source).")
                        .font(.caption)
                    Link("sedonashuttle.com", destination: SedonaShuttle.url).font(.caption)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityIdentifier("shuttleNote")
            }
        }
        .confirmationDialog("Directions to \(trail.parking?.name.isEmpty == false ? trail.parking!.name : nearestParking.map { "the nearest parking, \($0.name)" } ?? "the trailhead")",
                            isPresented: $askDrive) {
            Button("Apple Maps") { open(apple: true) }
            Button("Google Maps") { open(apple: false) }
        }
    }

    private func open(apple: Bool) {
        let lat = String(format: "%.6f", destination.lat), lon = String(format: "%.6f", destination.lon)
        if apple {
            UIApplication.shared.open(URL(string: "https://maps.apple.com/?daddr=\(lat),\(lon)&dirflg=d")!)
        } else if let app = URL(string: "comgooglemaps://?daddr=\(lat),\(lon)&directionsmode=driving"), UIApplication.shared.canOpenURL(app) {
            UIApplication.shared.open(app)
        } else {
            UIApplication.shared.open(URL(string: "https://www.google.com/maps/dir/?api=1&destination=\(lat),\(lon)&travelmode=driving")!)
        }
    }
}

struct LandmarksSection: View {
    var trail: Trail

    private func line(_ m: Landmark) -> String {
        let at = Units.miles(m.along) + " in"
        if m.name.isEmpty { return at }
        var s = m.kindLabel + " · " + at
        if let v = m.via { s += ", " + v }
        return s
    }
    var body: some View {
        if let marks = trail.landmarks, !marks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Along the trail").font(.headline)
                ForEach(marks) { m in
                    HStack(spacing: 10) {
                        Image(systemName: m.symbol).foregroundStyle(.blue).frame(width: 24)
                        VStack(alignment: .leading) {
                            Text(m.title)
                            Text(line(m))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("From OpenStreetMap. Also shown on the map.").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("landmarksSection")
        }
    }
}

struct BusynessSection: View {
    var trail: Trail
    @ObservedObject var extras: TrailExtras
    @State private var dayOffset = 0

    private var day: Date { Calendar.current.date(byAdding: .day, value: dayOffset, to: Date())! }
    private var hours: [Busyness.Hour] {
        let tz = TimeZone.current
        let pop = Busyness.popularity(trail: trail, hasWikipedia: extras.cache?.about != nil,
                                      shuttle: SedonaShuttle.stop(names: [trail.name, trail.parking?.name ?? ""]) != nil)
        return Busyness.estimate(day: day, calendar: .current,
                                 sunrise: Sun.sunrise(on: day, lat: trail.start.lat, lon: trail.start.lon, timeZone: tz),
                                 sunset: Sun.sunset(on: day, lat: trail.start.lat, lon: trail.start.lon, timeZone: tz),
                                 popularity: pop, rain: dayOffset == 0 ? extras.rain : [:])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("How busy it tends to be").font(.headline)
                Spacer()
                Picker("Day", selection: $dayOffset) {
                    ForEach(0..<7, id: \.self) { i in
                        Text(i == 0 ? "Today" : Calendar.current.date(byAdding: .day, value: i, to: Date())!.formatted(.dateTime.weekday(.abbreviated))).tag(i)
                    }
                }
                .pickerStyle(.menu)
            }
            Chart(hours, id: \.hour) { h in
                BarMark(x: .value("Hour", h.hour), y: .value("Level", h.score))
                    .foregroundStyle(h.level == .busy ? Color.red.opacity(0.75) : h.level == .moderate ? Color.orange.opacity(0.75) : Color.green.opacity(0.6))
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: hours.map(\.hour).filter { $0 % 3 == 0 }) { v in
                    AxisValueLabel { if let h = v.as(Int.self) { Text(h == 12 ? "12p" : h > 12 ? "\(h - 12)p" : "\(h)a") } }
                }
            }
            .frame(height: 90)
            .accessibilityIdentifier("busynessChart")
            if let peak = hours.max(by: { $0.score < $1.score }) {
                Text("Estimate, not live: \(peak.level.label.lowercased()) around \(peak.hour > 12 ? peak.hour - 12 : peak.hour) \(peak.hour >= 12 ? "PM" : "AM"). Based on the day, holidays and school breaks, daylight\(dayOffset == 0 && !extras.rain.isEmpty ? ", rain chance (Open-Meteo)" : "") and how well known the trail looks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ParkAlertsSection: View {
    @ObservedObject var extras: TrailExtras
    var park: Park?
    var body: some View {
        if let park, park.isNPS {
            VStack(alignment: .leading, spacing: 6) {
                Text("Park alerts").font(.headline)
                if let alerts = extras.cache?.alerts, extras.cache?.alertsPark == park.name {
                    if alerts.isEmpty { Text("No current alerts from the National Park Service.").font(.subheadline).foregroundStyle(.secondary) }
                    ForEach(alerts) { a in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.title).font(.subheadline.weight(.semibold))
                            Text(a.category).font(.caption).foregroundStyle(.orange)
                            Text(a.text).font(.caption)
                            if let u = URL(string: a.url), !a.url.isEmpty { Link("More", destination: u).font(.caption) }
                        }
                    }
                    if let f = extras.cache?.alertsFetched { Text("NPS, checked \(f.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(.secondary) }
                } else if KeyStore.load(service: KeyStore.npsService) == nil {
                    Text("Add your free NPS key in Settings to see this park's alerts here.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct AboutSection: View {
    @ObservedObject var extras: TrailExtras
    var body: some View {
        let texts = [extras.cache?.about, extras.cache?.guide].compactMap { $0 }
        if !texts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("About the area").font(.headline)
                ForEach(texts, id: \.url) { t in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.title).font(.subheadline.weight(.semibold))
                        Text(t.extract).font(.callout)
                        if let u = URL(string: t.url) {
                            Link("\(t.site), CC BY-SA 4.0", destination: u).font(.caption)
                        }
                    }
                }
            }
            .accessibilityIdentifier("aboutSection")
        }
    }
}

// MARK: - TrailSplits search (trails outside our own data)

struct TrailSplitsSearch: View {
    var query: String
    @EnvironmentObject var store: DataStore
    @State private var hits: [ExternalTrailHit]?
    @State private var busy = false
    @State private var message: String?
    @State private var openId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("More trails (TrailSplits)").font(.headline)
            if let hits {
                if hits.isEmpty { Text("No matching trails on TrailSplits.").font(.subheadline).foregroundStyle(.secondary) }
                ForEach(hits) { h in
                    Button { Task { await open(h) } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(h.name).font(.headline)
                            Text(h.tooLong ? "Long-distance route, too big to load as one trail" : "Tap to load the trail line")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(h.tooLong || busy)
                    Divider()
                }
            } else {
                Button { Task { await search() } } label: {
                    Label("Search TrailSplits for “\(query)”", systemImage: "globe.americas")
                }
                .disabled(busy || query.count < 3)
                .accessibilityIdentifier("trailSplitsSearch")
            }
            if busy { ProgressView() }
            if let message { Text(message).font(.caption).foregroundStyle(.orange) }
            Text("Signed hiking routes from OpenStreetMap via TrailSplits. Loaded trails are kept for up to 30 days.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: query) { _, _ in hits = nil; message = nil }
        .navigationDestination(item: $openId) { id in
            if let t = store.trail(id) { TrailDetailView(trail: t) }
        }
    }

    private func search() async {
        busy = true; defer { busy = false }
        var c = URLComponents(string: "https://api.trailsplits.com/trails/v1/search")!
        c.queryItems = [.init(name: "q", value: query), .init(name: "limit", value: "15"), .init(name: "type", value: "hiking")]
        do { hits = TrailSplits.hits(try await Net.data(c.url!)) } catch { message = "TrailSplits didn't answer. Try again later." }
    }

    private func open(_ h: ExternalTrailHit) async {
        if store.trail("ts-\(h.relationId)") != nil { openId = "ts-\(h.relationId)"; return }
        busy = true; defer { busy = false }
        do {
            let d = try await Net.data(URL(string: "https://api.trailsplits.com/trails/v1/relation/\(h.relationId)")!)
            let line = TrailSplits.chain(TrailSplits.parts(d))
            guard let t = TrailSplits.trail(hit: h, line: line, ascent: h.ascentM) else { message = "That trail has no line to show."; return }
            store.addExternal(t)
            openId = t.id
        } catch { message = "Couldn't load that trail from TrailSplits." }
    }
}

// MARK: - trail page hero: a slideshow of the checked photos, with the route drawn in a corner

/// Photos across the top of a trail page. Swipe between them; they move on every 5 seconds by themselves
/// until the photos are touched, the hero scrolls out of sight, or Reduce Motion is on. With no photo that
/// passed the check, the route itself fills the space. Tap a photo for its author and license.
struct PhotoHero: View {
    @ObservedObject var extras: TrailExtras
    var trail: Trail
    var onMapTap: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    @State private var touched = false
    @State private var onScreen = true
    @State private var credit: CommonsPhoto?

    private var photos: [CommonsPhoto] { (extras.cache?.photos ?? []).filter { extras.image($0) != nil } }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if photos.isEmpty {
                ZStack {
                    TrailShape.background
                    TrailShape(coords: trail.coords).padding(24)
                    if extras.loading {
                        VStack { Spacer(); HStack { ProgressView(); Text("Looking for photos…").font(.caption) }.padding(8)
                            .background(.regularMaterial, in: Capsule()).padding(.bottom, 12) }
                    }
                }
                .onTapGesture { onMapTap() }
                .accessibilityIdentifier("heroRouteShape")
            } else {
                TabView(selection: $index) {
                    ForEach(Array(photos.enumerated()), id: \.element.id) { i, p in
                        if let img = extras.image(p) {
                            Image(uiImage: img).resizable().scaledToFill()
                                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                                .contentShape(Rectangle())
                                .onTapGesture { touched = true; credit = p }
                                .tag(i)
                        }
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .always : .never))
                .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in touched = true })
                .accessibilityIdentifier("photoHero")
                // small route map in the corner, like a thumbnail of where the photos are
                Button { onMapTap() } label: {
                    TrailShape(coords: trail.coords)
                        .frame(width: 78, height: 78)
                        .background(TrailShape.background, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white, lineWidth: 2))
                        .shadow(color: .black.opacity(0.25), radius: 4)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 14).padding(.bottom, photos.count > 1 ? 34 : 14)
                .accessibilityLabel("Show the trail map")
            }
        }
        .frame(height: 290)
        .clipped()
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.frame(in: .global).maxY, initial: true) { _, y in onScreen = y > 60 }
        })
        .task(id: photos.count) {
            // slideshow: one photo every 5 seconds, only while nobody is touching it and it can be seen
            guard photos.count > 1, !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled || touched { return }
                if onScreen { withAnimation(.easeInOut(duration: 0.5)) { index = (index + 1) % photos.count } }
            }
        }
        .sheet(item: $credit) { p in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let img = extras.image(p) { Image(uiImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12)) }
                        Text(p.title.replacingOccurrences(of: "File:", with: "")).font(.headline)
                        Text("By \(p.author)\(p.license.isEmpty ? "" : " · \(p.license)")").font(.subheadline)
                        if let n = p.trailName { Text("On \(n)").font(.subheadline) }
                        Text("From Wikimedia Commons, chosen because it was taken near this trail and its title or tags name the trail, the area or a landscape.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let s = extras.firstPhotoSeconds {
                            Text(String(format: "First photo showed %.1f s after the page opened.", s)).font(.caption2).foregroundStyle(.secondary)
                        }
                        if let u = URL(string: p.page) { Link("Open on Wikimedia Commons", destination: u) }
                    }
                    .padding()
                }
                .toolbar { Button("Done") { credit = nil } }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

// MARK: - preloading photos from search

/// Loads the first photo of the search results on screen, a few at a time, so trail pages open with a photo.
/// It starts half a second after typing stops, follows the rows as they scroll into view, uses a loop's part
/// trails' photos, and stops on a new search, on leaving Explore and when the app goes to the background.
/// It never runs in Low Data Mode (its requests aren't allowed to use a constrained network).
@MainActor
final class PhotoPreloader: ObservableObject {
    static let shared = PhotoPreloader()
    /// Bumped when a first photo arrives, so result rows can show their thumbnail.
    @Published private(set) var version = 0
    private var active = false
    private var visible: [String: (trail: Trail, rank: Int)] = [:]
    private var queue: [Trail] = []
    private var inFlight: Set<String> = []
    private var tasks: [String: Task<Void, Never>] = [:]
    private var thumbs = NSCache<NSString, UIImage>()
    private var none: Set<String> = []
    private let maxAtOnce = 3

    /// A result row came on screen (rank = its place in the list).
    func appeared(_ t: Trail, parts: [Trail], rank: Int) {
        for x in t.isCombo ? parts : [t] { visible[x.id] = (x, rank) }
        if active { fill() }
    }

    func disappeared(_ t: Trail, parts: [Trail]) {
        for x in t.isCombo ? parts : [t] {
            visible[x.id] = nil
            queue.removeAll { $0.id == x.id }
        }
    }

    /// Typing has paused: start on the rows that are showing.
    func activate() { active = true; fill() }

    /// A new search, leaving Explore or going to the background: stop what hasn't finished.
    func stop() {
        active = false
        queue.removeAll()
        for t in tasks.values { t.cancel() }
        tasks.removeAll()
        inFlight.removeAll()
    }

    private func fill() {
        let have = Set(queue.map(\.id))
        for (_, v) in visible.sorted(by: { $0.value.rank < $1.value.rank })
        where !have.contains(v.trail.id) && !inFlight.contains(v.trail.id) && !Self.fresh(v.trail.id) {
            queue.append(v.trail)
        }
        pump()
    }

    /// Saved within a week (a saved "no photo" counts, so it isn't asked again for a while).
    private static func fresh(_ id: String) -> Bool {
        TrailExtras.loadCache(id).map { Date().timeIntervalSince($0.fetched) < 7 * 86_400 } ?? false
    }

    private func pump() {
        while active, inFlight.count < maxAtOnce, !queue.isEmpty {
            let t = queue.removeFirst()
            inFlight.insert(t.id)
            tasks[t.id] = Task { [weak self] in
                await TrailExtras.fetchFirst(t, preload: true)
                guard let self else { return }
                self.inFlight.remove(t.id)
                self.tasks[t.id] = nil
                self.none.remove(t.id)
                if !Task.isCancelled { self.version += 1 }
                self.pump()
            }
        }
    }

    private var cardCache = NSCache<NSString, NSArray>()

    /// Up to 5 saved photos for a list card, downsized; a loop uses its trails' photos. Empty until fetched.
    func cardImages(for t: Trail, parts: [Trail]) -> [UIImage] {
        let key = (t.id + "#\(version)") as NSString
        if let hit = cardCache.object(forKey: key) as? [UIImage] { return hit }
        var out: [UIImage] = []
        for x in t.isCombo ? parts : [t] {
            for p in (TrailExtras.loadCache(x.id)?.photos ?? []).prefix(t.isCombo ? 2 : 5) {
                let path = TrailExtras.folder(p.owner ?? x.id).appendingPathComponent(p.file).path
                if let img = UIImage(contentsOfFile: path) {
                    out.append(img.preparingThumbnail(of: CGSize(width: 700, height: 420)) ?? img)
                }
            }
        }
        cardCache.setObject(out as NSArray, forKey: key)
        return out
    }

    /// The trail's first saved photo, small, for a result row (a loop uses its first part's).
    func thumbnail(for t: Trail, parts: [Trail]) -> UIImage? {
        for x in t.isCombo ? parts : [t] {
            if let img = thumbs.object(forKey: x.id as NSString) { return img }
            if none.contains(x.id) { continue }
            guard let c = TrailExtras.loadCache(x.id) else { continue }
            guard let p = c.photos.first,
                  let full = UIImage(contentsOfFile: TrailExtras.folder(p.owner ?? x.id).appendingPathComponent(p.file).path)
            else { none.insert(x.id); continue }
            let small = full.preparingThumbnail(of: CGSize(width: 120, height: 120)) ?? full
            thumbs.setObject(small, forKey: x.id as NSString)
            return small
        }
        return nil
    }
}
