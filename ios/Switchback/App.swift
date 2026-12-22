import MapLibre
import SwiftUI
import SwitchbackCore
import UserNotifications

@MainActor
final class AppState: ObservableObject {
    enum Tab: Hashable { case explore, saved, navigate, activity }
    @Published var tab: Tab = .explore
    @Published var pendingNavigationTrail: Trail?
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
            SavedView()
                .tabItem { Label("Saved", systemImage: "heart") }
                .tag(AppState.Tab.saved)
            NavigateView()
                .tabItem { Label("Navigate", systemImage: "location.north.line") }
                .tag(AppState.Tab.navigate)
            ActivityView()
                .tabItem { Label("Activity", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppState.Tab.activity)
        }
        .tint(Color(red: 0.17, green: 0.5, blue: 0.24))
        .onAppear { if !Config.isUITest { hike.requestPermission() } }
    }
}
