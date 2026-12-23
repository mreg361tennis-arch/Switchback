import SwiftUI
import SwitchbackCore
import UIKit
import WebKit

/// AllTrails' own website in a tab. She signs in there herself (the page keeps its sign-in in the web view's
/// normal cookie storage; Switchback never reads it). "Export to Switchback" presses AllTrails' own export
/// controls on the trail page she has open, once per tap, and opens the file it gives as a full card on
/// Explore. Nothing else is read from the page: if the export gives no file, that's said plainly.
struct AllTrailsView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var app: AppState
    @StateObject private var web = AllTrailsBrowser.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                AllTrailsWebView(browser: web).ignoresSafeArea(edges: .bottom)
                if let m = web.message { messageBar(m) }
                toolbar
            }
            .navigationBarHidden(true)
        }
        .onAppear {
            web.onFile = { data in Task { @MainActor in await GPXOpener.open(data, store: store, app: app) } }
            if let u = app.allTrailsURL { web.load(u); app.allTrailsURL = nil } else { web.loadHomeIfEmpty() }
        }
        .onChange(of: app.allTrailsURL) { _, u in if let u { web.load(u); app.allTrailsURL = nil } }
    }

    private var toolbar: some View {
        HStack(spacing: 18) {
            Button { web.view.goBack() } label: { Image(systemName: "chevron.backward") }.disabled(!web.canGoBack)
            Button { web.view.goForward() } label: { Image(systemName: "chevron.forward") }.disabled(!web.canGoForward)
            Button { web.view.reload() } label: { Image(systemName: "arrow.clockwise") }
            Menu {
                Toggle("Desktop site", isOn: Binding(get: { web.desktop }, set: { web.setDesktop($0) }))
                if let u = web.trailURL { Button("Open in AllTrails app") { AllTrailsBrowser.openInApp(u) } }
            } label: { Image(systemName: "ellipsis.circle") }
            Spacer()
            if web.trailURL != nil {
                Button { web.export() } label: {
                    if web.exporting { ProgressView().tint(.white) } else { Label("Export to Switchback", systemImage: "square.and.arrow.down") }
                }
                .buttonStyle(.borderedProminent).tint(Color.brand).foregroundStyle(.white)
                .disabled(web.exporting)
                .accessibilityIdentifier("exportToSwitchback")
            }
        }
        .font(.title3)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
    }

    private func messageBar(_ m: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(m).font(.subheadline)
            HStack {
                if web.offerApp, let u = web.trailURL {
                    Button("Open in AllTrails app") { AllTrailsBrowser.openInApp(u) }.buttonStyle(.bordered)
                }
                Spacer()
                Button("OK") { web.message = nil; web.offerApp = false }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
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
        cfg.userContentController = ucc
        view = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        ucc.add(WeakHandler(self), name: "switchbackFile")
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    func loadHomeIfEmpty() { if view.url == nil { load(URL(string: "https://www.alltrails.com/")!) } }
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

    // MARK: export: press AllTrails' own controls, once

    func export() {
        guard !exporting else { return }
        exporting = true; fileArrived = false; message = nil; offerApp = false
        Task { @MainActor in
            let step: String = await withCheckedContinuation { c in
                view.callAsyncJavaScript(Self.exportScript, arguments: [:], in: nil, in: .page) { r in
                    switch r {
                    case .success(let v): c.resume(returning: (v as? String) ?? "done")
                    case .failure: c.resume(returning: "error")
                    }
                }
            }
            if step != "done" {
                exporting = false
                message = step == "signin"
                    ? "AllTrails is asking you to sign in. Sign in on the page, then tap Export to Switchback again."
                    : "Switchback couldn't find AllTrails' export on this page (\(step)). You can export it from the AllTrails app and share it to Switchback."
                offerApp = step != "signin"
                return
            }
            // wait up to 15 s for the file the export makes
            for _ in 0..<30 where !fileArrived { try? await Task.sleep(nanoseconds: 500_000_000) }
            exporting = false
            if !fileArrived {
                message = "AllTrails' site sent no file. In the AllTrails app: the trail's ⋯ menu, Export route file, GPX Track, then share it to Switchback."
                offerApp = true
            }
        }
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
        preferences.preferredContentMode = desktop ? .desktop : .mobile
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

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { refresh() }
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

    /// Presses AllTrails' own controls in order: the export entry, GPX Track, then the export button.
    /// Returns "done", "signin", or which control it couldn't find. Labels come from AllTrails' help page
    /// and are matched loosely, so a small wording change still works.
    static let exportScript = """
    function visible(el) { var r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0; }
    function find(re) {
      var els = document.querySelectorAll('button, a, [role=button], [role=menuitem], [role=option], [role=radio], label, li');
      for (var i = 0; i < els.length; i++) {
        var t = (els[i].innerText || els[i].getAttribute('aria-label') || '').trim();
        if (t && t.length < 60 && re.test(t) && visible(els[i])) return els[i];
      }
      return null;
    }
    async function waitFor(re, ms) {
      for (var t = 0; t < ms; t += 250) { var e = find(re); if (e) return e; await new Promise(r => setTimeout(r, 250)); }
      return null;
    }
    if (find(/^(log in|sign in|sign up)/i) && !find(/export/i)) return 'signin';
    var entry = find(/export (map|route) file|^export$/i);
    if (!entry) {
      var hit = await waitFor(/^(hit the trail|navigate|more|share)$/i, 3000);
      if (hit) hit.click();
      entry = await waitFor(/export (map|route) file|^export/i, 4000);
    }
    if (!entry) return 'no export menu';
    entry.click();
    var gpx = await waitFor(/gpx track/i, 4000);
    if (!gpx) { if (find(/upgrade|peak|plus/i) && !find(/gpx/i)) return 'no export option on this account'; return 'no GPX Track option'; }
    gpx.click();
    var go = await waitFor(/^(export|download)$/i, 4000);
    if (!go) return 'no Export button';
    go.click();
    return 'done';
    """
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
