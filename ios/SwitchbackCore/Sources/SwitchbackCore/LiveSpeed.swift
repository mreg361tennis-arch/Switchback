import Foundation

/// Live speed and pace for the navigation map, from the readings navigation already takes.
/// Speed responds like a car's speedometer (a short average); pace uses a longer one so it stays readable.
public struct SpeedMeter: Sendable {
    /// Seconds averaged for the live speed. One place to tune it after a real walk.
    public static let speedWindow: TimeInterval = 3
    /// When the phone reports no speed of its own, position change is used instead. Over 3 s at walking
    /// pace that is mostly GPS error, so this case averages over longer.
    public static let fallbackWindow: TimeInterval = 10
    /// Seconds averaged for live pace (time per mile), shown every 5 s.
    public static let paceWindow: TimeInterval = 20
    /// No reading for this long means you've stopped (readings come only after 3 m of movement when the map is off).
    public static let stoppedAfter: TimeInterval = 8
    /// Slower than this counts as standing still: the readout shows a dash.
    public static let stoppedBelow: Double = 0.3

    private var samples: [Fix] = []
    public init() {}

    public mutating func add(_ f: Fix) {
        guard f.horizontalAccuracy >= 0, f.horizontalAccuracy <= 30 else { return }
        samples.append(f)
        samples.removeAll { f.timestamp.timeIntervalSince($0.timestamp) > 40 }
    }

    public mutating func reset() { samples = [] }

    /// Metres per second over the window, nil when there's no recent reading.
    public func speed(window: TimeInterval = speedWindow, fallback: TimeInterval = fallbackWindow, now: Date) -> Double? {
        guard let last = samples.last, now.timeIntervalSince(last.timestamp) <= Self.stoppedAfter else { return nil }
        let recent = samples.filter { last.timestamp.timeIntervalSince($0.timestamp) < window + 0.5 }
        let reported = recent.compactMap(\.reportedSpeed)
        if !reported.isEmpty, reported.count * 2 >= recent.count {
            return reported.reduce(0, +) / Double(reported.count)
        }
        // no trusted phone speed: displacement over a longer stretch
        let span = max(window, fallback)
        let pts = samples.filter { last.timestamp.timeIntervalSince($0.timestamp) < span + 0.5 }
        guard let first = pts.first, pts.count >= 2 else { return nil }
        let dt = last.timestamp.timeIntervalSince(first.timestamp)
        guard dt >= 2 else { return nil }
        return Geo.distance(first.coord, last.coord) / dt
    }

    public func pace(now: Date) -> Double? { speed(window: Self.paceWindow, now: now) }

    /// Shown as a dash: no recent reading, or slower than a shuffle.
    public static func isStopped(_ v: Double?) -> Bool { (v ?? 0) < stoppedBelow }

    /// "1.7" (mph, nearest tenth) or "–".
    public static func mphText(_ v: Double?) -> String {
        isStopped(v) ? "–" : String(format: "%.1f", (v ?? 0) * 2.236936)
    }

    /// "35:13" (minutes per mile) from the unrounded speed, or "–".
    public static func paceText(_ v: Double?) -> String {
        guard let v, !isStopped(v) else { return "–" }
        let secs = Int((Units.metersPerMile / v).rounded())
        if secs >= 6000 { return "–" }
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }
}

/// Time left on the route at the average moving speed so far.
public enum TimeLeft {
    /// nil until there's a minute of moving time to average.
    public static func seconds(distanceLeft: Double, distanceSoFar: Double, movingSeconds: Double) -> Double? {
        guard movingSeconds >= 60, distanceSoFar > 30 else { return nil }
        return distanceLeft / (distanceSoFar / movingSeconds)
    }
}

/// A hike with no trail picked: you may need as long to get back as you've been out.
public enum FreeHikeSunset {
    public static func backBy(now: Date, started: Date) -> Date { now.addingTimeInterval(now.timeIntervalSince(started)) }
}

/// A scripted walk for tests: joins a route partway, changes speed, stops, and has noisy readings.
/// Deterministic (seeded), one reading per second.
public enum SimWalk {
    public struct Phase: Sendable { public var seconds: Int; public var speed: Double; public var reportsSpeed: Bool }
    public static let phases: [Phase] = [
        Phase(seconds: 40, speed: 1.0, reportsSpeed: true),   // walking up to the trail from 40 m off it
        Phase(seconds: 60, speed: 0.8, reportsSpeed: true),
        Phase(seconds: 60, speed: 1.6, reportsSpeed: true),
        Phase(seconds: 45, speed: 0.5, reportsSpeed: true),
        Phase(seconds: 40, speed: 0, reportsSpeed: true),     // standing still
        Phase(seconds: 40, speed: 1.2, reportsSpeed: false),  // phone gives no speed: position fallback
        Phase(seconds: 60, speed: 1.3, reportsSpeed: true),
    ]

    public struct Reading: Sendable { public var t: Int; public var fix: Fix; public var trueSpeed: Double; public var phase: Int }

    /// `route` is walked from `joinAlong` metres in; the walk starts 40 m to its side.
    public static func readings(route: [LonLat], joinAlong: Double, start: Date, positionNoise: Double = 3,
                                speedNoise: Double = 0.15, seed: UInt64 = 7) -> [Reading] {
        var rng = seed
        func rand() -> Double {  // uniform -1...1
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double(rng >> 11) / Double(1 << 53) * 2 - 1
        }
        let line = Polyline(route)
        let join = line.point(at: joinAlong)
        let ahead = line.point(at: joinAlong + 20)
        let ex = (ahead.lon - join.lon) * cos(join.lat * .pi / 180), ny = ahead.lat - join.lat
        let L = max(1e-12, (ex * ex + ny * ny).squareRoot())
        let side40 = Geo.offset(join, east: -ny / L * 40, north: ex / L * 40)
        var out: [Reading] = []
        var t = 0, along = joinAlong, approach = 40.0
        for (pi, ph) in phases.enumerated() {
            for _ in 0..<ph.seconds {
                var p: LonLat
                if pi == 0 {
                    approach = max(0, approach - ph.speed)
                    let f = approach / 40
                    p = LonLat(join.lon + (side40.lon - join.lon) * f, join.lat + (side40.lat - join.lat) * f)
                } else {
                    along += ph.speed
                    p = line.point(at: along)
                }
                p = Geo.offset(p, east: rand() * positionNoise, north: rand() * positionNoise)
                let sp = ph.reportsSpeed ? max(0, ph.speed + rand() * speedNoise) : -1
                let fix = Fix(coord: p, horizontalAccuracy: 5, altitude: 1300 + Double(t) * 0.12, verticalAccuracy: 5,
                              timestamp: start.addingTimeInterval(Double(t)), speed: sp, speedAccuracy: ph.reportsSpeed ? 0.3 : -1)
                out.append(Reading(t: t, fix: fix, trueSpeed: ph.speed, phase: pi))
                t += 1
            }
        }
        return out
    }

    /// What CoreLocation would deliver with a distance filter: only readings `filter` metres from the last one sent.
    public static func filtered(_ rs: [Reading], filter: Double) -> [Reading] {
        guard filter > 0 else { return rs }
        var out: [Reading] = []
        for r in rs {
            if let l = out.last, Geo.distance(l.fix.coord, r.fix.coord) < filter { continue }
            out.append(r)
        }
        return out
    }
}

/// Where you're standing, how high, to the nearest foot. GPS altitude is smoothed (about a 10 s time constant,
/// slower for rough readings; readings worse than 40 m are ignored). Where the barometer reports, its small
/// changes carry the number between GPS fixes and GPS only corrects its slow drift, so walking uphill counts up
/// a foot at a time. To keep it from flickering while she stands still, the number moves only by 1 ft or more
/// with the barometer, 3 ft with GPS alone, or 5 ft while the reading is rough ("~"). Nothing is shown once the
/// last good reading is two minutes old.
public struct AltitudeSmoother: Sendable {
    /// GPS altitude, smoothed (metres)
    public private(set) var gps: Double?
    public private(set) var accuracy: Double?
    public private(set) var lastTime: Date?
    private var baro: Double?            // barometer, metres relative to when it started
    private var baroTime: Date?
    private var offset: Double?          // GPS minus barometer, corrected slowly
    public private(set) var shownFeet: Int?
    public static let maxAccuracy = 40.0
    public static let roughAbove = 10.0
    public static let staleAfter: TimeInterval = 120
    public init() {}

    /// The best estimate in metres: barometer plus its GPS offset, or GPS alone.
    public var meters: Double? {
        if let b = baro, let o = offset, let bt = baroTime, let lt = lastTime, abs(bt.timeIntervalSince(lt)) < Self.staleAfter { return b + o }
        return gps
    }
    public var usesBarometer: Bool { baro != nil && offset != nil }
    public var isRough: Bool { (accuracy ?? .infinity) > Self.roughAbove }

    public mutating func add(altitude: Double, verticalAccuracy: Double, at t: Date) {
        guard verticalAccuracy > 0, verticalAccuracy <= Self.maxAccuracy, altitude.isFinite else { return }
        if let m = gps, let lt = lastTime, t.timeIntervalSince(lt) >= 0, t.timeIntervalSince(lt) < Self.staleAfter {
            let dt = max(0.5, t.timeIntervalSince(lt))
            let k = max(0.05, min(1, dt / 10) * min(1, 8 / verticalAccuracy))
            gps = m + k * (altitude - m)
            accuracy = (accuracy ?? verticalAccuracy) * 0.7 + verticalAccuracy * 0.3
        } else {
            gps = altitude
            accuracy = verticalAccuracy
        }
        lastTime = t
        if let b = baro, let g = gps {
            // the barometer drifts with the weather; GPS pulls the offset back, slowly
            offset = offset.map { $0 + 0.02 * ((g - b) - $0) } ?? (g - b)
        }
        updateShown()
    }

    /// Barometer reading: metres relative to its own start (CMAltimeter's relative altitude).
    public mutating func addBarometer(relative: Double, at t: Date) {
        guard relative.isFinite else { return }
        if offset == nil, let g = gps { offset = g - relative }
        baro = relative
        baroTime = t
        updateShown()
    }

    private mutating func updateShown() {
        guard let m = meters else { return }
        let ft = Int((m * 3.28084).rounded())
        let step = isRough ? 5 : (usesBarometer ? 1 : 3)
        if let s = shownFeet, abs(ft - s) < step { return }
        shownFeet = ft
    }

    /// "4,523 ft", "~4,523 ft", or nil when there is no recent good reading.
    public func text(now: Date) -> String? {
        guard let s = shownFeet, let lt = lastTime, now.timeIntervalSince(lt) < Self.staleAfter else { return nil }
        let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
        return (isRough ? "~" : "") + (f.string(from: NSNumber(value: s)) ?? "\(s)") + " ft"
    }
}
