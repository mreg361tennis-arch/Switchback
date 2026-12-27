import MapLibre
import SwiftUI
import SwitchbackCore
import UserNotifications

@MainActor
final class AppState: ObservableObject {
    enum Tab: Hashable { case explore, navigate, saved, activity, alltrails }
    @Published var tab: Tab = .explore
    @Published var pendingNavigationTrail: Trail?
    /// A trail to show on Explore's map with its card (an imported .gpx, for one).
    @Published var openTrailId: String?
    /// A page to show in the AllTrails tab (a trail's AllTrails page, from its card).
    @Published var allTrailsURL: URL?
    /// "Look up again": open this AllTrails page and run Open in Switchback afresh once it loads.
    @Published var lookUpAgainURL: URL?
    /// A plain message about a file that couldn't be opened.
    @Published var importNote: String?
}

/// Used only by the offline UI test: every map request fails as if the phone had no signal.
final class NoNetworkProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@main
struct SwitchbackApp: App {
    @StateObject private var store = DataStore()
    @StateObject private var offline = OfflineManager()
    @StateObject private var hike = HikeSession()
    @StateObject private var app = AppState()
    private let notificationDelegate = NotificationDelegate()

    init() {
        MLNSettings.use(.mapLibre)
        UNUserNotificationCenter.current().delegate = notificationDelegate
        // OpenFreeMap asks apps to send a unique User-Agent.
        let cfg = URLSessionConfiguration.default
        cfg.httpAdditionalHeaders = ["User-Agent": Config.userAgent]
        if Config.isOfflineTest { cfg.protocolClasses = [NoNetworkProtocol.self] + (cfg.protocolClasses ?? []) }
        MLNNetworkConfiguration.sharedManager.sessionConfiguration = cfg
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(offline)
                .environmentObject(hike)
                .environmentObject(app)
                .task { await store.load() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var hike: HikeSession
    @EnvironmentObject var store: DataStore

    var body: some View {
        TabView(selection: $app.tab) {
            ExploreView()
                .tabItem { Label("Explore", systemImage: "magnifyingglass") }
                .tag(AppState.Tab.explore)
            NavigateView()
                .tabItem { Label("Navigate", systemImage: "location.north.line") }
                .tag(AppState.Tab.navigate)
            SavedView()
                .tabItem { Label("Saved", systemImage: "heart") }
                .tag(AppState.Tab.saved)
            ActivityView()
                .tabItem { Label("Activity", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppState.Tab.activity)
            AllTrailsView()
                .tabItem { Label("AllTrails", systemImage: "globe") }
                .tag(AppState.Tab.alltrails)
        }
        .tint(Color.brand)
        #if PROTECTED_PLANET
        .modifier(PPSheet())
        #endif
        .onAppear { if !Config.isUITest { hike.requestPermission() } }
        // a .gpx shared or opened to Switchback (the AllTrails app's export, Files, Mail): straight to its card
        .onOpenURL { url in
            Task { @MainActor in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { app.importNote = "Switchback couldn't read that file."; return }
                await GPXOpener.open(data, store: store, app: app)
            }
        }
        .alert("Can't open this route", isPresented: Binding(get: { app.importNote != nil }, set: { if !$0 { app.importNote = nil } })) {
            Button("OK", role: .cancel) { app.importNote = nil }
        } message: { Text(app.importNote ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in hike.appWillResignActive() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !Config.isUITest { hike.appDidBecomeActive() }
        }
    }
}


/// Opens a .gpx on Explore with its card, or says plainly why it can't.
@MainActor
enum GPXOpener {
    static func open(_ data: Data, store: DataStore, app: AppState) async {
        switch await store.importGPX(data) {
        case .opened(let t, _):
            // imported with an AllTrails trail page open in Switchback: that page brings up this route from now on
            if let u = AllTrailsBrowser.shared.view.url?.absoluteString, DataStore.pageKey(u) != nil { store.linkExport(u, to: t.id) }
            app.tab = .explore
            app.openTrailId = t.id
        case .routeOnly(let n):
            app.importNote = "This file has only \(n) route points, not the walked line, so Switchback would have to guess the path between them. In the AllTrails app, export it again and pick GPX Track."
        case .unreadable:
            app.importNote = "Switchback couldn't find a route in this file. It opens GPX files with a track or route in them."
        }
    }
}