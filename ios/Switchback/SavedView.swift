import SwiftUI
import SwitchbackCore

struct SavedView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var offline: OfflineManager

    var body: some View {
        NavigationStack {
            List {
                Section("Saved trails") {
                    let saved = store.trails.filter { store.savedIds.contains($0.id) }
                    if saved.isEmpty { Text("Tap Save on a trail to keep it here.").foregroundStyle(.secondary) }
                    ForEach(saved) { t in NavigationLink(value: t.id) { TrailRow(trail: t) } }
                        .onDelete { idx in for i in idx { store.savedIds.remove(saved[i].id) } }
                }
                ForEach([DownloadInfo.Kind.trail, .park, .area], id: \.self) { kind in
                    let items = offline.items.filter { $0.info.kind == kind }
                    if !items.isEmpty {
                        Section(kind == .trail ? "Downloaded trails" : kind == .park ? "Downloaded parks" : "Downloaded areas") {
                            ForEach(items) { item in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(item.info.name)
                                        Text(item.isComplete ? Units.bytes(Int(item.bytes))
                                             : "Downloading \(Int(item.fraction * 100))% · \(Units.bytes(Int(item.bytes)))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) { offline.delete(item) } label: { Image(systemName: "trash") }
                                        .buttonStyle(.borderless)
                                        .accessibilityLabel("Delete \(item.info.name)")
                                }
                            }
                        }
                    }
                }
                Section {
                    Text("Downloads use \(Units.bytes(Int(offline.totalBytes))) in total.").font(.footnote).foregroundStyle(.secondary)
                    if let e = offline.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
                    Text("Trail data: \(store.status).").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Saved")
            .navigationDestination(for: String.self) { id in
                if let t = store.trail(id) { TrailDetailView(trail: t) } else if let p = store.park(id) { ParkView(park: p) }
            }
            .onAppear { offline.reload() }
        }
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
