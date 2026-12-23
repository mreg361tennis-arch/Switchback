import Charts
import SwiftUI
import UIKit
import SwitchbackCore

extension Color {
    /// Readable in light and dark mode.
    static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
    static let brand = adaptive(light: UIColor(red: 0.17, green: 0.50, blue: 0.24, alpha: 1),
                                dark: UIColor(red: 0.45, green: 0.82, blue: 0.52, alpha: 1))
}

extension Difficulty {
    var color: Color {
        switch self {
        case .easy: return .adaptive(light: UIColor(red: 0.16, green: 0.55, blue: 0.27, alpha: 1),
                                     dark: UIColor(red: 0.45, green: 0.85, blue: 0.52, alpha: 1))
        case .moderate: return .adaptive(light: UIColor(red: 0.13, green: 0.38, blue: 0.75, alpha: 1),
                                         dark: UIColor(red: 0.50, green: 0.70, blue: 1.00, alpha: 1))
        case .hard: return .adaptive(light: UIColor(red: 0.75, green: 0.18, blue: 0.15, alpha: 1),
                                     dark: UIColor(red: 1.00, green: 0.50, blue: 0.45, alpha: 1))
        }
    }
}

struct DifficultyBadge: View {
    var difficulty: Difficulty
    var body: some View {
        Text(difficulty.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(difficulty.color.opacity(0.18), in: Capsule())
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
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("stat-\(title)")
    }
}

struct TrailRow: View {
    var trail: Trail
    var saved = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(trail.name).font(.headline).lineLimit(1)
                KindBadge(trail: trail)
                if saved { Image(systemName: "heart.fill").foregroundStyle(.pink).font(.caption) }
            }
            if let side = trail.sideLine { Label(side, systemImage: "arrow.turn.up.right").font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            if !trail.placeLine.isEmpty { Text(trail.placeLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            HStack(spacing: 8) {
                DifficultyBadge(difficulty: trail.difficulty)
                Text(trail.lengthText)
                Text("·")
                Text(Units.feet(trail.gainM) + " gain")
                Text("·")
                Text(trail.routeDetail).lineLimit(1)
            }
            .font(.caption).foregroundStyle(.secondary)
            if !trail.scenicLine.isEmpty {
                Text(trail.scenicLine).font(.caption).foregroundStyle(Color.brand).lineLimit(1)
            }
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
                    .foregroundStyle(Color.brand)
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

/// Download button for a trail, park or area part. Asks whether to include terrain shading and contours.
struct DownloadButton: View {
    @EnvironmentObject var offline: OfflineManager
    @EnvironmentObject var store: DataStore
    var kind: DownloadInfo.Kind
    var id: String
    var estimate: Int?
    var bbox: [Double]? = nil       // for splitting the estimate into base map and extras
    var includeShared = true
    /// A round icon button for the trail page's bottom bar, instead of the wide labelled one.
    var compact = false
    var start: (Set<DownloadInfo.Layer>) -> Void
    @State private var asking = false

    private var split: (base: Int, extras: Int)? {
        guard let total = estimate else { return nil }
        var ratio = 0.5
        if let b = bbox {
            let e = TileMath.estimate(bbox: b, zooms: 11...15, stats: store.tileStats)
            if e.totalBytes > 0 { ratio = Double(e.baseBytes) / Double(e.totalBytes) }
        }
        let base = Int(Double(total) * ratio)
        return (base + (includeShared ? OfflineManager.sharedResourceBytes : 0), total - base)
    }

    var body: some View {
        if compact {
            compactBody
        } else if let g = offline.group(kind: kind, id: id) {
            if g.isComplete {
                Label("Downloaded · \(Units.bytes(Int(g.bytes)))", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                ProgressView(value: g.fraction) { Text("Downloading… \(Units.bytes(Int(g.bytes)))").font(.caption) }
            }
        } else {
            Button { asking = true } label: {
                Label(estimate.map { "Download (about \(Units.bytes($0 + (includeShared ? OfflineManager.sharedResourceBytes : 0))))" } ?? "Download",
                      systemImage: "arrow.down.circle")
            }
            .modifier(downloadChoice)
        }
    }

    private var compactBody: some View {
        Button { if offline.group(kind: kind, id: id) == nil { asking = true } } label: {
            ZStack {
                Circle().fill(Color(.secondarySystemBackground))
                if let g = offline.group(kind: kind, id: id) {
                    if g.isComplete {
                        Image(systemName: "checkmark").font(.headline).foregroundStyle(.green)
                    } else {
                        Circle().trim(from: 0, to: max(0.03, g.fraction)).stroke(Color.brand, lineWidth: 3).rotationEffect(.degrees(-90)).padding(4)
                        Image(systemName: "arrow.down").font(.caption.weight(.bold))
                    }
                } else {
                    Image(systemName: "arrow.down").font(.headline)
                }
            }
            .frame(width: 50, height: 50)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(offline.group(kind: kind, id: id)?.isComplete == true ? "Downloaded" : "Download for offline use")
        .modifier(downloadChoice)
    }

    private var downloadChoice: DownloadChoice {
        DownloadChoice(asking: $asking, split: split, start: start)
    }
}

private struct DownloadChoice: ViewModifier {
    @Binding var asking: Bool
    var split: (base: Int, extras: Int)?
    var start: (Set<DownloadInfo.Layer>) -> Void
    func body(content: Content) -> some View {
        content
            .confirmationDialog("What to download", isPresented: $asking, titleVisibility: .visible) {
                Button(split.map { "Map, terrain shading and contours (about \(Units.bytes($0.base + $0.extras)))" } ?? "Map, terrain shading and contours") {
                    start(Set(DownloadInfo.Layer.allCases))
                }
                Button(split.map { "Map only (about \(Units.bytes($0.base)))" } ?? "Map only") { start([.base]) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You can add or remove terrain shading and contour lines later on the Downloads page.")
            }
    }
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension View {
    /// Writes this view's rendered height into `height`.
    func measureHeight(_ height: Binding<CGFloat>) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
            .onPreferenceChange(HeightKey.self) { height.wrappedValue = $0 }
    }
}

/// A large number with its unit and a small label under it, as on the navigation sheet.
struct BigStat: View {
    var title: String
    var value: String
    var unit: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                if !unit.isEmpty { Text(unit).font(.caption.weight(.medium)) }
            }
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("stat-\(title)")
    }
}

/// Elevation chart with steep stretches shaded and only the lowest and highest elevations labelled.
/// With `onScrub`, dragging across it reports the distance under the finger.
struct NavElevationChart: View {
    var profile: [ProfilePoint]
    var marker: Double? = nil
    /// Where her finger is on the chart: an orange point and line, the same orange as the dot on the map.
    var scrub: Double? = nil
    var onScrub: ((Double?) -> Void)? = nil

    private var minE: Double { (profile.map(\.elevation).min() ?? 0) * Units.feetPerMeter }
    private var maxE: Double { (profile.map(\.elevation).max() ?? 0) * Units.feetPerMeter }
    private var totalMi: Double { (profile.last?.distance ?? 0) / Units.metersPerMile }

    var body: some View {
        let pad = max(40, (maxE - minE) * 0.12)
        let steep = ProfileMath.steepStretches(profile, threshold: 0.15)
        let verySteep = ProfileMath.steepStretches(profile, threshold: 0.25)
        Chart {
            ForEach(Array(steep.enumerated()), id: \.offset) { _, r in
                RectangleMark(xStart: .value("s", r.lowerBound / Units.metersPerMile), xEnd: .value("e", r.upperBound / Units.metersPerMile),
                              yStart: .value("lo", minE - pad), yEnd: .value("hi", maxE + pad))
                    .foregroundStyle(Color.orange.opacity(0.18))
            }
            ForEach(Array(verySteep.enumerated()), id: \.offset) { _, r in
                RectangleMark(xStart: .value("s", r.lowerBound / Units.metersPerMile), xEnd: .value("e", r.upperBound / Units.metersPerMile),
                              yStart: .value("lo", minE - pad), yEnd: .value("hi", maxE + pad))
                    .foregroundStyle(Color.red.opacity(0.18))
            }
            ForEach(Array(profile.enumerated()), id: \.offset) { _, p in
                AreaMark(x: .value("Distance", p.distance / Units.metersPerMile),
                         yStart: .value("Base", minE - pad), yEnd: .value("Elevation", p.elevation * Units.feetPerMeter))
                    .foregroundStyle(LinearGradient(colors: [Color.green.opacity(0.4), Color.green.opacity(0.06)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Distance", p.distance / Units.metersPerMile), y: .value("Elevation", p.elevation * Units.feetPerMeter))
                    .foregroundStyle(Color.brand)
            }
            if let m = marker, let e = ProfileMath.elevation(profile, at: m) {
                PointMark(x: .value("You", m / Units.metersPerMile), y: .value("Elevation", e * Units.feetPerMeter))
                    .symbolSize(110).foregroundStyle(Color.blue)
            }
            if let s = scrub, let e = ProfileMath.elevation(profile, at: s) {
                RuleMark(x: .value("Here", s / Units.metersPerMile))
                    .foregroundStyle(Color.orange.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                PointMark(x: .value("Here", s / Units.metersPerMile), y: .value("Elevation", e * Units.feetPerMeter))
                    .symbol { Circle().fill(Color.orange).frame(width: 13, height: 13).overlay(Circle().stroke(Color.white, lineWidth: 2.5)) }
            }
        }
        .chartYScale(domain: (minE - pad)...(maxE + pad))
        .chartXAxis {
            // the end labels sit inside the plot's edges so the last one isn't cut off
            AxisMarks(values: [0.0]) { _ in AxisValueLabel(anchor: .topLeading) { Text("0 mi") } }
            AxisMarks(values: [totalMi / 2]) { v in
                AxisValueLabel { if let d = v.as(Double.self) { Text(String(format: "%.1f mi", d)) } }
            }
            AxisMarks(values: [totalMi]) { v in
                AxisValueLabel(anchor: .topTrailing) { if let d = v.as(Double.self) { Text(String(format: "%.1f mi", d)) } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [minE, maxE]) { v in
                AxisGridLine()
                AxisValueLabel { if let f = v.as(Double.self) { Text("\(Int(f.rounded()).formatted()) ft") } }
            }
        }
        .chartOverlay { proxy in
            if let onScrub {
                GeometryReader { g in
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                let origin = g[proxy.plotAreaFrame].origin
                                if let mi: Double = proxy.value(atX: v.location.x - origin.x) {
                                    onScrub(min(max(0, mi), totalMi) * Units.metersPerMile)
                                }
                            }
                            .onEnded { _ in onScrub(nil) })
                }
            }
        }
    }
}
