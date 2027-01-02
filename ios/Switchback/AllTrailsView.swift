import SwiftUI
import SwitchbackCore
import UIKit
import WebKit

/// AllTrails' own website in a tab. She signs in there herself (the page keeps its sign-in in the web view's
/// normal cookie storage; Switchback never reads it). "Open in Switchback" reads the open trail page's name and
/// figures (never its route line or map data) and opens our own matching card, or a new card with a probable
/// route, labeled as ours. "Export GPX" in the menu presses AllTrails' own export controls once per tap.
struct AllTrailsView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var app: AppState
    @StateObject private var web = AllTrailsBrowser.shared

    var body: some View {
        NavigationStack {
            AllTrailsWebView(browser: web)
                .overlay(alignment: .bottom) { if let m = web.message { notice(m).padding(10).transition(.move(edge: .bottom).combined(with: .opacity)) } }
                .safeAreaInset(edge: .bottom, spacing: 0) { bar }
                .navigationBarHidden(true)
                .animation(.snappy, value: web.message)
                .sheet(item: $web.notFound) { nf in
                    PlaceNotFoundSheet(notFound: nf, exportGPX: { web.notFound = nil; web.export() },
                                       openGPX: { data in web.notFound = nil; Task { @MainActor in await GPXOpener.open(data, store: store, app: app) } })
                }
                .sheet(isPresented: Binding(get: { !web.choices.isEmpty }, set: { if !$0 { web.choices = []; web.choicesArePlaces = false } })) {
                    if let page = web.choicePage {
                        MatchChoiceSheet(page: page, choices: web.choices, guesses: web.choicesAreGuesses,
                                         placesNote: web.choicesArePlaces ? web.placeChoiceNote : nil,
                                         pick: { web.pick($0, store: store, app: app) },
                                         none: { Task { await web.noneOfThese(store: store, app: app) } })
                    }
                }
        }
        .onAppear {
            web.onFile = { data in Task { @MainActor in await GPXOpener.open(data, store: store, app: app) } }
            if let u = app.allTrailsURL { web.load(u); app.allTrailsURL = nil } else { web.loadHomeIfEmpty() }
            // UI test pictures: the choice between two close routes
            if Config.isUITest, ProcessInfo.processInfo.arguments.contains("-ChoiceDemo") {
                let fay = store.trails.filter { $0.name.hasPrefix("Fay Canyon") || $0.name.hasPrefix("Boynton Canyon") }.prefix(2)
                web.choicePage = AllTrailsPage(name: "Fay Canyon Trail", miles: 2.2, gainFeet: 150, routeType: "Out & back",
                                               near: "Sedona, Arizona", region: "arizona", url: "https://www.alltrails.com/trail/us/arizona/demo")
                web.choices = Array(fay)
            }
            // UI test pictures (0.7.6): several places fit a name, and no place found
            if Config.isUITest, ProcessInfo.processInfo.arguments.contains("-PlacesDemo") {
                let page = AllTrailsPage(name: "Falls Trail", miles: 3.2, gainFeet: 1000, routeType: "Loop", near: nil,
                                         region: "pennsylvania", url: "https://www.alltrails.com/trail/us/pennsylvania/demo")
                let spots = [(LonLat(-76.2911, 41.3299), "Benton"), (LonLat(-75.9877, 41.0436), "Wilkes-Barre"), (LonLat(-77.3, 40.9), "Millheim")]
                web.placeChoiceNote = PlaceChoice.note(page, count: 67) + " The web was searched (Tavily: searched, 5 results)."
                web.placeChoiceBy = "OpenStreetMap (your map or the trail-name list)"
                web.choicePage = page; web.choicesArePlaces = true
                web.choices = spots.enumerated().map { i, s in PlaceChoice.card(page, at: s.0, town: s.1, index: i, id: "at-demo") }
            }
            if Config.isUITest, ProcessInfo.processInfo.arguments.contains("-PickedDemo") {
                // two places fit; she picks the first, where our map has the trail, and the card opens with its line
                let page = AllTrailsPage(name: "Devil's Bridge Trail", miles: 1.6, gainFeet: 371, routeType: "Out & back", near: nil,
                                         region: "arizona", url: "https://www.alltrails.com/trail/us/arizona/picked-demo")
                let spots = [(LonLat(-111.8128, 34.9026), "Sedona"), (LonLat(-111.65, 35.2), "Flagstaff")]
                web.placeChoiceNote = "The map puts it near Sedona, but the web points near Flagstaff, and its names fit both. Pick the one you mean."
                web.placeChoiceBy = "OpenStreetMap (your map or the trail-name list)"
                web.choicePage = page; web.choicesArePlaces = true
                web.choices = spots.enumerated().map { i, s in PlaceChoice.card(page, at: s.0, town: s.1, index: i, id: "at-picked") }
            }
            if Config.isUITest, ProcessInfo.processInfo.arguments.contains("-NotFoundDemo") {
                let page = AllTrailsPage(name: "Sentier des Douaniers", miles: 5.6, gainFeet: 400, routeType: "Out & back", near: nil,
                                         region: "brittany", url: "https://www.alltrails.com/trail/france/demo")
                web.notFound = PlaceNotFound(page: page, why: "Its names weren't found together on your map, in the trail-name list or in Apple's map search, and the page names no town. The web wasn't searched: no Tavily or Exa key is saved.")
            }
        }
        .onChange(of: app.allTrailsURL) { _, u in if let u { web.load(u); app.allTrailsURL = nil } }
        .onAppear { if let u = app.lookUpAgainURL { web.matchWhenLoaded = true; web.load(u); app.lookUpAgainURL = nil } }
        .onChange(of: app.lookUpAgainURL) { _, u in if let u { web.matchWhenLoaded = true; web.load(u); app.lookUpAgainURL = nil } }
        // Look up again: once the trail page has loaded, the same steps as tapping Open in Switchback, afresh
        .onChange(of: web.pageLoads) { _, _ in
            guard web.matchWhenLoaded, web.trailURL != nil else { return }
            web.matchWhenLoaded = false
            Task { try? await Task.sleep(for: .seconds(2)); await web.openInSwitchback(store: store, app: app, fresh: true) }
        }
    }

    /// One slim row: back and forward, the export on a trail page, and everything else in one menu.
    private var bar: some View {
        HStack(spacing: 4) {
            iconButton("chevron.backward", "Back", enabled: web.canGoBack) { web.view.goBack() }
            iconButton("chevron.forward", "Forward", enabled: web.canGoForward) { web.view.goForward() }
            Spacer(minLength: 8)
            if web.trailURL != nil { openButton }
            Menu {
                if web.trailURL != nil {
                    Button { web.export() } label: { Label("Export GPX (AllTrails Plus or Peak)", systemImage: "square.and.arrow.down") }
                        .disabled(web.exporting || web.matching)
                }
                Button { web.view.reload() } label: { Label("Reload", systemImage: "arrow.clockwise") }
                Toggle(isOn: Binding(get: { web.desktop }, set: { web.setDesktop($0) })) { Label("Desktop site", systemImage: "desktopcomputer") }
                if let u = web.trailURL {
                    Button { AllTrailsBrowser.openInApp(u) } label: { Label("Open in AllTrails app", systemImage: "arrow.up.forward.app") }
                }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .accessibilityLabel("More")
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 48)
        // a toolbar keeps to one slim row: its text grows with the phone's text size only up to a point
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func iconButton(_ name: String, _ label: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.body.weight(.semibold)).frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    /// Always one line: the full label when it fits, "Open" at large text sizes, else just the icon.
    private var openButton: some View {
        Button { Task { await web.openInSwitchback(store: store, app: app) } } label: {
            Group {
                if web.exporting || web.matching {
                    ProgressView().tint(.white).frame(width: 36)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Label("Open in Switchback", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        Label("Open", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .foregroundStyle(.white)
            .background(Color.brand, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(web.exporting || web.matching)
        .accessibilityLabel("Open in Switchback")
        .accessibilityIdentifier("openInSwitchback")
    }

    /// A small card over the bottom of the page: what happened, and the one thing to tap next.
    private func notice(_ m: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(m).font(.footnote).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                if let d = web.details {
                    Button { UIPasteboard.general.string = d } label: {
                        Text("Copy details").font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("copyExportDetails")
                }
                Button { web.message = nil; web.offerApp = false } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 30, height: 26)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .accessibilityIdentifier("allTrailsNotice")
    }
}

struct AllTrailsWebView: UIViewRepresentable {
    let browser: AllTrailsBrowser
    func makeUIView(context: Context) -> WKWebView { browser.view }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

@MainActor
final class AllTrailsBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
    /// One page for the life of the app, so the tab stays where she left it.
    static let shared = AllTrailsBrowser()

    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var trailURL: URL?
    @Published var exporting = false
    @Published var message: String?
    @Published var offerApp = false
    /// Open in Switchback is reading the page and finding our trail.
    @Published var matching = false
    /// Two or three of our routes about as likely: she picks one on a map.
    @Published var choices: [Trail] = []
    var choicePage: AllTrailsPage?
    /// the choices are best guesses (a loop with no known start): the sheet says so, and a pick stays a best guess
    var choicesAreGuesses = false
    /// the choices are places that fit the hike's name (0.7.6): a pick opens the card there
    var choicesArePlaces = false
    var placeChoiceNote = ""
    var placeChoiceBy = ""
    /// a place she picked (0.7.6): what the card says about it, and whether our route there fits fully
    var pickedNote: String?
    var pickedSure = false
    /// no place found (0.7.6): the "Place not found" card, shown until she closes it
    @Published var notFound: PlaceNotFound?
    /// set by Look up again: match as soon as the trail page loads
    var matchWhenLoaded = false
    @Published var pageLoads = 0
    /// how this look-up placed the hike, kept on the card it opens (never the search text)
    var lookup: LookupInfo?
    var lookupStarted = Date()
    /// Look up again: a new card even where one was made before
    var freshLookup = false
    var lastPlace: LonLat?
    /// what the web's text named for this hike (trailhead, trails in walking order): only names, read once, never kept
    var webNames: LookupNames?
    /// which search gave the checked web start, for the look-up line ("Tavily", "Exa")
    var webStartBy: String?
    /// this look-up's web searches, each read once: placing, the second check and the start share them; never kept
    var webCache: [String: (results: [WebResult], answer: String?)] = [:]
    /// what each web source did in this look-up (0.7.6), and what its printed coordinates came to: said on the card
    var webAnswers: [(String, WebAnswer)] = []
    var coordVerdict: WebCoords.Verdict?
    var webNamesPlaced: Bool?
    /// the web check to run behind the card once it opens (the page's town and the title agree on the place)
    var lateCheck: (AllTrailsPage, LonLat)?
    weak var storeRef: DataStore?
    @Published private(set) var desktop = UserDefaults.standard.bool(forKey: "allTrailsDesktop")
    var onFile: ((Data) -> Void)?

    let view: WKWebView
    private var fileArrived = false
    private var downloadURLs: [ObjectIdentifier: URL] = [:]

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()   // her sign-in stays between visits, as in Safari
        let ucc = WKUserContentController()
        // a file the page makes in memory (a blob: or data: link with a download name) is handed over only
        // when it is a GPX file, at the moment the page itself downloads it
        ucc.addUserScript(WKUserScript(source: Self.catchScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // AllTrails' "better in the app" prompts hidden (0.7.7, Settings › AllTrails tab); nothing else on the page changes
        if UserDefaults.standard.object(forKey: AppPromptHider.settingKey) as? Bool ?? true {
            ucc.addUserScript(WKUserScript(source: AppPromptHider.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        cfg.userContentController = ucc
        view = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        ucc.add(WeakHandler(self), name: "switchbackFile")
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    func loadHomeIfEmpty() {
        // UI tests: no AllTrails page at all; -AllTrailsBarDemo shows the bar as on a trail page, with a notice
        if Config.isUITest {
            // a made-up page at an alltrails.com address: an app banner and pop-up to hide, a cookie notice, sign-in,
            // an alert and the GPX export to keep
            if ProcessInfo.processInfo.arguments.contains("-PromptDemo") {
                view.loadHTMLString(Self.promptDemo, baseURL: URL(string: "https://www.alltrails.com/trail/us/arizona/demo"))
                return
            }
            if ProcessInfo.processInfo.arguments.contains("-RealPageDemo") {
                view.load(URLRequest(url: URL(string: "https://www.alltrails.com/trail/canada/alberta/lake-louise-lakeshore")!))
                return
            }
            if ProcessInfo.processInfo.arguments.contains("-AllTrailsBarDemo"), trailURL == nil {
                trailURL = URL(string: "https://www.alltrails.com/trail/us/arizona/demo")
                if ProcessInfo.processInfo.arguments.contains("-AllTrailsNoticeDemo") {
                    message = "Switchback couldn't find AllTrails' export on this page. " + Self.appSteps
                    offerApp = true
                    details = "phone page, noexport: Open in app | Map"
                }
            }
            return
        }
        if view.url == nil { load(URL(string: "https://www.alltrails.com/")!) }
    }
    func load(_ u: URL) {
        guard let h = u.host, h == "alltrails.com" || h.hasSuffix(".alltrails.com") else { return }
        view.load(URLRequest(url: u))
    }
    func setDesktop(_ on: Bool) {
        desktop = on
        UserDefaults.standard.set(on, forKey: "allTrailsDesktop")
        view.reload()
    }

    /// The AllTrails app, when it's installed, opens its own page for the trail.
    static func openInApp(_ u: URL) {
        UIApplication.shared.open(u, options: [.universalLinksOnly: true]) { ok in
            if !ok { UIApplication.shared.open(u) }
        }
    }

    // MARK: export: press AllTrails' own route export, once

    /// The steps to get the file from the AllTrails app, which is known to work.
    static let appSteps = "Tap Open in Switchback for our matching route instead."

    func export() {
        guard !exporting else { return }
        exporting = true; fileArrived = false; message = nil; offerApp = false; details = nil
        Task { @MainActor in
            var step = await runExport()
            // AllTrails' phone page has no export: try their desktop page once, in this same view
            if step != "done" && step != "signin" && !desktop {
                oneOffDesktop = true
                await reloadAndWait()
                step = await runExport()
            }
            if step == "done" {
                for _ in 0..<30 where !fileArrived { try? await Task.sleep(nanoseconds: 500_000_000) }
            }
            if oneOffDesktop {   // back to the phone page
                oneOffDesktop = false
                if !fileArrived { await reloadAndWait() }
            }
            exporting = false
            guard !fileArrived else { return }
            if step == "signin" {
                message = "Sign in to AllTrails on this page first, then tap Export again."
                offerApp = false
            } else {
                message = (step == "done" ? "AllTrails' site sent no file. " : "Switchback couldn't find AllTrails' export on this page. ") + Self.appSteps
                offerApp = true
            }
        }
    }

    private var oneOffDesktop = false
    private var loadWaiter: CheckedContinuation<Void, Never>?

    private func reloadAndWait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            loadWaiter = c
            view.reload()
            Task { @MainActor in   // never wait more than 12 s
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                if let w = self.loadWaiter { self.loadWaiter = nil; w.resume() }
            }
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)   // the page draws its menus after loading
    }

    /// Labels of the buttons and links the export looked at (no route, nothing from her account), for
    /// working out AllTrails' real wording when the export can't find its way.
    @Published var details: String?

    private func runExport() async -> String {
        let raw: String = await withCheckedContinuation { c in
            view.callAsyncJavaScript(Self.exportScript, arguments: [:], in: nil, in: .page) { r in
                switch r {
                case .success(let v): c.resume(returning: (v as? String) ?? "")
                case .failure: c.resume(returning: "")
                }
            }
        }
        struct R: Decodable { var step: String; var labels: [String] }
        guard let r = try? JSONDecoder().decode(R.self, from: Data(raw.utf8)) else { return "noexport" }
        if r.step != "done" {
            let layout = (desktop || oneOffDesktop) ? "desktop" : "phone"
            let line = "\(layout) page, \(r.step): " + r.labels.joined(separator: " | ")
            details = details.map { $0 + "\n" + line } ?? line
        }
        return r.step
    }

    private func received(_ data: Data) {
        guard let head = String(data: data.prefix(2000), encoding: .utf8), head.contains("<gpx") else { return }
        fileArrived = true
        exporting = false
        onFile?(data)
    }

    // MARK: WKScriptMessageHandler

    func userContentController(_ ucc: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let body = m.body as? [String: Any], let text = body["text"] as? String else { return }
        received(Data(text.utf8))
    }

    // MARK: WKNavigationDelegate

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = desktop || oneOffDesktop ? .desktop : .mobile
        if a.shouldPerformDownload { decisionHandler(.download, preferences); return }
        decisionHandler(.allow, preferences)
    }

    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        let http = r.response as? HTTPURLResponse
        let disp = (http?.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
        let mime = (r.response.mimeType ?? "").lowercased()
        let path = r.response.url?.path.lowercased() ?? ""
        if disp.contains("attachment") || path.hasSuffix(".gpx") || mime.contains("gpx") || !r.canShowMIMEType {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = self }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = self }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        refresh()
        pageLoads += 1
        if let c = loadWaiter { loadWaiter = nil; c.resume() }
    }
    func webView(_ w: WKWebView, didCommit n: WKNavigation!) { refresh() }

    private func refresh() {
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
        if let u = view.url, let h = u.host, h.hasSuffix("alltrails.com"), u.path.hasPrefix("/trail/") { trailURL = u } else { trailURL = nil }
    }

    // MARK: WKUIDelegate: a link meant for a new window opens here

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if a.targetFrame == nil { w.load(a.request) }
        return nil
    }

    // MARK: WKDownloadDelegate

    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + suggestedFilename)
        downloadURLs[ObjectIdentifier(d)] = u
        completionHandler(u)
    }

    func downloadDidFinish(_ d: WKDownload) {
        guard let u = downloadURLs.removeValue(forKey: ObjectIdentifier(d)), let data = try? Data(contentsOf: u) else { return }
        try? FileManager.default.removeItem(at: u)
        received(data)
    }

    func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) {
        downloadURLs.removeValue(forKey: ObjectIdentifier(d))
    }

    // MARK: scripts

    /// Hands over a file the page downloads from memory (blob: or data: link), only if it's a GPX file.
    static let catchScript = """
    (function () {
      if (window.__switchbackCatch) return; window.__switchbackCatch = true;
      function send(href, name) {
        if (!href || !(href.startsWith('blob:') || href.startsWith('data:'))) return;
        fetch(href).then(function (r) { return r.text(); }).then(function (t) {
          if (t.indexOf('<gpx') >= 0) window.webkit.messageHandlers.switchbackFile.postMessage({ name: name || '', text: t });
        }).catch(function () {});
      }
      document.addEventListener('click', function (e) {
        var a = e.target && e.target.closest ? e.target.closest('a[download]') : null;
        if (a) send(a.href, a.getAttribute('download'));
      }, true);
      var click = HTMLAnchorElement.prototype.click;
      HTMLAnchorElement.prototype.click = function () {
        if (this.hasAttribute('download')) send(this.href, this.getAttribute('download'));
        return click.apply(this, arguments);
      };
      var open = window.open;
      window.open = function (u) { if (typeof u === 'string') send(u, ''); return open.apply(window, arguments); };
    })();
    """

    /// Presses AllTrails' own route export and nothing else: a control whose words say export, then GPX Track,
    /// then the export button. Never a share, more or navigate button (a share button opens the phone's
    /// share sheet for the page link, which is what happened in 0.7.0). Returns "done", "signin" or
    /// "noexport". Labels come from AllTrails' help page (Hit the trail > Export map file) and are matched
    /// loosely.
    static let exportScript = #"""
    function visible(el) { var r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0; }
    function label(el) { return (el.innerText || el.getAttribute('aria-label') || el.getAttribute('title') || '').trim(); }
    function find(re) {
      var els = document.querySelectorAll('button, a, [role=button], [role=menuitem], [role=option], [role=radio], label');
      for (var i = 0; i < els.length; i++) {
        var t = label(els[i]);
        if (t && t.length < 40 && re.test(t) && !/share|send|copy link/i.test(t) && visible(els[i])) return els[i];
      }
      return null;
    }
    async function waitFor(re, ms) {
      for (var t = 0; t < ms; t += 250) { var e = find(re); if (e) return e; await new Promise(r => setTimeout(r, 250)); }
      return null;
    }
    var exportRe = /^export( (map|route|gpx))?( file)?$/i;
    var seen = [];
    function note() {
      var els = document.querySelectorAll('button, a, [role=button], [role=menuitem]');
      for (var i = 0; i < els.length && seen.length < 60; i++) {
        var t = label(els[i]).replace(/\s+/g, ' ');
        if (t && t.length < 40 && visible(els[i]) && seen.indexOf(t) < 0) seen.push(t);
      }
    }
    function result(step) { note(); return JSON.stringify({ step: step, labels: seen }); }
    var entry = find(exportRe);
    if (!entry) {
      // menus that may hold the export, tried one at a time; each one without it is closed again
      var menus = [/^hit the trail$/i, /^(more|more options|options|actions)$/i, /^(…|⋯|\.\.\.)$/];
      for (var m = 0; m < menus.length && !entry; m++) {
        var btn = find(menus[m]);
        if (!btn) continue;
        btn.click();
        entry = await waitFor(exportRe, 2500);
        if (!entry) {
          note();
          document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
          if (visible(btn)) btn.click();
          await new Promise(r => setTimeout(r, 400));
        }
      }
    }
    if (!entry) return result(find(/^(log in|sign in)$/i) ? 'signin' : 'noexport');
    entry.click();
    var gpx = await waitFor(/^gpx( track)?$/i, 4000);
    if (!gpx) return result('nogpx');
    gpx.click();
    var go = await waitFor(/^(export|download)$/i, 4000);
    if (!go || go === entry) return result('nobutton');
    go.click();
    return JSON.stringify({ step: 'done', labels: [] });
    """#
}

/// Keeps the page's message handler from holding the browser.
@MainActor
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ t: any WKScriptMessageHandler) { target = t }
    func userContentController(_ ucc: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: m)
    }
}


/// Hides AllTrails' prompts to open its app ("better in the app", "Open in app", app-store banners) in the AllTrails tab.
/// It only hides elements, only on alltrails.com, only those whose short text or links are about the app, and gives the
/// page its scrolling back if such a prompt had locked it. Sign-in, membership and paywall screens, cookie and consent
/// notices, safety alerts and the GPX export controls are never touched: an element that mentions any of those is left
/// alone, and a change of layout on their side leaves the page as it would be without this.
enum AppPromptHider {
    static let settingKey = "hideAllTrailsAppPrompts"
    static let script = #"""
    (() => {
      if (!/(^|\.)alltrails\.com$/.test(location.hostname)) return;
      const APP = /(better in (the )?app|open (in|the) (the )?app|get the app|use the app|continue in (the )?app|download the app|switch to the app|alltrails app)/i;
      const KEEP = /(sign ?in|log ?in|sign ?up|create account|password|member|subscri|peak|plus|premium|upgrade|trial|price|cookie|consent|privacy|gdpr|alert|closure|closed|warning|danger|safety|fire|export|gpx|download (map|route|file))/i;
      const STORE = /apps\.apple\.com|itunes\.apple\.com|play\.google\.com|alltrails\.page\.link|app\.link|onelink\.me/i;
      const hidden = new WeakSet();
      function fixedish(el) {
        for (let e = el, i = 0; e && e !== document.body && i < 8; e = e.parentElement, i++) {
          const p = getComputedStyle(e).position;
          if (p === 'fixed' || p === 'sticky' || e.getAttribute('role') === 'dialog' || e.getAttribute('aria-modal') === 'true') return e;
        }
        return null;
      }
      function sweep() {
        let changed = false;
        document.querySelectorAll('a, button, div, section, aside').forEach(el => {
          if (hidden.has(el)) return;
          const t = (el.innerText || '').trim();
          if (t.length === 0 || t.length > 220) return;
          const storeLink = el.tagName === 'A' && STORE.test(el.href || '');
          if (!(APP.test(t) || storeLink)) return;
          const box = fixedish(el);
          if (!box || hidden.has(box)) return;
          const bt = (box.innerText || '').trim();
          if (bt.length > 400 || KEEP.test(bt)) return;   // not only an app prompt: leave it
          box.style.setProperty('display', 'none', 'important');
          hidden.add(box); changed = true;
        });
        if (changed) {
          // the prompt may have locked scrolling; give it back unless something else still covers the page
          const modal = [...document.querySelectorAll('[role="dialog"],[aria-modal="true"]')].some(d => !hidden.has(d) && d.offsetParent !== null);
          if (!modal) for (const e of [document.documentElement, document.body]) {
            if (getComputedStyle(e).overflow === 'hidden') e.style.setProperty('overflow', 'auto', 'important');
            if (getComputedStyle(e).position === 'fixed') e.style.setProperty('position', 'static', 'important');
          }
        }
      }
      sweep();
      let pending = false;
      new MutationObserver(() => { if (!pending) { pending = true; setTimeout(() => { pending = false; sweep(); }, 400); } })
        .observe(document.documentElement, { childList: true, subtree: true });
    })()
    """#
}


extension AllTrailsBrowser {
    static let promptDemo = """
    <html><head><meta name="viewport" content="width=device-width"><style>
    body{font:17px -apple-system;margin:0;overflow:hidden} .bar{position:fixed;bottom:0;left:0;right:0;background:#eee;padding:12px}
    .pop{position:fixed;top:30%;left:10%;right:10%;background:#fff;border:1px solid #999;padding:20px}
    .cookie{position:fixed;top:0;left:0;right:0;background:#ffd;padding:10px}</style></head><body>
    <div class="cookie">We use cookies. <button>Accept cookies</button></div>
    <h1 style="margin-top:80px">Demo Trail</h1><p>Moderate • Demo National Park</p>
    <p><button>Sign in</button> <button>Export GPX</button></p><p>Alert: trail closed past the bridge</p>
    <div style="height:2000px"></div>
    <div class="pop" role="dialog" aria-modal="true">AllTrails is better in the app <a href="https://alltrails.page.link/x">Open app</a> <button>Not now</button></div>
    <div class="bar">Get the app for offline maps <a href="https://apps.apple.com/app/id405075943">App Store</a></div>
    </body></html>
    """
}
