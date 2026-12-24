import AVFoundation
import AudioToolbox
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
    /// Turn prompts for the whole hike, in walking order.
    @Published private(set) var cues: [TurnCue] = []
    @Published private(set) var liveActivityOn = false
    private let live = LiveActivityController()
    private var spokenCues: Set<String> = []
    /// Off-trail alerts: off for good until turned back on, or muted for the current detour only.
    @Published private(set) var offRouteAlertsOn = UserDefaults.standard.object(forKey: "offRouteAlerts") as? Bool ?? true
    @Published private(set) var detourMuted = false
    @Published private(set) var sunsetWarning: String?
    /// Live speed and pace for the map's readout.
    @Published private(set) var meter = SpeedMeter()
    /// One reading a second while the navigation map is on screen; the 3 m filter otherwise (saves battery).
    @Published private(set) var liveReadingsOn = false
    /// Elevation along the distance walked, for the chart on a hike with no trail.
    @Published private(set) var walkedProfile: [ProfilePoint] = []
    private var batteryStart: Float?
    private var simFeed: Timer?
    private var simReadings: [SimWalk.Reading] = []
    private var simIndex = 0
    private var simLastSent: LonLat?
    private var sunsetNotified = false
    private var lastSunsetCheck = Date.distantPast
    var pinSink: ((UserPin) -> Void)?

    private let manager = CLLocationManager()
    private let altimeter = CMAltimeter()
    private let speech = AVSpeechSynthesizer()
    private var gpsElevation = ElevationTracker(threshold: 6)
    private var baroBase: Double?
    private var nextMileAnnounce = 1.0
    private var currentBaroAltitude: Double?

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

    func requestPermission() { runPermissionChain() }

    // MARK: first-open permissions, one prompt at a time

    /// Location while using, then (as soon as she allows that) Always, then notifications. Each step waits for
    /// the last prompt to be answered: the location steps go on from the authorization callback, notifications
    /// from the app becoming active again once the Always prompt is gone. On a later open it asks only what was
    /// never asked. Hiking works fully with while-using alone.
    private var chainRunning = false
    private var waitingForAlways = false
    private var alwaysPromptShown = false
    private static let askedAlwaysKey = "askedAlwaysLocation"

    func runPermissionChain() {
        guard !chainRunning else { return }
        chainRunning = true
        continuePermissionChain()
    }

    private func continuePermissionChain() {
        guard chainRunning else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()          // the callback continues the chain
        case .authorizedWhenInUse where !UserDefaults.standard.bool(forKey: Self.askedAlwaysKey):
            // iOS shows the Always prompt once; ask only while no other alert is up (the app is active)
            guard UIApplication.shared.applicationState == .active else { return }
            UserDefaults.standard.set(true, forKey: Self.askedAlwaysKey)
            waitingForAlways = true
            alwaysPromptShown = false
            manager.requestAlwaysAuthorization()
            // if iOS shows no prompt (after Allow Once, for example) the app never leaves the active state
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.waitingForAlways, !self.alwaysPromptShown else { return }
                self.waitingForAlways = false
                self.askNotifications()
            }
        default:
            askNotifications()
        }
    }

    private func askNotifications() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else {
                Task { @MainActor in self.chainRunning = false }
                return
            }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                Task { @MainActor in self.chainRunning = false }
            }
        }
    }

    /// The Always prompt took the screen (the app went inactive) and is now answered (active again).
    func appWillResignActive() {
        if waitingForAlways { alwaysPromptShown = true }
        saveCheckpoint()
    }
    func appDidBecomeActive() {
        if waitingForAlways, alwaysPromptShown {
            waitingForAlways = false
            askNotifications()
        } else if chainRunning, !waitingForAlways, manager.authorizationStatus == .authorizedWhenInUse,
                  !UserDefaults.standard.bool(forKey: Self.askedAlwaysKey) {
            continuePermissionChain()
        }
    }

    /// A loop walked the other way round: same hike, the other direction. The recording, distance walked and
    /// time carry on; the route, turns and Remaining follow the new direction from where she is.
    var canFlip: Bool { trail.map { $0.routeType == .loop && $0.routeLabel == "Loop" && $0.coords.count > 2 } ?? false }
    func flipDirection() {
        guard canFlip, let t = trail, let e = engine else { return }
        let r = t.reversed()
        var n = NavigationEngine(trail: r)
        if e.status != .notStarted { n.place(along: e.route.length - e.along) }
        trail = r
        engine = n
        cues = TurnCues.build(for: r)
        spokenCues = []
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
        cues = trail.map { TurnCues.build(for: $0) } ?? []
        spokenCues = []
        detourMuted = false
        sunsetWarning = nil
        sunsetNotified = false
        meter = SpeedMeter()
        walkedProfile = []
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryStart = UIDevice.current.batteryLevel >= 0 ? UIDevice.current.batteryLevel : nil
        startDate = Date()
        checkpointId = UUID()
        lastCheckpoint = Date.distantPast
        state = .running
        live.start(trailName: trail?.name ?? "Hike", startDate: startDate!, state: activityState())
        liveActivityOn = live.isRunning
        // anything never asked (first open skipped under a test, say) is asked now, in the same order
        if !Config.isUITest { runPermissionChain() }
        resumeUpdates()
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers, .duckOthers])
    }

    /// The navigation map tells us when it's on screen and the app is open.
    func setLiveReadings(_ on: Bool) {
        guard on != liveReadingsOn else { return }
        liveReadingsOn = on
        manager.distanceFilter = on ? kCLDistanceFilterNone : 3
    }

    func pause() {
        saveCheckpoint()
        state = .paused; manager.stopUpdatingLocation(); altimeter.stopRelativeAltitudeUpdates(); simFeed?.invalidate()
        live.update(activityState())
    }

    func resume() { state = .running; baroBase = nil; resumeUpdates(); live.update(activityState()) }

    // MARK: off-trail alerts, pins, sunset

    var offRouteBannerVisible: Bool { engine?.status == .offRoute && offRouteAlertsOn && !detourMuted }

    func muteDetour() { detourMuted = true }

    func setOffRouteAlerts(on: Bool) {
        offRouteAlertsOn = on
        UserDefaults.standard.set(on, forKey: "offRouteAlerts")
        if on { detourMuted = false }
    }

    func dropPin(kind: PinKind, note: String = "") {
        guard let f = lastFix else { return }
        pinSink?(UserPin(kind: kind, note: note, coord: f.coord, created: Date(), trailId: trail?.id))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Where the next prompt is, for the arrow drawn on the map.
    var nextCueCoordinate: LonLat? {
        guard let c = nextCue, let e = engine else { return nil }
        return e.route.point(at: c.along)
    }

    /// Warns once when the pace so far would finish the hike after sunset.
    private func checkSunset() {
        guard Date().timeIntervalSince(lastSunsetCheck) > 60, let f = lastFix, let start = startDate else { return }
        lastSunsetCheck = Date()
        guard let set = Sun.sunset(on: Date(), lat: f.coord.lat, lon: f.coord.lon, timeZone: .current) else { return }
        let finish: Date
        if let e = engine {
            finish = Date().addingTimeInterval(FinishEstimate.secondsLeft(distanceLeft: e.distanceLeft, climbLeft: e.climbLeft.gain,
                                                                          distanceSoFar: recorder.distance, movingSeconds: Date().timeIntervalSince(start)))  // stops count: the sun doesn't wait
        } else {
            finish = FreeHikeSunset.backBy(now: Date(), started: start)   // no route: as long to get back as you've been out
        }
        guard finish > set, Date() < set.addingTimeInterval(3600) else { sunsetWarning = nil; return }
        let t = DateFormatter.localizedString(from: finish, dateStyle: .none, timeStyle: .short)
        let st = DateFormatter.localizedString(from: set, dateStyle: .none, timeStyle: .short)
        sunsetWarning = engine != nil
            ? "At this pace you'll finish about \(t), after sunset at \(st). Bring a light."
            : "Sunset is at \(st). If you head back now and take as long as you've been out, you'll be back about \(t). Bring a light."
        if !sunsetNotified {
            sunsetNotified = true
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            let content = UNMutableNotificationContent()
            content.title = "Finishing after sunset"
            content.body = sunsetWarning ?? ""
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "sunset-\(Date().timeIntervalSince1970)", content: content, trigger: nil))
            if voiceEnabled { say("At this pace you'll finish after sunset.") }
        }
    }

    // MARK: turn prompts and status

    /// The next junction ahead, or the turnaround or finish.
    var nextCue: TurnCue? {
        guard let e = engine, e.status != .notStarted else { return nil }
        return TurnCues.next(cues, after: e.along)
    }
    var distanceToCue: Double? {
        guard let c = nextCue, let e = engine else { return nil }
        return max(0, c.along - e.along)
    }
    /// Average moving speed, metres per second.
    var speed: Double { recorder.movingSeconds > 30 ? recorder.distance / recorder.movingSeconds : 0 }
    /// Time left on the route at the average speed so far; nil with no route or under a minute of walking.
    var timeLeft: Double? {
        guard let e = engine else { return nil }
        return TimeLeft.seconds(distanceLeft: e.distanceLeft, distanceSoFar: recorder.distance, movingSeconds: recorder.movingSeconds)
    }

    enum GPSLevel: String { case strong = "Strong GPS", good = "Good GPS", weak = "Weak GPS", none = "No GPS" }
    var gpsLevel: GPSLevel {
        guard let f = lastFix, f.horizontalAccuracy >= 0, Date().timeIntervalSince(f.timestamp) < 30 else { return .none }
        return f.horizontalAccuracy <= 10 ? .strong : f.horizontalAccuracy <= 25 ? .good : .weak
    }

    private func activityState() -> HikeActivityAttributes.ContentState {
        var progress: Double?
        if let e = engine, let t = trail, t.lengthM > 0 { progress = min(1, max(0, e.along / t.lengthM)) }
        let cue = nextCue
        return .init(distanceM: recorder.distance, gainM: gain, progress: progress,
                     cueText: cue.map { $0.spoken(distance: distanceToCue ?? 0) }, cueSymbol: cue?.symbol,
                     paused: state == .paused, pausedElapsed: state == .paused ? elapsed : nil)
    }

    /// Speaks a prompt about 500 ft before a junction and again as you reach it.
    private func announceCue() {
        guard let c = nextCue, let d = distanceToCue else { return }
        let key = "\(Int(c.along))"
        if d <= 35, !spokenCues.contains(key + "-now") {
            spokenCues.insert(key + "-now"); spokenCues.insert(key + "-soon")
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if voiceEnabled { say(c.instruction) }
        } else if d <= 160, d > 70, !spokenCues.contains(key + "-soon") {
            spokenCues.insert(key + "-soon")
            if voiceEnabled { say(c.spoken(distance: d)) }
        }
    }

    private func resumeUpdates() {
        if ProcessInfo.processInfo.arguments.contains("-SimWalk") { startSimFeed(); return }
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
                    self.currentBaroAltitude = (self.baroBase ?? 0) + rel
                    self.elevation.add((self.baroBase ?? 0) + rel)
                }
            }
        }
    }

    /// Ends the hike and returns what was recorded.
    private var lastCheckpoint = Date.distantPast
    private var checkpointId = UUID()

    /// The hike so far, saved to disk (see HikeCheckpoint); also called when the app goes to the background.
    func saveCheckpoint() {
        lastCheckpoint = Date()
        guard state != .idle, let s = startDate, recorder.path.count > 1 else { return }
        let e = usingBarometer ? elevation : gpsElevation
        HikeCheckpoint.save(RecordedHike(id: checkpointId, trailId: trail?.id, name: trail?.name ?? "Hike", start: s, end: Date(),
                                         distanceM: recorder.distance, movingSeconds: recorder.movingSeconds,
                                         gainM: e.gain, lossM: e.loss, path: recorder.path, offRouteAlerts: offRouteAlerts,
                                         batteryStart: batteryStart, batteryEnd: nil))
    }

    func finish() -> RecordedHike? {
        HikeCheckpoint.clear()
        simFeed?.invalidate(); simFeed = nil
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        altimeter.stopRelativeAltitudeUpdates()
        live.end(); liveActivityOn = false
        defer { state = .idle; trail = nil; engine = nil; startDate = nil; cues = [] }
        guard let s = startDate, recorder.path.count > 1 else { return nil }
        let e = usingBarometer ? elevation : gpsElevation
        return RecordedHike(id: checkpointId, trailId: trail?.id, name: trail?.name ?? "Hike", start: s, end: Date(),
                            distanceM: recorder.distance, movingSeconds: recorder.movingSeconds,
                            gainM: e.gain, lossM: e.loss, path: recorder.path, offRouteAlerts: offRouteAlerts,
                            batteryStart: batteryStart, batteryEnd: UIDevice.current.batteryLevel >= 0 ? UIDevice.current.batteryLevel : nil)
    }

    var gain: Double { usingBarometer ? elevation.gain : gpsElevation.gain }
    var loss: Double { usingBarometer ? elevation.loss : gpsElevation.loss }

    // MARK: scripted walk for UI tests (launch argument -SimWalk): speeds up, slows, stops, joins partway

    private func startSimFeed() {
        if simReadings.isEmpty {
            let route: [LonLat]
            if let e = engine { route = e.route.points } else {
                let o = LonLat(-111.7735, 34.8700)
                route = (0...300).map { Geo.offset(o, east: Double($0) * 5, north: sin(Double($0) / 20) * 30) }
            }
            simReadings = SimWalk.readings(route: route, joinAlong: min(300, (engine?.route.length ?? 1500) / 3), start: Date())
            simIndex = 0
        }
        simFeed?.invalidate()
        simFeed = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.simTick() }
        }
    }

    private func simTick() {
        guard simIndex < simReadings.count else { simFeed?.invalidate(); return }
        var f = simReadings[simIndex].fix
        simIndex += 1
        f.timestamp = Date()
        // the 3 m filter, as CoreLocation applies it when the map is off screen
        if !liveReadingsOn, let l = simLastSent, Geo.distance(l, f.coord) < 3 { return }
        simLastSent = f.coord
        handle(f)
    }

    /// Phase of the scripted walk, for tests.
    var simPhase: Int? { simIndex > 0 && simIndex <= simReadings.count ? simReadings[simIndex - 1].phase : nil }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = s
            // while-using was just answered: go on to Always, then notifications
            if self.chainRunning, !self.waitingForAlways, s != .notDetermined { self.continuePermissionChain() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.map { l in
            Fix(coord: LonLat(l.coordinate.longitude, l.coordinate.latitude), horizontalAccuracy: l.horizontalAccuracy,
                altitude: l.verticalAccuracy > 0 ? l.altitude : nil,
                verticalAccuracy: l.verticalAccuracy, timestamp: l.timestamp, speed: l.speed, speedAccuracy: l.speedAccuracy)
        }
        Task { @MainActor in for f in fixes { self.handle(f) } }
    }

    private func handle(_ f: Fix) {
        lastFix = f
        guard state == .running else { return }
        meter.add(f)
        if recorder.add(f) {
            let alt = usingBarometer ? currentBaroAltitude : f.altitude
            if let a = alt ?? engine?.profileElevation { walkedProfile.append(ProfilePoint(distance: recorder.distance, elevation: a)) }
        }
        if let a = f.altitude, let va = f.verticalAccuracy, va > 0, va < 15 { gpsElevation.add(a) }
        if var e = engine {
            let wentOff = e.update(f)
            engine = e
            if e.status == .onRoute { detourMuted = false }   // back on the trail: the next detour alerts again
            if wentOff, offRouteAlertsOn, !detourMuted { alertOffRoute(distance: e.distanceFromTrail) }
            announceCue()
        }
        checkSunset()      // with no trail picked too: "as long to get back as you've been out"
        if Date().timeIntervalSince(lastCheckpoint) > 20 { saveCheckpoint() }
        live.update(activityState())
        let miles = recorder.distance / Units.metersPerMile
        if voiceEnabled, miles >= nextMileAnnounce {
            say("\(Int(nextMileAnnounce)) mile\(nextMileAnnounce == 1 ? "" : "s"). \(Units.feet(gain).replacingOccurrences(of: " ft", with: " feet")) climbed.")
            nextMileAnnounce += 1
        }
    }

    private func alertOffRoute(distance: Double) {
        offRouteAlerts += 1
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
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
