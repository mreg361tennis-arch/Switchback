import Security
import SwiftUI
import SwitchbackCore
import WebKit

// MARK: - key storage

/// The OpenRouter key lives only in this phone's Keychain. It is never logged, shown in full or sent
/// anywhere but openrouter.ai.
enum KeyStore {
    private static let service = "io.github.mreg361tennis-arch.switchback.openrouter"

    static func save(_ key: String) {
        delete()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                kSecValueData as String: Data(key.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func load() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    /// "sk-or-…a1b2": enough to recognise, never enough to use.
    static var masked: String? {
        guard let k = load(), k.count > 8 else { return nil }
        return String(k.prefix(5)) + "…" + String(k.suffix(4))
    }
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
            c.queryItems = [URLQueryItem(name: "q", value: "site:alltrails.com/trail \(t.name) \(t.cityState.isEmpty ? "Arizona" : t.cityState)")]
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

    /// Opens a source for a trail; AllTrails goes through the lookup above.
    func load(_ source: ReviewSource, for trail: Trail) {
        load(source.url(for: trail))
        if source == .alltrails { lookingFor = trail }
    }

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
            web.load(URLRequest(url: u))   // didFinish then records the load time
        } else {
            loading = false
            loadSeconds = Date().timeIntervalSince(started)
            notFound = "AllTrails doesn't seem to have a page for \(t.name). The search results are below."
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
    /// Google shows a place's score as "4.8" followed by the count in brackets, "(276)".
    static func read(_ text: String) -> PageRating? {
        let pattern = #"\b([1-5][.,]\d)\s*(?:stars?)?\s*\n?\s*\(([\d,.]+)\)"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text),
              let rating = Double(text[r1].replacingOccurrences(of: ",", with: ".")),
              let count = Int(text[r2].replacingOccurrences(of: ",", with: "").replacingOccurrences(of: ".", with: ""))
        else { return nil }
        return PageRating(rating: rating, count: count)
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

    static func summarize(model: String, key: String, trail: String, page: String) async -> ModelResult {
        let started = Date()
        let prompt = """
        Below is the text of a Google Maps or AllTrails page for the hiking trail "\(trail)". \
        Reply with JSON only: {"rating": number or null, "count": integer or null, "summary": string}. \
        rating is the average star rating out of 5 shown on the page, count is the number of reviews shown. \
        summary is at most 3 short sentences on what reviewers say about the trail (views, difficulty, crowds, \
        parking, hazards), using only the page text. If the page has no reviews, say so.

        PAGE TEXT:
        \(page.prefix(12_000))
        """
        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: 90)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Switchback", forHTTPHeaderField: "X-Title")
        let body: [String: Any] = ["model": model, "messages": [["role": "user", "content": prompt]], "temperature": 0.2]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let secs = Date().timeIntervalSince(started)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if code != 200 {
                let msg = ((obj?["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(code)"
                let plain = code == 429 ? "Busy: rate limited, try again in a minute" : code == 401 ? "Key not accepted" : msg
                return ModelResult(model: model, seconds: secs, summary: "", error: plain)
            }
            let content = (((obj?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String) ?? ""
            return parse(content, model: model, seconds: secs)
        } catch {
            return ModelResult(model: model, seconds: Date().timeIntervalSince(started), summary: "", error: error.localizedDescription)
        }
    }

    static func parse(_ content: String, model: String, seconds: Double) -> ModelResult {
        var r = ModelResult(model: model, seconds: seconds, summary: content.trimmingCharacters(in: .whitespacesAndNewlines))
        if let a = content.firstIndex(of: "{"), let b = content.lastIndex(of: "}"),
           let obj = try? JSONSerialization.jsonObject(with: Data(content[a...b].utf8)) as? [String: Any] {
            r.rating = (obj["rating"] as? NSNumber)?.doubleValue
            r.count = (obj["count"] as? NSNumber)?.intValue
            if let s = obj["summary"] as? String { r.summary = s }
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
                Text("No rating on this page").font(.subheadline).foregroundStyle(.secondary)
            }
            Text(summary).font(.body)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - trail page section (layout a: the page itself)

struct ReviewsSection: View {
    var trail: Trail
    @AppStorage("reviewLoading") private var loadingMode = ReviewLoading.automatic.rawValue
    @StateObject private var page = PageHandle()
    @State private var source = ReviewSource.google
    @State private var started = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Reviews").font(.headline)
            Picker("Source", selection: $source) {
                ForEach(ReviewSource.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: source) { _, s in if started { page.load(s, for: trail) } }
            if started {
                if let nf = page.notFound {
                    Text(nf).font(.subheadline).foregroundStyle(.orange).accessibilityIdentifier("allTrailsNotFound")
                }
                WebBox(handle: page)
                    .frame(height: 440)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) {
                        Button { expanded = true } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right").padding(8)
                                .background(.regularMaterial, in: Circle())
                        }
                        .padding(8)
                        .accessibilityLabel("Expand reviews page")
                    }
                if let s = page.loadSeconds {
                    Text(String(format: "Page loaded in %.1f s", s)).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("inlineLoadTime")
                        .accessibilityValue(page.shownPage)
                }
            } else {
                Button { start() } label: { Label("Load \(source.rawValue) reviews", systemImage: "star.bubble") }
                    .accessibilityIdentifier("loadReviews")
            }
            NavigationLink { CompareReviewsView(trail: trail) } label: {
                Label("Compare review options (test)", systemImage: "stopwatch")
            }
            .accessibilityIdentifier("compareReviews")
        }
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.frame(in: .global).minY, initial: true) { _, y in
                if loadingMode == ReviewLoading.automatic.rawValue, !started, y < UIScreen.main.bounds.height { start() }
            }
        })
        .sheet(isPresented: $expanded) {
            NavigationStack {
                WebBox(handle: page).ignoresSafeArea(edges: .bottom)
                    .navigationTitle("\(source.rawValue) reviews").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { expanded = false } }
            }
        }
    }

    private func start() {
        started = true
        page.load(source, for: trail)
    }
}

// MARK: - the comparison test

struct CompareReviewsView: View {
    var trail: Trail
    @StateObject private var page = PageHandle()
    @State private var source = ReviewSource.google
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
                Text("Test only: opens this trail's page, then, when you tap Run, sends the page's text to the free models you pick through OpenRouter. Their providers receive that text. Nothing runs by itself, and full reviews aren't saved.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Page", selection: $source) { ForEach(ReviewSource.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .onChange(of: source) { _, s in page.load(s, for: trail); results = []; fromPage = nil; ran = false }

                Text("A · The page itself").font(.headline)
                if let nf = page.notFound { Text(nf).font(.subheadline).foregroundStyle(.orange).accessibilityIdentifier("allTrailsNotFound") }
                WebBox(handle: page).frame(height: 460).clipShape(RoundedRectangle(cornerRadius: 12))
                Text(page.loading ? "Loading…" : page.loadSeconds.map { String(format: "Page loaded in %.1f s", $0) } ?? "")
                    .font(.subheadline.weight(.medium)).accessibilityIdentifier("pageLoadTime")

                modelPicker
                Button { Task { await run() } } label: {
                    Label(running ? "Running…" : "Run comparison", systemImage: "play.fill").frame(maxWidth: .infinity)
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
    @AppStorage("reviewLoading") private var loadingMode = ReviewLoading.automatic.rawValue
    @AppStorage("downloadExtras") private var downloadExtras = true
    @State private var keyField = ""
    @State private var masked = KeyStore.masked

    var body: some View {
        Form {
            Section {
                Toggle("Terrain shading and contours in quick downloads", isOn: $downloadExtras)
            } footer: { Text("Used by the download button on trail cards. Trail and park pages ask each time.") }
            Section {
                Picker("Load reviews", selection: $loadingMode) {
                    ForEach(ReviewLoading.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
            } footer: { Text("Automatic loads the page when the Reviews section comes into view on a trail page.") }
            Section {
                if let m = masked {
                    HStack {
                        Text("Saved key")
                        Spacer()
                        Text(m).foregroundStyle(.secondary).font(.body.monospaced())
                    }
                    Button("Delete key", role: .destructive) { KeyStore.delete(); masked = nil }
                } else {
                    SecureField("Paste your OpenRouter key", text: $keyField)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save key") {
                        let k = keyField.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty else { return }
                        KeyStore.save(k); keyField = ""; masked = KeyStore.masked
                    }
                }
            } header: { Text("OpenRouter") } footer: {
                Text("Kept only in this phone's Keychain and used only for review summaries you ask for.")
            }
        }
        .navigationTitle("Settings")
    }
}

/// Picks an AllTrails trail page from search result links (DuckDuckGo wraps them as /l/?uddg=...).
enum AllTrailsMatch {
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
