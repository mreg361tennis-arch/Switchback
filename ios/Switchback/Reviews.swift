import Network
import UserNotifications
import CoreLocation
import PhotosUI
import Security
import SwiftUI
import SwitchbackCore
import UniformTypeIdentifiers
import WebKit

// MARK: - key storage

/// The OpenRouter key lives only in this phone's Keychain. It is never logged, shown in full or sent
/// anywhere but openrouter.ai.
enum KeyStore {
    static let openRouterService = "io.github.mreg361tennis-arch.switchback.openrouter"
    static let npsService = "io.github.mreg361tennis-arch.switchback.nps"
    static let tavilyService = "io.github.mreg361tennis-arch.switchback.tavily"
    static let exaService = "io.github.mreg361tennis-arch.switchback.exa"
    static let privateDataService = "io.github.mreg361tennis-arch.switchback.privatedata"

    static func save(_ key: String, service: String = openRouterService) {
        delete(service: service)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                kSecValueData as String: Data(key.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func load(service: String = openRouterService) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(service: String = openRouterService) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    /// "sk-or…a1b2": enough to recognise, never enough to use.
    static func maskedKey(service: String = openRouterService) -> String? {
        guard let k = load(service: service), k.count > 8 else { return nil }
        return String(k.prefix(5)) + "…" + String(k.suffix(4))
    }
    static var masked: String? { maskedKey() }
}

enum ReviewLoading: String, CaseIterable, Identifiable {
    case automatic = "Automatic", tap = "Tap to load"
    var id: String { rawValue }
}

// MARK: - web page

enum ReviewSource: String, CaseIterable, Identifiable {
    case google = "Google", googleTrailhead = "Google (trailhead)", alltrails = "AllTrails"
    var id: String { rawValue }

    /// The search opens centred on the trail, so a same-name place elsewhere is less likely.
    func url(for t: Trail) -> URL {
        let lat = String(format: "%.5f", t.start.lat), lon = String(format: "%.5f", t.start.lon)
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s }
        switch self {
        case .google:
            return URL(string: "https://www.google.com/maps/search/\(enc(t.name.replacingOccurrences(of: " ", with: "+")))/@\(lat),\(lon),14z")!
        case .googleTrailhead:
            let n = t.name.replacingOccurrences(of: " Trail", with: "") + " Trailhead"
            return URL(string: "https://www.google.com/maps/search/\(enc(n.replacingOccurrences(of: " ", with: "+")))/@\(lat),\(lon),14z")!
        case .alltrails:
            // AllTrails' own search opens its explore map, not the trail (Sharon, Dec 22 2026). So look the
            // trail page up with a web search limited to AllTrails trail pages, and open the matching result.
            var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
            // where it is, from the trail itself (its town and state, else its park), never a fixed state
            let whereText = [t.cityState, t.parkName ?? ""].first { !$0.isEmpty } ?? ""
            c.queryItems = [URLQueryItem(name: "q", value: "site:alltrails.com/trail \(t.name) \(whereText)")]
            return c.url!
        }
    }
}

/// Holds the web view so the comparison can read the page that is open, only when the user taps.
@MainActor
final class PageHandle: NSObject, ObservableObject, WKNavigationDelegate {
    let web: WKWebView
    @Published var loadSeconds: Double?
    @Published var loading = false
    /// Set when the AllTrails lookup found no page for this trail; the search results stay viewable.
    @Published var notFound: String?
    /// Host and path of the page shown, e.g. "alltrails.com/trail/us/arizona/soldier-pass-trail".
    @Published var shownPage = ""
    private var started = Date()
    private var lookingFor: Trail?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        web = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        web.navigationDelegate = self
        web.accessibilityIdentifier = "reviewPage"
    }

    func load(_ url: URL) {
        loadSeconds = nil
        notFound = nil
        lookingFor = nil
        loading = true
        started = Date()
        web.load(URLRequest(url: url))
    }

    /// Opens a source for a trail. AllTrails goes straight to the trail's page when it was found before;
    /// otherwise through the lookup above, and the page found is remembered for next time.
    func load(_ source: ReviewSource, for trail: Trail) {
        if source == .alltrails, let saved = AllTrailsMatch.savedURL(trail) { load(saved); return }
        load(source.url(for: trail))
        if source == .alltrails { lookingFor = trail; foundFor = trail }
    }
    private var foundFor: Trail?

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            if let t = self.lookingFor { self.lookingFor = nil; await self.pickAllTrailsResult(for: t); return }
            self.loading = false
            if self.loadSeconds == nil { self.loadSeconds = Date().timeIntervalSince(self.started) }
            self.shownPage = (self.web.url?.host ?? "").replacingOccurrences(of: "www.", with: "") + (self.web.url?.path ?? "")
        }
    }

    /// From the search results, the first AllTrails trail page whose address names the trail.
    private func pickAllTrailsResult(for t: Trail) async {
        let js = "Array.from(document.querySelectorAll('a')).map(a => a.href).join('\\n')"
        let hrefs = ((try? await web.evaluateJavaScript(js) as? String) ?? "").split(separator: "\n").map(String.init)
        if let u = AllTrailsMatch.best(hrefs, trail: t) {
            AllTrailsMatch.save(u, for: t)
            web.load(URLRequest(url: u))   // didFinish then records the load time
        } else {
            loading = false
            loadSeconds = Date().timeIntervalSince(started)
            notFound = "AllTrails doesn't seem to have a page for \(t.name). The search results are below."
            AllTrailsMatch.markMissing(t)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.loading = false }
    }

    /// The visible text of the open page.
    func pageText() async -> String {
        (try? await web.evaluateJavaScript("document.body ? document.body.innerText : ''") as? String) ?? ""
    }
}

struct WebBox: UIViewRepresentable {
    let handle: PageHandle
    func makeUIView(context: Context) -> WKWebView { handle.web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - reading the rating from the page itself

struct PageRating: Equatable {
    var rating: Double
    var count: Int
}

enum RatingReader {
    static func read(_ text: String) -> PageRating? {
        PageRatingText.read(text).map { PageRating(rating: $0.rating, count: $0.count) }
    }
}

// MARK: - OpenRouter

struct ModelResult: Identifiable {
    let id = UUID()
    var model: String
    var seconds: Double?
    var rating: Double?
    var count: Int?
    var summary: String
    var error: String?
    var basis: String? = nil
}

enum OpenRouter {
    struct ModelInfo: Identifiable, Hashable { var id: String; var name: String; var context: Int }

    /// Free models from OpenRouter's current list (no key needed to read it), largest context first.
    static func freeModels() async throws -> [ModelInfo] {
        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/models")!, timeoutInterval: 20)
        req.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let list = obj?["data"] as? [[String: Any]] ?? []
        return list.compactMap { m -> ModelInfo? in
            guard let id = m["id"] as? String else { return nil }
            let p = m["pricing"] as? [String: Any]
            let free = id.hasSuffix(":free") || ((p?["prompt"] as? String) == "0" && (p?["completion"] as? String) == "0")
            let modality = ((m["architecture"] as? [String: Any])?["output_modalities"] as? [String]) ?? ["text"]
            guard free, modality.contains("text"), id != "openrouter/auto" else { return nil }
            return ModelInfo(id: id, name: m["name"] as? String ?? id, context: m["context_length"] as? Int ?? 0)
        }
        .sorted { $0.context > $1.context }
    }

    /// Fastest free model in Sharon's comparison (Dec 22, 2026): 11-17 s with a useful summary.
    static let defaultModel = "nvidia/nemotron-3.5-super-vl:free"

    static func summarize(model: String, key: String, trail: String, page: String, timeout: TimeInterval = 30,
                          thinking: Bool = false) async -> ModelResult {
        let started = Date()
        let prompt = """
        Below is the text of a Google Maps or AllTrails page for the hiking trail "\(trail)". \
        Reply with JSON only: {"rating": number or null, "count": integer or null, "basis": "reviews" or "description" or "none", "summary": string}. \
        rating is the average star rating out of 5 shown on the page, count is the number of reviews shown. \
        basis says what the summary draws on: "reviews" only if the text holds reviews written by visitors; \
        "description" if it only holds the site's own description of the trail; "none" if neither. \
        summary is at most 3 short sentences on views, difficulty, crowds, parking and hazards, using only the page text. \
        Only say "reviewers" when basis is "reviews". When basis is "none", summary is an empty string.

        PAGE TEXT:
        \(page.prefix(12_000))
        """
        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Switchback", forHTTPHeaderField: "X-Title")
        // reasoning off and a short answer: most of the wait was the model thinking before it wrote
        var body: [String: Any] = ["model": model, "messages": [["role": "user", "content": prompt]], "temperature": 0.2,
                                   "max_tokens": 350]
        if thinking == false { body["reasoning"] = ["enabled": false] }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let secs = Date().timeIntervalSince(started)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if code != 200 {
                let msg = ((obj?["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(code)"
                // a model that has to reason refuses "reasoning off": ask again the default way
                if code == 400, !thinking, msg.lowercased().contains("reason") {
                    return await summarize(model: model, key: key, trail: trail, page: page, timeout: timeout, thinking: true)
                }
                let plain = code == 429 ? "Busy: rate limited, try again in a minute" : code == 401 ? "Key not accepted" : msg
                return ModelResult(model: model, seconds: secs, summary: "", error: plain)
            }
            let content = (((obj?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String) ?? ""
            return parse(content, model: model, seconds: secs)
        } catch {
            let timedOut = (error as? URLError)?.code == .timedOut
            return ModelResult(model: model, seconds: Date().timeIntervalSince(started), summary: "",
                               error: timedOut ? "No answer within \(Int(timeout)) seconds. Try again." : error.localizedDescription)
        }
    }

    static func parse(_ content: String, model: String, seconds: Double) -> ModelResult {
        var r = ModelResult(model: model, seconds: seconds, summary: content.trimmingCharacters(in: .whitespacesAndNewlines))
        if let a = content.firstIndex(of: "{"), let b = content.lastIndex(of: "}"),
           let obj = try? JSONSerialization.jsonObject(with: Data(content[a...b].utf8)) as? [String: Any] {
            r.rating = (obj["rating"] as? NSNumber)?.doubleValue
            r.count = (obj["count"] as? NSNumber)?.intValue
            r.basis = obj["basis"] as? String
            if let s = obj["summary"] as? String { r.summary = s }
            if r.basis == "none" { r.summary = "" }
        }
        return r
    }
}

// MARK: - review card (layout b)

struct ReviewCard: View {
    var source: String
    var rating: Double?
    var count: Int?
    var summary: String
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(source).font(.subheadline.weight(.semibold))
                Spacer()
                if let note { Text(note).font(.caption.weight(.semibold)).foregroundStyle(.orange) }
            }
            if let r = rating {
                HStack(spacing: 6) {
                    Text(String(format: "%.1f", r)).font(.system(size: 30, weight: .bold))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 1) {
                            ForEach(0..<5, id: \.self) { i in
                                Image(systemName: Double(i) + 0.75 <= r ? "star.fill" : Double(i) + 0.25 <= r ? "star.leadinghalf.filled" : "star")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        }
                        if let c = count { Text("\(c) review\(c == 1 ? "" : "s")\(c < 10 ? " · few reviews" : "")").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            } else {
                Text("Rating not read from the page").font(.subheadline).foregroundStyle(.secondary)
            }
            if !summary.isEmpty { Text(summary).font(.body) }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - trail page section: the page itself, a summary on tap, and the user's own reviews

/// A summary card kept on the phone so it shows offline: rating and count read from the page,
/// a short summary from the user's chosen free model, the page link and the day it was read.
struct SavedSummary: Codable, Hashable {
    var source: String
    var rating: Double?
    var count: Int?
    var summary: String
    var url: String
    var read: Date
    var mismatch: Bool
    var basis: String? = nil
}

/// AllTrails' own figures for one trail, kept on the phone (read from the same page as the reviews).
enum FiguresStore {
    static func key(_ trail: Trail) -> String { "alltrailsFigures-\(trail.id)" }
    static func load(_ trail: Trail) -> AllTrailsFigures? {
        UserDefaults.standard.data(forKey: key(trail)).flatMap { try? JSONDecoder().decode(AllTrailsFigures.self, from: $0) }
    }
    static func save(_ f: AllTrailsFigures, _ trail: Trail) {
        UserDefaults.standard.set(try? JSONEncoder().encode(f), forKey: key(trail))
    }
}

enum SummaryStore {
    static func key(_ trail: Trail, _ source: String) -> String { "summary-\(trail.id)-\(source)" }
    static func load(_ trail: Trail, _ source: String) -> SavedSummary? {
        UserDefaults.standard.data(forKey: key(trail, source)).flatMap { try? JSONDecoder().decode(SavedSummary.self, from: $0) }
    }
    static func save(_ s: SavedSummary, _ trail: Trail) {
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: key(trail, s.source))
    }
}

struct ReviewsSection: View {
    @EnvironmentObject var app: AppState
    var trail: Trail
    /// Called when a rating is read, so the star at the top of the page shows it.
    var onRated: () -> Void = {}
    @AppStorage("reviewLoading") private var loadingMode = ReviewLoading.automatic.rawValue
    @AppStorage("summaryModel") private var summaryModel = ""
    @StateObject private var page = PageHandle()
    @State private var mine = false
    @State private var started = false
    @State private var expanded = false
    @State private var summarizing = false
    @State private var summary: SavedSummary?
    @State private var summaryError: String?
    @State private var pageRating: PageRating?
    @State private var timing: String?
    @State private var figures: AllTrailsFigures?
    /// AllTrails has no page for this trail (looked up within two weeks): only her own reviews show.
    private var missing: Bool { page.notFound != nil || (summary == nil && AllTrailsMatch.knownMissing(trail)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Reviews").font(.headline)
            if !missing {
                Picker("Source", selection: $mine) {
                    Text("AllTrails").tag(false)
                    Text("Mine").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("reviewTabs")
            }
            if mine || missing {
                MyReviewsView(trail: trail)
            } else {
                if let summary {
                    summaryCard(summary)
                } else if let pr = pageRating {
                    // the rating and count as soon as the page is read; the summary follows
                    ReviewCard(source: "AllTrails", rating: pr.rating, count: pr.count,
                               summary: summarizing ? "Writing a short summary…" : "")
                }
                if let f = figures { figuresRow(f) }
                if started {
                    if page.loading && summary == nil {
                        HStack { ProgressView(); Text("Reading AllTrails…").foregroundStyle(.secondary) }.font(.subheadline)
                    }
                    summarizeButton()
                    if let timing { Text(timing).font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("reviewTiming") }
                    // the page itself loads out of sight; it opens full screen from here
                    WebBox(handle: page).frame(width: 1, height: 1).opacity(0.01).allowsHitTesting(false)
                } else if summary == nil {
                    Button { start() } label: { Label("Load AllTrails reviews", systemImage: "star.bubble") }
                        .accessibilityIdentifier("loadReviews")
                }
            }
        }
        .id("reviews")
        .onAppear {
            summary = SummaryStore.load(trail, ReviewSource.alltrails.rawValue)
            figures = FiguresStore.load(trail)
        }
        .task {
            // starts with the page, after the photo and map have begun; one page, for this trail only
            guard loadingMode == ReviewLoading.automatic.rawValue, !started, !AllTrailsMatch.knownMissing(trail) else { return }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !Task.isCancelled, !NetState.shared.constrained { start() }
        }
        .onChange(of: page.loadSeconds) { _, secs in
            guard let secs else { pageRating = nil; return }
            Task {
                let text = await page.pageText()
                // a suggested route's page has to be that same hike: both names in its address (checked when
                // it was picked) and a length within a quarter of ours, or the section stays hidden
                let pinned = AllTrailsMatch.isPinned(trail)
                if trail.isVia, !pinned, page.notFound == nil, page.shownPage.contains("/trail/") {
                    let ours = trail.lengthM / 1609.344
                    guard let mi = AllTrailsMatch.pageMiles(text), abs(mi - ours) <= 0.25 * ours else {
                        page.notFound = "Not the same hike"
                        AllTrailsMatch.markMissing(trail)
                        return
                    }
                }
                pageRating = RatingReader.read(text)
                // AllTrails' own figures from the same page, by fixed rules; only when its length agrees with ours
                // (within 40%), so they never come from another trail's page
                if page.notFound == nil, let f = AllTrailsFigures.read(text) {
                    let ours = trail.lengthM / 1609.344
                    if pinned || (f.miles.map({ abs($0 - ours) <= 0.4 * ours }) ?? true) {
                        FiguresStore.save(f, trail); figures = f
                    }
                }
                timing = String(format: "Page read in %.1f s", secs)
                if pageRating != nil, summary == nil { onRated() }
                if page.notFound == nil, KeyStore.load() != nil, !summarizing,
                   summary == nil || Date().timeIntervalSince(summary!.read) > 30 * 86_400 {
                    await summarize(text: text, pageSeconds: secs)
                } else if let pr = pageRating, var s = summary, s.rating != pr.rating || s.count != pr.count {
                    s.rating = pr.rating; s.count = pr.count; s.read = Date()   // fresher numbers, same summary
                    SummaryStore.save(s, trail); summary = s; onRated()
                }
            }
        }
        .sheet(isPresented: $expanded) {
            NavigationStack {
                WebBox(handle: page).ignoresSafeArea(edges: .bottom)
                    .navigationTitle("AllTrails").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { expanded = false } }
            }
        }
    }

    private func summaryCard(_ s: SavedSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ReviewCard(source: "AllTrails", rating: s.rating, count: s.count, summary: s.summary,
                       note: s.mismatch ? "May be another place" : nil)
            if s.basis == "description" {
                Text("From AllTrails' own description of the trail; the page text held no visitor reviews.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("Read \(s.read.formatted(date: .abbreviated, time: .omitted))").foregroundStyle(.secondary)
                Spacer()
                if let u = URL(string: s.url), u.host?.hasSuffix("alltrails.com") == true {
                    Menu {
                        Button { app.allTrailsURL = u; app.tab = .alltrails } label: {
                            Label("Export to Switchback", systemImage: "square.and.arrow.down")
                        }
                        Button { AllTrailsBrowser.openInApp(u) } label: { Label("Open in AllTrails app", systemImage: "arrow.up.forward.app") }
                        Link(destination: u) { Label("Open in Safari", systemImage: "safari") }
                    } label: { Label("Open on AllTrails", systemImage: "arrow.up.right.square") }
                        .accessibilityIdentifier("openAllTrails")
                }
            }
            .font(.caption)
        }
        .accessibilityIdentifier("summaryCard")
    }

    /// One compact row of AllTrails' own figures, labelled as theirs; ours stay the main numbers at the top.
    private func figuresRow(_ f: AllTrailsFigures) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("AllTrails lists").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(f.line).font(.subheadline).monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("allTrailsFigures")
    }

    @ViewBuilder private func summarizeButton() -> some View {
        if KeyStore.load() == nil {
            Text("Add your OpenRouter key in Settings to get a short summary of the reviews.").font(.caption).foregroundStyle(.secondary)
        } else if summarizing {
            HStack { ProgressView(); Text("Summarizing…") }.font(.subheadline)
        } else if summary != nil || summaryError != nil {
            Button { Task { await summarize(text: await page.pageText(), pageSeconds: page.loadSeconds ?? 0) } } label: {
                Label(summaryError == nil ? "Refresh summary" : "Try again", systemImage: "arrow.clockwise")
            }
            .font(.subheadline)
            .disabled(page.loading || page.loadSeconds == nil)
            .accessibilityIdentifier("summarizeReviews")
        }
        if let e = summaryError { Text(e).font(.caption).foregroundStyle(.orange) }
        if page.loadSeconds != nil {
            Button { expanded = true } label: { Label("See the full AllTrails page", systemImage: "doc.richtext") }
                .font(.subheadline)
                .accessibilityIdentifier("expandReviews")
        }
    }

    /// Sends this one page's text to the model once; the rating and count shown are only ever the ones
    /// read from the page itself. Nothing is fetched for other trails and the page text isn't kept.
    private func summarize(text: String, pageSeconds: Double) async {
        guard let key = KeyStore.load(), !text.isEmpty else { return }
        summarizing = true; summaryError = nil
        defer { summarizing = false }
        let model = summaryModel.isEmpty ? OpenRouter.defaultModel : summaryModel
        let r = await OpenRouter.summarize(model: model, key: key, trail: trail.name, page: text)
        if let e = r.error { summaryError = e; return }
        let fromPage = RatingReader.read(text)
        let words = NameMatch.words(trail.name)
        let mismatch = !words.isEmpty && words.isDisjoint(with: NameMatch.words(String(text.prefix(4000))))
        let s = SavedSummary(source: ReviewSource.alltrails.rawValue, rating: fromPage?.rating, count: fromPage?.count,
                             summary: r.summary, url: page.web.url?.absoluteString ?? "",
                             read: Date(), mismatch: mismatch, basis: r.basis)
        SummaryStore.save(s, trail)
        summary = s
        onRated()
        if let secs = r.seconds { timing = String(format: "Page read in %.1f s, summary in %.1f s", pageSeconds, secs) }
    }

    private func start() {
        guard !started else { return }
        started = true
        page.load(.alltrails, for: trail)
    }
}

/// Whether the phone is in Low Data Mode (then reviews wait for a tap).
final class NetState {
    static let shared = NetState()
    private let monitor = NWPathMonitor()
    private(set) var constrained = false
    private(set) var online = true
    private init() {
        monitor.pathUpdateHandler = { [weak self] p in self?.constrained = p.isConstrained; self?.online = p.status == .satisfied }
        monitor.start(queue: DispatchQueue(label: "netstate"))
    }
}

// MARK: - the user's own reviews (stars, notes, photos), kept on the phone

struct MyReviewsView: View {
    var trail: Trail
    @EnvironmentObject var store: DataStore
    @State private var writing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let mine = store.reviews(for: trail.id)
            if mine.isEmpty {
                Text("Your own notes on this trail, kept on this phone and shown offline.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(mine) { r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 2) {
                        ForEach(0..<5, id: \.self) { i in Image(systemName: i < r.stars ? "star.fill" : "star").font(.caption).foregroundStyle(.orange) }
                        Spacer()
                        Text(r.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                    }
                    if !r.notes.isEmpty { Text(r.notes) }
                    if !r.photos.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(r.photos, id: \.self) { f in
                                    if let img = UIImage(contentsOfFile: store.reviewPhotosDir.appendingPathComponent(f).path) {
                                        Image(uiImage: img).resizable().scaledToFill().frame(width: 90, height: 70).clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                .contextMenu { Button("Delete", role: .destructive) { store.deleteReview(r) } }
            }
            Button { writing = true } label: { Label("Write a review", systemImage: "square.and.pencil") }
                .accessibilityIdentifier("writeReview")
        }
        .sheet(isPresented: $writing) { WriteReviewView(trail: trail) }
    }
}

struct WriteReviewView: View {
    var trail: Trail
    @EnvironmentObject var store: DataStore
    @Environment(\.dismiss) private var dismiss
    @State private var stars = 0
    @State private var notes = ""
    @State private var picks: [PhotosPickerItem] = []

    var body: some View {
        NavigationStack {
            Form {
                Section("Rating") {
                    HStack {
                        ForEach(1...5, id: \.self) { i in
                            Button { stars = i } label: {
                                Image(systemName: i <= stars ? "star.fill" : "star").font(.title2).foregroundStyle(.orange)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(i) star\(i == 1 ? "" : "s")")
                        }
                    }
                }
                Section("Notes") {
                    TextField("Conditions, parking, what you'd tell a friend", text: $notes, axis: .vertical).lineLimit(3...8)
                }
                Section("Photos") {
                    PhotosPicker(selection: $picks, maxSelectionCount: 4, matching: .images) {
                        Label(picks.isEmpty ? "Add photos" : "\(picks.count) selected", systemImage: "photo.on.rectangle")
                    }
                }
            }
            .navigationTitle(trail.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(stars == 0 && notes.isEmpty && picks.isEmpty)
                }
            }
        }
    }

    private func save() async {
        var names: [String] = []
        for item in picks {
            guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) else { continue }
            let scale = min(1, 1600 / max(img.size.width, img.size.height))
            let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
            let small = UIGraphicsImageRenderer(size: size).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
            guard let jpg = small.jpegData(compressionQuality: 0.8) else { continue }
            let name = UUID().uuidString + ".jpg"
            try? jpg.write(to: store.reviewPhotosDir.appendingPathComponent(name), options: .atomic)
            names.append(name)
        }
        store.addReview(MyReview(trailId: trail.id, date: Date(), stars: stars, notes: notes, photos: names))
        dismiss()
    }
}

// MARK: - the comparison test

struct CompareReviewsView: View {
    var trail: Trail
    @StateObject private var page = PageHandle()
    private let source = ReviewSource.alltrails
    @State private var models: [OpenRouter.ModelInfo] = []
    @State private var chosen: Set<String> = []
    @State private var modelError: String?
    @State private var results: [ModelResult] = []
    @State private var fromPage: PageRating?
    @State private var running = false
    @State private var ran = false

    private var hasKey: Bool { KeyStore.load() != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Times free models on \(trail.name)'s AllTrails page, with thinking off where a model allows it. When you tap Run, the page's text goes to the models you pick through OpenRouter. Nothing runs by itself, and full reviews aren't saved.")
                    .font(.caption).foregroundStyle(.secondary)

                Text("A · The page itself").font(.headline)
                if let nf = page.notFound { Text(nf).font(.subheadline).foregroundStyle(.orange).accessibilityIdentifier("allTrailsNotFound") }
                WebBox(handle: page).frame(height: 460).clipShape(RoundedRectangle(cornerRadius: 12))
                Text(page.loading ? "Loading…" : page.loadSeconds.map { String(format: "Page loaded in %.1f s", $0) } ?? "")
                    .font(.subheadline.weight(.medium)).accessibilityIdentifier("pageLoadTime")

                modelPicker
                Button { Task { await run() } } label: {
                    Label(running ? "Running…" : "Run comparison", systemImage: "play.fill").frame(maxWidth: .infinity).foregroundStyle(.white)
                }
                .buttonStyle(.borderedProminent)
                .disabled(running || page.loading)
                .accessibilityIdentifier("runComparison")

                if ran {
                    Text("B · Rating and summary card").font(.headline)
                    if let p = fromPage {
                        Text("Read from the page: \(String(format: "%.1f", p.rating)) stars, \(p.count) reviews").font(.subheadline)
                    } else {
                        Text("No rating found in the page text.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(results) { r in resultView(r) }
                }
            }
            .padding()
        }
        .navigationTitle("Compare reviews")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            page.load(source, for: trail)
            if hasKey {
                do {
                    models = try await OpenRouter.freeModels()
                    chosen = Set(models.prefix(3).map(\.id))
                } catch { modelError = "Couldn't read OpenRouter's model list: \(error.localizedDescription)" }
            }
        }
    }

    @ViewBuilder private var modelPicker: some View {
        if !hasKey {
            Text("No OpenRouter key yet, so the run shows a marked sample summary. Add your key in Saved › Settings.")
                .font(.footnote).foregroundStyle(.orange)
        } else if let e = modelError {
            Text(e).font(.footnote).foregroundStyle(.red)
        } else if models.isEmpty {
            ProgressView("Reading free models…")
        } else {
            DisclosureGroup("Free models (\(chosen.count) picked of \(models.count))") {
                ForEach(models.prefix(25)) { m in
                    Button { if chosen.contains(m.id) { chosen.remove(m.id) } else if chosen.count < 4 { chosen.insert(m.id) } } label: {
                        HStack {
                            Image(systemName: chosen.contains(m.id) ? "checkmark.circle.fill" : "circle")
                            Text(m.name).font(.subheadline).lineLimit(1)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func resultView(_ r: ModelResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(r.model).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer()
                if let s = r.seconds { Text(String(format: "%.1f s", s)).font(.caption.monospacedDigit()) }
            }
            if let e = r.error {
                Text(e).font(.subheadline).foregroundStyle(.red)
            } else {
                ReviewCard(source: source.rawValue, rating: fromPage?.rating ?? r.rating, count: fromPage?.count ?? r.count,
                           summary: r.summary, note: r.model == "sample" ? "SAMPLE, not a real summary" : nil)
                if let p = fromPage, r.model != "sample" {
                    let ok = r.rating.map { abs($0 - p.rating) < 0.05 } ?? false
                    let okCount = r.count == p.count
                    Text("Model said \(r.rating.map { String(format: "%.1f", $0) } ?? "–") stars \(ok ? "✓" : "✗"), \(r.count.map(String.init) ?? "–") reviews \(okCount ? "✓" : "✗")")
                        .font(.caption).foregroundStyle(ok && okCount ? Color.green : Color.orange)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("result-\(r.model)")
    }

    private func run() async {
        running = true
        defer { running = false; ran = true }
        let text = await page.pageText()
        fromPage = RatingReader.read(text)
        guard let key = KeyStore.load() else {
            results = [ModelResult(model: "sample", seconds: nil, rating: fromPage?.rating, count: fromPage?.count,
                                   summary: "Sample text to show the layout: reviewers praise the views from the top, warn that the middle section is steep and exposed, and say the small lot fills early on weekends.")]
            return
        }
        let ids = models.filter { chosen.contains($0.id) }.map(\.id)
        results = ids.map { ModelResult(model: $0, seconds: nil, summary: "Waiting…") }
        await withTaskGroup(of: ModelResult.self) { g in
            for id in ids { g.addTask { await OpenRouter.summarize(model: id, key: key, trail: trail.name, page: text) } }
            for await r in g {
                if let i = results.firstIndex(where: { $0.model == r.model }) { results[i] = r }
            }
        }
    }
}

// MARK: - settings

struct SettingsView: View {
    @EnvironmentObject var store: DataStore
    @AppStorage("reviewLoading") private var loadingMode = ReviewLoading.automatic.rawValue
    @AppStorage("recapSatellite") private var recapSatellite = true
    @AppStorage("downloadExtras") private var downloadExtras = true
    @State private var masked = KeyStore.masked
    @AppStorage(LookupSettings.webEveryHike) private var webEveryHike = true
    @AppStorage(LookupSettings.showDetails) private var showLookupDetails = true
    @State private var keysTick = 0
    @AppStorage("permissionsRowHidden") private var permissionsRowHidden = false
    @State private var locationAlways = true
    @State private var notificationsOn = true
    @State private var backupURL: URL?
    @State private var backupNote: String?
    @State private var pickingBackup = false
    @AppStorage(AppPromptHider.settingKey) private var hideAppPrompts = true

    var body: some View {
        Form {
            // a permission she turned down isn't asked again; this row takes her to the iPhone's settings instead
            if !permissionsRowHidden && (!locationAlways || !notificationsOn) {
                Section {
                    Button {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    } label: {
                        Label(!locationAlways && !notificationsOn ? "Turn on Always location and notifications"
                              : !locationAlways ? "Set location to Always" : "Turn on notifications",
                              systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("openPhoneSettings")
                    Button("Hide this", role: .cancel) { permissionsRowHidden = true }.font(.footnote)
                } footer: {
                    Text("Always lets a hike keep recording and warn you off-trail with the screen off; notifications carry those warnings and the sunset alert. Hiking works with location while using the app.")
                }
            }
            Section {
                Button { do { backupURL = try store.makeBackup() } catch { backupNote = "Couldn't make the backup: \(error.localizedDescription)" } } label: {
                    Label("Make a backup", systemImage: "externaldrive.badge.plus")
                }
                .accessibilityIdentifier("makeBackup")
                if let u = backupURL {
                    ShareLink(item: u) { Label("Save or send the backup file", systemImage: "square.and.arrow.up") }
                }
                Button { pickingBackup = true } label: { Label("Restore from a backup", systemImage: "arrow.counterclockwise") }
                if let n = backupNote { Text(n).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Backup") } footer: {
                Text("One file with your hikes, reviews and their photos, routes, pins, saved trails and settings. Restoring adds what's missing and changes nothing already here. Your OpenRouter and NPS keys stay in the Keychain and aren't in it.")
            }
            .copyPicker(isPresented: $pickingBackup, types: [.json]) { urls in
                guard let u = urls.first else { return }
                do { backupNote = try store.restore(from: u) } catch { backupNote = "That file couldn't be read as a Switchback backup." }
            }
            Section {
                Toggle("Terrain shading and contours in quick downloads", isOn: $downloadExtras)
            } footer: { Text("Used by the download button on trail cards. Trail and park pages ask each time.") }
                .task {
                    let s = CLLocationManager().authorizationStatus
                    locationAlways = s == .authorizedAlways || s == .notDetermined
                    let n = await UNUserNotificationCenter.current().notificationSettings()
                    notificationsOn = n.authorizationStatus != .denied
                }
            Section {
                Picker("Load reviews", selection: $loadingMode) {
                    ForEach(ReviewLoading.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
            } footer: { Text("Automatic reads a trail's AllTrails page when you open the trail, except in Low Data Mode. Loops the app made and routes you drew aren't looked up; a suggested route shows reviews only when AllTrails has that same hike. Summaries are written with the model's thinking off, for speed.") }
            Section {
                Picker("Recap map", selection: $recapSatellite) {
                    Text("Satellite").tag(true)
                    Text("Switchback map").tag(false)
                }
            } footer: { Text("The map a hike's recap plays on. Satellite needs internet; without it the recap uses the Switchback map.") }
            KeySection(title: "OpenRouter", service: KeyStore.openRouterService,
                       note: "Kept only in this phone's Keychain. Used for review summaries you ask for, and to read names out of web results when a hike is looked up.",
                       onChange: { masked = KeyStore.masked })
            if masked != nil, let t = store.recentTrails.first(where: { !$0.isCombo && !$0.isCustom && !$0.isVia }) {
                Section {
                    NavigationLink { CompareReviewsView(trail: t) } label: { Label("Time free summary models", systemImage: "stopwatch") }
                        .accessibilityIdentifier("compareReviews")
                }
            }
            KeySection(title: "National Park Service alerts", service: KeyStore.npsService,
                       note: "Kept only in this phone's Keychain. Used for closures and alerts on National Park Service trail pages.")
            Section {
                Toggle("Check every hike on the web", isOn: $webEveryHike)
                    .accessibilityIdentifier("webEveryHike")
                Toggle("Show lookup details", isOn: $showLookupDetails)
                    .accessibilityIdentifier("showLookupDetails")
            } header: { Text("Hike look-up") } footer: {
                Text(WebLookup.hasKey || keysTick < 0
                     ? "On: when you're online, Tavily (or Exa) checks where each new hike from an AllTrails page is, even when your map found it; if they disagree you choose. Off: the web only when your map and Apple's search can't place it. Details: a small line at the bottom of the card with what placed the hike and how long it took."
                     : "Needs a Tavily or Exa key below. Details: a small line at the bottom of the card with what placed the hike and how long it took.")
            }
            Section {
                Toggle("Hide \"open in the app\" prompts", isOn: $hideAppPrompts)
                    .accessibilityIdentifier("hideAppPrompts")
            } header: { Text("AllTrails tab") } footer: {
                Text("Hides AllTrails' banners and pop-ups asking you to use their app. Sign-in, membership, cookie notices, alerts and the GPX export stay as they are. Takes effect the next time Switchback opens.")
            }
            KeySection(title: "Hike look-up: Tavily", service: KeyStore.tavilyService,
                       note: "Optional. Answers are read once, for names only, and not kept.", onChange: { keysTick += 1 })
            KeySection(title: "Hike look-up: Exa", service: KeyStore.exaService,
                       note: "Optional backup when Tavily doesn't answer, same use.", onChange: { keysTick += 1 })
            KeySection(title: "Private trail data", service: KeyStore.privateDataService,
                       note: "A read-only GitHub key for your private trail data (the state and USGS trails you approved). Kept only in this phone's Keychain and sent only to GitHub. Without it, the public trail data is used.",
                       onChange: { Task { await store.refreshPrivateData() } })
            if let s = store.privateDataStatus {
                Section { Text(s).font(.footnote).foregroundStyle(.secondary) }
            }
            // the version and build this phone runs, from the app's own Info.plist
            Section {
                Text("Switchback \(AppVersion.line)")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityIdentifier("appVersion")
            }
            .listRowBackground(Color.clear)
        }
        .navigationTitle("Settings")
    }
}

/// Picks an AllTrails trail page from search result links (DuckDuckGo wraps them as /l/?uddg=...).
enum AllTrailsMatch {
    private static func key(_ t: Trail) -> String { "alltrailsURL-\(t.id)" }
    /// The trail's AllTrails page, once found, so later visits skip the web search.
    static func savedURL(_ t: Trail) -> URL? {
        UserDefaults.standard.string(forKey: key(t)).flatMap(URL.init(string:)).flatMap { $0.host?.hasSuffix("alltrails.com") == true ? $0 : nil }
    }
    static func save(_ u: URL, for t: Trail) { UserDefaults.standard.set(u.absoluteString, forKey: key(t)) }
    /// No AllTrails page was found: don't search again for two weeks.
    static func markMissing(_ t: Trail) { UserDefaults.standard.set(Date(), forKey: "alltrailsMissing-\(t.id)") }
    /// The page she opened the card from (Open in Switchback): always this trail's page, so no checks hide it.
    static func pin(_ u: URL, for t: Trail) {
        save(u, for: t)
        UserDefaults.standard.set(true, forKey: "alltrailsPinned-\(t.id)")
        UserDefaults.standard.removeObject(forKey: "alltrailsMissing-\(t.id)")
    }
    static func isPinned(_ t: Trail) -> Bool { UserDefaults.standard.bool(forKey: "alltrailsPinned-\(t.id)") }
    static func knownMissing(_ t: Trail) -> Bool {
        if isPinned(t) { return false }
        return (UserDefaults.standard.object(forKey: "alltrailsMissing-\(t.id)") as? Date).map { Date().timeIntervalSince($0) < 14 * 86_400 } ?? false
    }

    /// The hike's length on an AllTrails page ("Length 4.0 mi"), in miles.
    static func pageMiles(_ text: String) -> Double? {
        guard let r = text.range(of: #"Length\s*([0-9]+(?:\.[0-9]+)?)\s*mi"#, options: .regularExpression) else { return nil }
        let num = text[r].filter { $0.isNumber || $0 == "." }
        return Double(num)
    }

    static func best(_ hrefs: [String], trail: Trail) -> URL? {
        let want = words(trail.name)
        for h in hrefs {
            var s = h
            if let c = URLComponents(string: h), let u = c.queryItems?.first(where: { $0.name == "uddg" })?.value { s = u }
            guard let u = URL(string: s), u.scheme == "https", let host = u.host,
                  host == "www.alltrails.com" || host == "alltrails.com", u.path.hasPrefix("/trail/") else { continue }
            let slug = words(u.lastPathComponent.replacingOccurrences(of: "-", with: " "))
            if !want.isEmpty, want.isSubset(of: slug) { return u }
        }
        return nil
    }

    /// Name words that matter ("Soldier Pass Trail" -> soldier, pass), with "soldiers" read as "soldier".
    static func words(_ s: String) -> Set<String> {
        let skip: Set<String> = ["trail", "the", "and", "loop", "via", "to", "of", "no"]
        let w = s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
        return Set(String(w).split(separator: " ").map { x -> String in
            var t = String(x); if t.count > 4, t.hasSuffix("s") { t.removeLast() }; return t
        }.filter { !skip.contains($0) && $0.count > 1 })
    }
}


/// A Keychain key field for one service: paste and save (checked right away), or see it masked and delete it.
struct KeySection: View {
    let title: String
    let service: String
    let note: String
    var onChange: () -> Void = {}
    @State private var field = ""
    @State private var masked: String?
    @State private var status: String?
    @State private var checking = false
    var body: some View {
        Section {
            if let m = masked {
                HStack { Text("Saved key"); Spacer(); Text(m).foregroundStyle(.secondary).font(.body.monospaced()) }
                Button("Delete key", role: .destructive) { KeyStore.delete(service: service); masked = nil; status = nil; onChange() }
            } else {
                SecureField("Paste your key", text: $field).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save key") { Task { await save() } }.disabled(checking)
            }
            if checking { HStack { ProgressView(); Text("Checking…").foregroundStyle(.secondary) } }
            else if let s = status { Text(s).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text(title) } footer: { Text(note) }
        .onAppear { masked = KeyStore.maskedKey(service: service) }
    }

    private func save() async {
        // spaces and line breaks that come along with a paste are never part of a key
        let k = String(field.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        guard !k.isEmpty else { return }
        KeyStore.save(k, service: service); field = ""
        masked = KeyStore.maskedKey(service: service); onChange()
        checking = true
        let r = await KeyCheck.run(service: service, key: k)
        checking = false
        switch r {
        case .works: status = "Saved! Key works."
        case .rejected:
            KeyStore.delete(service: service); masked = nil; onChange()
            status = "That key didn't work. Check that no character is missing, then paste it again."
        case .noAccess:
            status = "Saved! The key works, but it can't read the private trail data yet: on GitHub, give it read access to the contents of switchback-state-data."
        case .unchecked: status = "Saved. It couldn't be checked yet (no signal, or the service is busy), so it stays as saved."
        }
    }
}

/// The cheapest call that shows a key works. A refusal (401, 403) means the key is wrong; anything else (no signal,
/// a busy service) only means it couldn't be checked. The key goes only to its own service and is never shown or logged.
enum KeyCheck {
    enum Result { case works, rejected, noAccess, unchecked }

    static func run(service: String, key: String) async -> Result {
        switch service {
        case KeyStore.npsService:
            return await call("https://developer.nps.gov/api/v1/parks?parkCode=grca&limit=1", headers: ["X-Api-Key": key])
        case KeyStore.openRouterService:
            let r = await code("https://openrouter.ai/api/v1/key", headers: ["Authorization": "Bearer \(key)"])
            if r == 404 { return await call("https://openrouter.ai/api/v1/auth/key", headers: ["Authorization": "Bearer \(key)"]) }
            return result(r)
        case KeyStore.tavilyService:
            let r = await code("https://api.tavily.com/usage", headers: ["Authorization": "Bearer \(key)"])
            if r == 404 || r == 405 {
                return await call("https://api.tavily.com/search", headers: ["Authorization": "Bearer \(key)"],
                                  body: ["query": "hiking trail", "max_results": 1, "search_depth": "basic"])
            }
            return result(r)
        case KeyStore.exaService:
            return await call("https://api.exa.ai/search", headers: ["x-api-key": key], body: ["query": "hiking trail", "numResults": 1])
        case KeyStore.privateDataService:
            switch await PrivateData.repoVisible(key: key) {
            case .notThere: return .works
            case .keyRejected: return .rejected
            case .noAccess: return .noAccess
            default: return .unchecked
            }
        default: return .unchecked
        }
    }

    private static func result(_ code: Int?) -> Result {
        guard let c = code else { return .unchecked }
        if c == 200 { return .works }
        if c == 401 || c == 403 { return .rejected }
        return .unchecked
    }
    private static func call(_ url: String, headers: [String: String], body: [String: Any]? = nil) async -> Result {
        result(await code(url, headers: headers, body: body))
    }
    private static func code(_ url: String, headers: [String: String], body: [String: Any]? = nil) async -> Int? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 12)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (_, r) = try? await URLSession.shared.data(for: req) else { return nil }
        return (r as? HTTPURLResponse)?.statusCode
    }
}


/// "version 0.7.7 (26)", read from the app's Info.plist, as iOS and Feather show it.
enum AppVersion {
    static var line: String {
        let i = Bundle.main.infoDictionary ?? [:]
        let v = i["CFBundleShortVersionString"] as? String ?? "?", b = i["CFBundleVersion"] as? String ?? "?"
        return "version \(v) (\(b))"
    }
}
