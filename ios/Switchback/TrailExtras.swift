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
    var id: String { title }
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
}

@MainActor
final class TrailExtras: ObservableObject {
    @Published private(set) var cache: TrailExtrasCache?
    @Published private(set) var loading = false
    @Published private(set) var rain: [Int: Double] = [:]
    @Published private(set) var note: String?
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
    func image(_ p: CommonsPhoto) -> UIImage? { UIImage(contentsOfFile: Self.folder(trail.id).appendingPathComponent(p.file).path) }

    private func save() {
        guard let c = cache, let d = try? JSONEncoder().encode(c) else { return }
        try? d.write(to: Self.cacheURL(trail.id), options: .atomic)
    }

    /// Refreshes photos and text at most once a week; what was saved stays usable offline.
    func refresh(park: Park?) async {
        guard !Config.isOfflineTest else { return }
        let stale = cache.map { $0.version != TrailExtrasCache.currentVersion || Date().timeIntervalSince($0.fetched) > 7 * 86_400 } ?? true
        if stale {
            loading = true
            var c = cache ?? TrailExtrasCache(fetched: Date())
            if let photos = try? await fetchPhotos(park: park) { c.photos = photos }
            c.version = TrailExtrasCache.currentVersion
            if let wiki = try? await fetchWiki(park: park) { c.about = wiki.0; c.guide = wiki.1 }
            c.fetched = Date()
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
        if let r = try? await fetchRain() { rain = r }
    }

    // Wikimedia Commons: geotagged photos near the start and the middle of the route.
    private func fetchPhotos(park: Park?) async throws -> [CommonsPhoto] {
        let mid = trail.coords[trail.coords.count / 2]
        var pages: [String: [String: Any]] = [:]
        for p in [trail.start, mid] {
            var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
            c.queryItems = [.init(name: "action", value: "query"), .init(name: "format", value: "json"),
                            .init(name: "generator", value: "geosearch"), .init(name: "ggscoord", value: "\(p.lat)|\(p.lon)"),
                            .init(name: "ggsradius", value: "600"), .init(name: "ggsnamespace", value: "6"),
                            .init(name: "ggslimit", value: "30"), .init(name: "prop", value: "imageinfo"),
                            .init(name: "iiprop", value: "url|extmetadata"), .init(name: "iiurlwidth", value: "640"),
                            .init(name: "iiextmetadatafilter", value: "Artist|LicenseShortName|Categories|ImageDescription|ObjectName")]
            let obj = try await Net.json(c.url!)
            for (_, v) in ((obj["query"] as? [String: Any])?["pages"] as? [String: [String: Any]]) ?? [:] {
                if let t = v["title"] as? String { pages[t] = v }
            }
        }
        let key = NameMatch.words(trail.name)
        var names = key
        for n in [park?.name ?? ""] + (trail.landmarks ?? []).map(\.name) { names.formUnion(NameMatch.words(n)) }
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
        var out: [CommonsPhoto] = []
        let dir = Self.folder(trail.id)
        for (i, (p, url, _)) in rows.prefix(10).enumerated() {
            guard let data = try? await Net.data(url) else { continue }
            var q = p
            q.file = "photo-\(i).jpg"
            try? data.write(to: dir.appendingPathComponent(q.file), options: .atomic)
            out.append(q)
        }
        return out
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

    // Open-Meteo hourly rain chance for today, for the busyness estimate (free, no key).
    private func fetchRain() async throws -> [Int: Double] {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [.init(name: "latitude", value: String(format: "%.3f", trail.start.lat)),
                        .init(name: "longitude", value: String(format: "%.3f", trail.start.lon)),
                        .init(name: "hourly", value: "precipitation_probability"), .init(name: "forecast_days", value: "1"),
                        .init(name: "timezone", value: TimeZone.current.identifier)]
        let obj = try await Net.json(c.url!)
        let h = obj["hourly"] as? [String: Any] ?? [:]
        let times = h["time"] as? [String] ?? [], probs = h["precipitation_probability"] as? [Any] ?? []
        var out: [Int: Double] = [:]
        for (t, p) in zip(times, probs) {
            if let hour = Int(t.suffix(5).prefix(2)), let v = (p as? NSNumber)?.doubleValue { out[hour] = v / 100 }
        }
        return out
    }
}

enum Net {
    static func data(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (d, r) = try await URLSession.shared.data(for: req)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return d
    }
    static func json(_ url: URL, headers: [String: String] = [:]) async throws -> [String: Any] {
        (try JSONSerialization.jsonObject(with: try await data(url, headers: headers)) as? [String: Any]) ?? [:]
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
    @State private var askDrive = false

    private var destination: LonLat { trail.parking?.coord ?? trail.start }
    private var shuttleStop: String? { SedonaShuttle.stop(names: [trail.name, trail.parking?.name ?? ""]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Getting there").font(.headline)
            if let p = trail.parking {
                Text("\(p.name.isEmpty ? "Public parking" : p.name), \(Units.shortDistance(p.distM)) from the trail start (OpenStreetMap).")
                    .font(.subheadline)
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
        .confirmationDialog("Directions to \(trail.parking?.name.isEmpty == false ? trail.parking!.name : "the trailhead")", isPresented: $askDrive) {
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
                        Text("From Wikimedia Commons, chosen because it was taken near this trail and its title or tags name the trail, the area or a landscape.")
                            .font(.caption).foregroundStyle(.secondary)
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
