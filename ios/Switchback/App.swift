import MapLibre
import SwiftUI
import SwitchbackCore
import UserNotifications

@MainActor
final class AppState: ObservableObject {
    enum Tab: Hashable { case explore, navigate, saved, activity }
    @Published var tab: Tab = .explore
    @Published var pendingNavigationTrail: Trail?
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
        }
        .tint(Color.brand)
        .onAppear { if !Config.isUITest { hike.requestPermission() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in hike.appWillResignActive() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !Config.isUITest { hike.appDidBecomeActive() }
        }
    }
}
