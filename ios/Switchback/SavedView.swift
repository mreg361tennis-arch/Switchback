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
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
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
            // one tap to the Files picker: the file becomes a full trail card
            ImportGPXButton()
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .padding(.bottom, 10)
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
                NavigationLink(value: SavedList.myRoutes) {
                    ListTile(title: "My routes", subtitle: "\(store.myRoutes.count) drawn", trails: store.myRoutes, icon: "scribble.variable")
                }
                .accessibilityIdentifier("myRoutesTile")
                NavigationLink(value: SavedList.loops) {
                    ListTile(title: "Ready-made loops", subtitle: "\(store.loops.count) loops", trails: Array(store.loops.prefix(4)), icon: "arrow.triangle.capsulepath")
                }
                let fromAT = store.imports.filter(\.isFromAllTrails), other = store.imports.filter { !$0.isFromAllTrails }
                if !fromAT.isEmpty {
                    NavigationLink(value: SavedList.importedAllTrails) {
                        ListTile(title: "Imported from AllTrails", subtitle: "\(fromAT.count) route\(fromAT.count == 1 ? "" : "s")", trails: fromAT, icon: "square.and.arrow.down")
                    }
                    .accessibilityIdentifier("importedAllTrailsTile")
                }
                if !other.isEmpty {
                    NavigationLink(value: SavedList.imported) {
                        ListTile(title: "Imported", subtitle: "\(other.count) route\(other.count == 1 ? "" : "s")", trails: other, icon: "square.and.arrow.down")
                    }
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
            let groups = offline.groups.filter { $0.kind == kind }
            if groups.isEmpty { empty } else { list(groups) }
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

    private func list(_ groups: [DownloadGroup]) -> some View {
        List {
            ForEach(groups) { g in
                HStack(spacing: 12) {
                    thumb(g).frame(width: 56, height: 56)
                        .background(TrailShape.background, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(g.name).lineLimit(2)
                        Text(g.isComplete ? Units.bytes(Int(g.bytes))
                             : "Downloading \(Int(g.fraction * 100))% · \(Units.bytes(Int(g.bytes)))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(partsLine(g)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        if !g.isLegacy {
                            ForEach([DownloadInfo.Layer.terrain, .contours], id: \.self) { l in
                                if let p = g.part(l) {
                                    Button(role: .destructive) { offline.delete(p) } label: {
                                        Label("Remove \(l.label.lowercased()) (\(Units.bytes(Int(p.bytes))))", systemImage: "minus.circle")
                                    }
                                } else if let shape = shape(g) {
                                    Button { offline.download(shape, layers: [l]) } label: { Label("Add \(l.label.lowercased())", systemImage: "plus.circle") }
                                }
                            }
                        }
                        Button(role: .destructive) { offline.delete(g) } label: { Label("Delete download", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }
                    .accessibilityLabel("Options for \(g.name)")
                    .accessibilityIdentifier("downloadOptions-\(g.name)")
                }
                .listRowBackground(Color.clear)
            }
            .onDelete { idx in for i in idx { offline.delete(groups[i]) } }
            Section { footer }.listRowBackground(Color.clear)
        }
        .listStyle(.plain)
    }

    private func partsLine(_ g: DownloadGroup) -> String {
        if g.isLegacy { return "Map, terrain shading and contours" }
        return DownloadInfo.Layer.allCases.compactMap { l in g.part(l).map { "\(l.label) \(Units.bytes(Int($0.bytes)))" } }.joined(separator: " · ")
    }

    private func shape(_ g: DownloadGroup) -> DownloadShape? {
        switch g.kind {
        case .trail: return store.trail(g.id).map { .trail($0) }
        case .park: return store.park(g.id).map { .park($0) }
        case .area:
            let v = g.id.split(separator: ",").compactMap { Double($0) }
            return v.count == 4 ? .area(v) : nil
        case .style: return nil
        }
    }

    @ViewBuilder private func thumb(_ g: DownloadGroup) -> some View {
        switch g.kind {
        case .trail: TrailShape(coords: store.trail(g.id)?.coords ?? [])
        case .park: TrailShape(coords: store.park(g.id)?.outline.polygons.first?.first ?? [])
        default: Image(systemName: "square.dashed").font(.title2).foregroundStyle(Color.brand)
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

enum SavedList: Hashable { case favorites, recent, myRoutes, loops, importedAllTrails, imported }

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
    @State private var drawing = false
    @State private var csvURL: URL?

    private var trails: [Trail] {
        switch list {
        case .favorites: return store.savedTrails
        case .recent: return store.recentTrails
        case .myRoutes: return store.myRoutes
        case .loops: return store.loops.sorted { $0.name < $1.name }
        case .importedAllTrails: return store.imports.filter(\.isFromAllTrails)
        case .imported: return store.imports.filter { !$0.isFromAllTrails }
        }
    }

    private var isImports: Bool { list == .importedAllTrails || list == .imported }

    private var title: String {
        switch list {
        case .favorites: return "Favorites"
        case .recent: return "Recently viewed"
        case .myRoutes: return "My routes"
        case .loops: return "Ready-made loops"
        case .importedAllTrails: return "Imported from AllTrails"
        case .imported: return "Imported"
        }
    }

    private var emptyText: String {
        switch list {
        case .favorites: return "Tap the heart on a trail to add it here."
        case .recent: return "Trails you open show up here."
        case .myRoutes: return "Draw a route with the button above, or use Extend this hike on a trail page."
        case .loops: return "Loops appear once the trail data has been updated."
        case .importedAllTrails, .imported: return "Share a GPX file to Switchback, from the AllTrails app or Files, and it shows up here."
        }
    }

    var body: some View {
        if isImports { importsList } else { regularList }
    }

    /// Imported routes: swipe left to delete one (the route and its offline map; reviews and hikes stay).
    private var importsList: some View {
        List {
            Section {
                ForEach(trails) { t in
                    TrailCard(trail: t)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { delete(t) } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            } footer: {
                Text("Swipe left on a route to delete it from this phone, with its offline map. Your reviews and recorded hikes on it stay.")
            }
        }
        .listStyle(.plain)
        .overlay { if trails.isEmpty { Text(emptyText).foregroundStyle(.secondary).padding(30) } }
        .navigationTitle(title)
    }

    @EnvironmentObject private var offline: OfflineManager
    private func delete(_ t: Trail) {
        for g in offline.groups where g.kind == .trail && g.id == t.id { offline.delete(g) }
        store.deleteImport(t)
    }

    private var regularList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if list == .loops {
                    Text("Loops made by joining trails that meet, 1 to 15 miles. Each is walked in the direction that comes down the gentler side; you can flip it on its page.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if trails.isEmpty { Text(emptyText).foregroundStyle(.secondary) }
                ForEach(trails) { t in TrailCard(trail: t) }
            }
            .padding(16)
        }
        .navigationTitle(title)
        .toolbar {
            if list == .myRoutes {
                Button { drawing = true } label: { Label("Draw a route", systemImage: "plus") }
                    .accessibilityIdentifier("drawRouteFromSaved")
            }
            if list == .loops, let csvURL {
                ShareLink(item: csvURL) { Label("Export list", systemImage: "square.and.arrow.up") }
            }
        }
        .fullScreenCover(isPresented: $drawing) { RouteEditorView(mode: .draw).environmentObject(store) }
        .task {
            guard list == .loops else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Switchback loops.csv")
            if (try? store.loopsCSV().write(to: url, atomically: true, encoding: .utf8)) != nil { csvURL = url }
        }
    }
}
