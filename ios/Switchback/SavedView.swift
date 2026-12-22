import SwiftUI
import SwitchbackCore

/// Saved, laid out like AllTrails: Lists (favorites, recently viewed) and Downloads (trails, parks, areas).
struct SavedView: View {
    enum Page: String, CaseIterable { case lists = "Lists", downloads = "Downloads" }
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var offline: OfflineManager
    @EnvironmentObject var app: AppState
    @State private var page = Page.lists
    @State private var kind = DownloadInfo.Kind.trail

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabs
                Divider()
                if page == .lists { lists } else { downloads }
            }
            .navigationTitle("Saved")
            .toolbar {
                NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
            .navigationDestination(for: String.self) { id in
                if let t = store.trail(id) { TrailDetailView(trail: t) } else if let p = store.park(id) { ParkView(park: p) }
            }
            .navigationDestination(for: SavedList.self) { l in TrailListPage(list: l) }
            .onAppear { offline.reload() }
        }
    }

    private var tabs: some View {
        HStack(spacing: 28) {
            ForEach(Page.allCases, id: \.self) { p in
                Button { page = p } label: {
                    VStack(spacing: 8) {
                        Text(p.rawValue).font(.title3.weight(page == p ? .semibold : .regular))
                            .foregroundStyle(page == p ? Color.primary : Color.secondary)
                        Rectangle().fill(page == p ? Color.primary : Color.clear).frame(height: 3)
                    }
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("savedTab-\(p.rawValue)")
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    // MARK: lists

    private var lists: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 20) {
                NavigationLink(value: SavedList.favorites) {
                    ListTile(title: "Favorites", subtitle: "\(store.savedTrails.count) saved", trails: store.savedTrails, icon: "heart")
                }
                NavigationLink(value: SavedList.recent) {
                    ListTile(title: "Recently viewed", subtitle: "\(store.recentTrails.count) trails", trails: store.recentTrails, icon: "clock")
                }
            }
            .buttonStyle(.plain)
            .padding(20)
        }
    }

    // MARK: downloads

    private var downloads: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ForEach([DownloadInfo.Kind.trail, .park, .area], id: \.self) { k in
                    Button { kind = k } label: {
                        Text(k.title).font(.headline.weight(.medium))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(kind == k ? Color.primary : Color.secondary.opacity(0.35), lineWidth: kind == k ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("downloadKind-\(k.title)")
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            let items = offline.items.filter { $0.info.kind == kind }
            if items.isEmpty { empty } else { list(items) }
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "arrow.down.circle").font(.system(size: 54, weight: .light)).foregroundStyle(Color.brand)
            Text("Download before you go").font(.title2.weight(.semibold))
            Text(kind == .area ? "On Explore, tap the download button for the map you see, or draw a box around the region you want."
                 : "Tap the download button on any \(kind == .park ? "park" : "trail") for offline maps.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 40)
            Button { app.tab = .explore } label: { Text("Explore trails").padding(.horizontal, 20).padding(.vertical, 6) }
                .buttonStyle(.borderedProminent).tint(Color.primary).foregroundStyle(Color(.systemBackground))
            Spacer()
            footer
        }
    }

    private func list(_ items: [DownloadItem]) -> some View {
        List {
            ForEach(items) { item in
                HStack(spacing: 12) {
                    thumb(item).frame(width: 56, height: 56)
                        .background(TrailShape.background, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.info.name).lineLimit(2)
                        Text(item.isComplete ? Units.bytes(Int(item.bytes))
                             : "Downloading \(Int(item.fraction * 100))% · \(Units.bytes(Int(item.bytes)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { offline.delete(item) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(item.info.name)")
                }
                .listRowBackground(Color.clear)
            }
            .onDelete { idx in for i in idx { offline.delete(items[i]) } }
            Section { footer }.listRowBackground(Color.clear)
        }
        .listStyle(.plain)
    }

    @ViewBuilder private func thumb(_ item: DownloadItem) -> some View {
        switch item.info.kind {
        case .trail: TrailShape(coords: store.trail(item.info.id)?.coords ?? [])
        case .park: TrailShape(coords: store.park(item.info.id)?.outline.polygons.first?.first ?? [])
        case .area: Image(systemName: "square.dashed").font(.title2).foregroundStyle(Color.brand)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Downloads use \(Units.bytes(Int(offline.totalBytes))) on this phone.").font(.footnote).foregroundStyle(.secondary)
            if let e = offline.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
            Text("Trail data: \(store.status).").font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.bottom, 10)
    }
}

extension DownloadInfo.Kind {
    var title: String { self == .trail ? "Trails" : self == .park ? "Parks" : "Areas" }
}

enum SavedList: Hashable { case favorites, recent }

struct ListTile: View {
    var title: String
    var subtitle: String
    var trails: [Trail]
    var icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if trails.isEmpty {
                    Image(systemName: icon).font(.system(size: 34, weight: .light)).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.secondarySystemBackground))
                } else {
                    let four = Array(trails.prefix(4))
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 3), GridItem(.flexible(), spacing: 3)], spacing: 3) {
                        ForEach(0..<4, id: \.self) { i in
                            Group {
                                if i < four.count { TrailShape(coords: four[i].coords) } else { Color.clear }
                            }
                            .frame(height: 76)
                            .background(TrailShape.background)
                        }
                    }
                }
            }
            .frame(height: 155)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            Text(title).font(.title3).padding(.top, 6)
            Text(subtitle).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

struct TrailListPage: View {
    @EnvironmentObject var store: DataStore
    var list: SavedList

    var body: some View {
        let trails = list == .favorites ? store.savedTrails : store.recentTrails
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if trails.isEmpty {
                    Text(list == .favorites ? "Tap the heart on a trail to add it here." : "Trails you open show up here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(trails) { t in TrailCard(trail: t) }
            }
            .padding(16)
        }
        .navigationTitle(list == .favorites ? "Favorites" : "Recently viewed")
    }
}

struct ActivityView: View {
    @EnvironmentObject var store: DataStore

    var body: some View {
        NavigationStack {
            List {
                if !store.hikes.isEmpty {
                    Section("Totals") {
                        let d = store.hikes.reduce(0) { $0 + $1.distanceM }
                        let g = store.hikes.reduce(0) { $0 + $1.gainM }
                        HStack {
                            StatTile(title: "Hikes", value: "\(store.hikes.count)")
                            StatTile(title: "Distance", value: Units.miles(d))
                            StatTile(title: "Gain", value: Units.feet(g))
                        }
                    }
                }
                Section("Recorded hikes") {
                    if store.hikes.isEmpty { Text("Hikes you finish in Navigate show up here.").foregroundStyle(.secondary) }
                    ForEach(store.hikes) { h in
                        VStack(alignment: .leading, spacing: 4) {
                            // (accessibility label below lets the UI test read the whole row)
                            Text(h.name).font(.headline)
                            Text(h.start.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Text(Units.miles(h.distanceM))
                                Text("· \(Units.feet(h.gainM)) gain")
                                Text("· \(Units.clock(seconds: h.movingSeconds)) moving")
                            }.font(.caption)
                            if let n = h.offRouteAlerts, n > 0 {
                                Text("\(n) off-route alert\(n == 1 ? "" : "s")").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("hikeRow")
                    }
                    .onDelete { idx in for i in idx { store.deleteHike(store.hikes[i]) } }
                }
            }
            .navigationTitle("Activity")
        }
    }
}
