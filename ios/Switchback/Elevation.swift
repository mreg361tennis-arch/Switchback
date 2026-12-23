import SwiftUI
import CoreLocation
import SwitchbackCore

/// Her current elevation, from the location readings the map already gets.
@MainActor final class AltitudeMeter: ObservableObject {
    static let shared = AltitudeMeter()
    @Published private(set) var smoother = AltitudeSmoother()
    nonisolated func add(_ l: CLLocation) {
        let alt = l.altitude, acc = l.verticalAccuracy, t = l.timestamp
        Task { @MainActor in self.smoother.add(altitude: alt, verticalAccuracy: acc, at: t) }
    }
}

/// A small chip beside the location button: a mountain and "4,520 ft". It shows nothing until the phone has a
/// good height reading, "~" while the reading is rough, and it hides again once readings stop.
struct ElevationChip: View {
    @ObservedObject private var meter = AltitudeMeter.shared
    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            if let text = meter.smoother.text(now: ctx.date) {
                HStack(spacing: 5) {
                    Image(systemName: "mountain.2.fill").font(.caption).foregroundStyle(Color.brand)
                    Text(text).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.primary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 12).frame(minHeight: 34)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 3)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Your elevation \(text.replacingOccurrences(of: "~", with: "about ").replacingOccurrences(of: "ft", with: "feet"))")
                .accessibilityIdentifier("elevationChip")
                .transition(.opacity)
            }
        }
    }
}

/// The same reading as one more line in the live speed box during a hike.
struct ElevationLine: View {
    @ObservedObject private var meter = AltitudeMeter.shared
    let now: Date
    var body: some View {
        if let text = meter.smoother.text(now: now) {
            HStack(spacing: 3) {
                Image(systemName: "mountain.2.fill").font(.caption2)
                Text(text).font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            .foregroundStyle(.secondary)
        }
    }
}
