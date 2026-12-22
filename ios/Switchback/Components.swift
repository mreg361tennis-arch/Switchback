import Charts
import SwiftUI
import SwitchbackCore

extension Difficulty {
    var color: Color {
        switch self {
        case .easy: return Color(red: 0.20, green: 0.60, blue: 0.30)
        case .moderate: return Color(red: 0.15, green: 0.40, blue: 0.75)
        case .hard: return Color(red: 0.15, green: 0.15, blue: 0.15)
        }
    }
}

struct DifficultyBadge: View {
    var difficulty: Difficulty
    var body: some View {
        Text(difficulty.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(difficulty.color.opacity(0.15), in: Capsule())
            .foregroundStyle(difficulty.color)
    }
}

struct StatTile: View {
    var title: String
    var value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TrailRow: View {
    var trail: Trail
    var saved = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(trail.name).font(.headline).lineLimit(1)
                if saved { Image(systemName: "heart.fill").foregroundStyle(.pink).font(.caption) }
            }
            if !trail.place.isEmpty { Text(trail.place).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            HStack(spacing: 8) {
                DifficultyBadge(difficulty: trail.difficulty)
                Text(Units.miles(trail.lengthM))
                Text("·")
                Text(Units.feet(trail.gainM) + " gain")
                Text("·")
                Text(trail.routeType.label)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("trailRow-\(trail.name)")
    }
}

/// Elevation profile in feet over miles, with an optional "you are here" marker.
struct ElevationChart: View {
    var profile: [ProfilePoint]
    var marker: Double? = nil  // meters along
    var body: some View {
        let minE = (profile.map(\.elevation).min() ?? 0) * Units.feetPerMeter
        let maxE = (profile.map(\.elevation).max() ?? 0) * Units.feetPerMeter
        let pad = max(50, (maxE - minE) * 0.15)
        Chart {
            ForEach(Array(profile.enumerated()), id: \.offset) { _, p in
                AreaMark(x: .value("Distance", p.distance / Units.metersPerMile),
                         yStart: .value("Base", minE - pad),
                         yEnd: .value("Elevation", p.elevation * Units.feetPerMeter))
                    .foregroundStyle(LinearGradient(colors: [Color.green.opacity(0.45), Color.green.opacity(0.08)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Distance", p.distance / Units.metersPerMile),
                         y: .value("Elevation", p.elevation * Units.feetPerMeter))
                    .foregroundStyle(Color(red: 0.17, green: 0.5, blue: 0.24))
            }
            if let m = marker {
                RuleMark(x: .value("You", m / Units.metersPerMile))
                    .foregroundStyle(Color.blue)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
        }
        .chartYScale(domain: (minE - pad)...(maxE + pad))
        .chartXAxisLabel("mi")
        .chartYAxisLabel("ft")
    }
}

struct DownloadButton: View {
    @EnvironmentObject var offline: OfflineManager
    var kind: DownloadInfo.Kind
    var id: String
    var estimate: Int?
    var start: () -> Void

    var body: some View {
        if let item = offline.item(kind: kind, id: id) {
            if item.isComplete {
                Label("Downloaded · \(Units.bytes(Int(item.bytes)))", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                VStack(alignment: .leading) {
                    ProgressView(value: item.fraction) { Text("Downloading… \(Units.bytes(Int(item.bytes)))").font(.caption) }
                }
            }
        } else {
            Button(action: start) {
                Label(estimate.map { "Download (about \(Units.bytes($0 + OfflineManager.sharedResourceBytes)))" } ?? "Download",
                      systemImage: "arrow.down.circle")
            }
        }
    }
}
