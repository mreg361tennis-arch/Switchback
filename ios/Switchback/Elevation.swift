import SwiftUI
import CoreLocation
import CoreMotion
import SwitchbackCore

/// Her current elevation, from the location readings the map already gets.
@MainActor final class AltitudeMeter: ObservableObject {
    static let shared = AltitudeMeter()
    @Published private(set) var smoother = AltitudeSmoother()
    private let altimeter = CMAltimeter()
    private var users = 0
    nonisolated func add(_ l: CLLocation) {
        let alt = l.altitude, acc = l.verticalAccuracy, t = l.timestamp
        Task { @MainActor in self.smoother.add(altitude: alt, verticalAccuracy: acc, at: t) }
    }

    /// The barometer runs only while an elevation readout is on screen (it uses very little power). Without a
    /// barometer, or with Motion & Fitness turned off for the app, the readout uses GPS alone.
    func use() {
        users += 1
        guard users == 1, CMAltimeter.isRelativeAltitudeAvailable(),
              CMAltimeter.authorizationStatus() != .denied, CMAltimeter.authorizationStatus() != .restricted else { return }
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
            guard let d = data else { return }
            let rel = d.relativeAltitude.doubleValue
            MainActor.assumeIsolated { self?.smoother.addBarometer(relative: rel, at: Date()) }
        }
    }

    func release() {
        users = max(0, users - 1)
        if users == 0 { altimeter.stopRelativeAltitudeUpdates() }
    }
}

/// A small chip beside the location button: a mountain and "4,523 ft", to the nearest foot. It shows nothing
/// until the phone has a good height reading, "~" while the reading is rough, and it hides once readings stop.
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
        .onAppear { meter.use() }
        .onDisappear { meter.release() }
    }
}

/// The same reading as one more line in the live speed box during a hike.
struct ElevationLine: View {
    @ObservedObject private var meter = AltitudeMeter.shared
    let now: Date
    var body: some View {
        Group {
            if let text = meter.smoother.text(now: now) {
                HStack(spacing: 3) {
                    Image(systemName: "mountain.2.fill").font(.caption2)
                    Text(text).font(.subheadline.weight(.semibold)).monospacedDigit()
                }
                .foregroundStyle(.secondary)
            }
        }
        .onAppear { meter.use() }
        .onDisappear { meter.release() }
    }
}
