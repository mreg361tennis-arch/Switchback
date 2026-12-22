import AVFoundation
import CoreLocation
import CoreMotion
import Foundation
import SwitchbackCore
import UIKit
import UserNotifications

/// GPS, barometer, voice and alerts for a hike in progress.
@MainActor
final class HikeSession: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum State { case idle, running, paused }

    @Published private(set) var state: State = .idle
    @Published private(set) var trail: Trail?
    @Published private(set) var engine: NavigationEngine?
    @Published private(set) var recorder = TrackRecorder()
    @Published private(set) var elevation = ElevationTracker(threshold: 3)
    @Published private(set) var lastFix: Fix?
    @Published private(set) var startDate: Date?
    @Published private(set) var usingBarometer = false
    @Published var voiceEnabled = UserDefaults.standard.bool(forKey: "voiceEnabled") {
        didSet { UserDefaults.standard.set(voiceEnabled, forKey: "voiceEnabled") }
    }
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var offRouteAlerts = 0

    private let manager = CLLocationManager()
    private let altimeter = CMAltimeter()
    private let speech = AVSpeechSynthesizer()
    private var gpsElevation = ElevationTracker(threshold: 6)
    private var baroBase: Double?
    private var nextMileAnnounce = 1.0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 3
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
        authorization = manager.authorizationStatus
    }

    var elapsed: TimeInterval {
        guard let s = startDate else { return 0 }
        return Date().timeIntervalSince(s)
    }

    func requestPermission() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    func start(trail: Trail?) {
        self.trail = trail
        engine = trail.map { NavigationEngine(trail: $0) }
        recorder = TrackRecorder()
        elevation = ElevationTracker(threshold: 3)
        gpsElevation = ElevationTracker(threshold: 6)
        baroBase = nil
        nextMileAnnounce = 1
        offRouteAlerts = 0
        startDate = Date()
        state = .running
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        if manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
        resumeUpdates()
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers, .duckOthers])
    }

    func pause() { state = .paused; manager.stopUpdatingLocation(); altimeter.stopRelativeAltitudeUpdates() }

    func resume() { state = .running; baroBase = nil; resumeUpdates() }

    private func resumeUpdates() {
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        if CMAltimeter.isRelativeAltitudeAvailable() {
            usingBarometer = true
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let self, let data else { return }
                let rel = data.relativeAltitude.doubleValue
                Task { @MainActor in
                    if self.baroBase == nil {
                        // anchor the barometer to the current GPS or trail elevation
                        self.baroBase = (self.lastFix?.altitude ?? self.engine?.profileElevation ?? 0) - rel
                    }
                    self.elevation.add((self.baroBase ?? 0) + rel)
                }
            }
        }
    }

    /// Ends the hike and returns what was recorded.
    func finish() -> RecordedHike? {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        altimeter.stopRelativeAltitudeUpdates()
        defer { state = .idle; trail = nil; engine = nil; startDate = nil }
        guard let s = startDate, recorder.path.count > 1 else { return nil }
        let e = usingBarometer ? elevation : gpsElevation
        return RecordedHike(id: UUID(), trailId: trail?.id, name: trail?.name ?? "Hike", start: s, end: Date(),
                            distanceM: recorder.distance, movingSeconds: recorder.movingSeconds,
                            gainM: e.gain, lossM: e.loss, path: recorder.path, offRouteAlerts: offRouteAlerts)
    }

    var gain: Double { usingBarometer ? elevation.gain : gpsElevation.gain }
    var loss: Double { usingBarometer ? elevation.loss : gpsElevation.loss }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in self.authorization = s }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.map { l in
            Fix(coord: LonLat(l.coordinate.longitude, l.coordinate.latitude), horizontalAccuracy: l.horizontalAccuracy,
                altitude: l.verticalAccuracy > 0 ? l.altitude : nil,
                verticalAccuracy: l.verticalAccuracy, timestamp: l.timestamp)
        }
        Task { @MainActor in for f in fixes { self.handle(f) } }
    }

    private func handle(_ f: Fix) {
        lastFix = f
        guard state == .running else { return }
        recorder.add(f)
        if let a = f.altitude, let va = f.verticalAccuracy, va > 0, va < 15 { gpsElevation.add(a) }
        if var e = engine {
            let wentOff = e.update(f)
            engine = e
            if wentOff { alertOffRoute(distance: e.distanceFromTrail) }
        }
        let miles = recorder.distance / Units.metersPerMile
        if voiceEnabled, miles >= nextMileAnnounce {
            say("\(Int(nextMileAnnounce)) mile\(nextMileAnnounce == 1 ? "" : "s"). \(Units.feet(gain).replacingOccurrences(of: " ft", with: " feet")) climbed.")
            nextMileAnnounce += 1
        }
    }

    private func alertOffRoute(distance: Double) {
        offRouteAlerts += 1
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        let text = "You're off the trail, about \(Int(distance * Units.feetPerMeter)) feet away."
        if voiceEnabled { say(text) }
        let content = UNMutableNotificationContent()
        content.title = "Off route"
        content.body = trail.map { "\(text) \($0.name)" } ?? text
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "offroute-\(Date().timeIntervalSince1970)",
                                                                     content: content, trigger: nil))
    }

    func say(_ text: String) {
        try? AVAudioSession.sharedInstance().setActive(true)
        speech.speak(AVSpeechUtterance(string: text))
    }
}

/// Shows notifications while the app is open too.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }
}
