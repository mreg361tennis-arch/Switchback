import Foundation

/// Sunset from the NOAA sunrise/sunset algorithm, accurate to about a minute. Works offline.
public enum Sun {
    public static func sunset(on date: Date, lat: Double, lon: Double, timeZone: TimeZone) -> Date? {
        event(rising: false, on: date, lat: lat, lon: lon, timeZone: timeZone)
    }

    public static func sunrise(on date: Date, lat: Double, lon: Double, timeZone: TimeZone) -> Date? {
        event(rising: true, on: date, lat: lat, lon: lon, timeZone: timeZone)
    }

    private static func event(rising: Bool, on date: Date, lat: Double, lon: Double, timeZone: TimeZone) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let n = cal.ordinality(of: .day, in: .year, for: date) else { return nil }
        let rad = Double.pi / 180
        let lngHour = lon / 15
        let t = Double(n) + ((rising ? 6 : 18) - lngHour) / 24
        let m = 0.9856 * t - 3.289
        var l = m + 1.916 * sin(m * rad) + 0.020 * sin(2 * m * rad) + 282.634
        l = l.truncatingRemainder(dividingBy: 360); if l < 0 { l += 360 }
        var ra = atan(0.91764 * tan(l * rad)) / rad
        ra = ra.truncatingRemainder(dividingBy: 360); if ra < 0 { ra += 360 }
        ra += floor(l / 90) * 90 - floor(ra / 90) * 90
        ra /= 15
        let sinDec = 0.39782 * sin(l * rad)
        let cosDec = cos(asin(sinDec))
        let cosH = (cos(90.833 * rad) - sinDec * sin(lat * rad)) / (cosDec * cos(lat * rad))
        guard cosH >= -1, cosH <= 1 else { return nil }   // no sunset that day (polar)
        let h = (rising ? 360 - acos(cosH) / rad : acos(cosH) / rad) / 15
        let localT = h + ra - 0.06571 * t - 6.622
        var ut = (localT - lngHour).truncatingRemainder(dividingBy: 24); if ut < 0 { ut += 24 }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day], from: date)
        guard let midnightUTC = utc.date(from: DateComponents(year: c.year, month: c.month, day: c.day)) else { return nil }
        var result = midnightUTC.addingTimeInterval(ut * 3600)
        // west of Greenwich the evening's sunset falls on the next UTC day
        if let start = cal.date(bySettingHour: rising ? 0 : 12, minute: 0, second: 0, of: date), result < start { result += 86_400 }
        if let end = cal.date(bySettingHour: 23, minute: 59, second: 59, of: date), result > end { result -= 86_400 }
        return result
    }
}

/// When a hike will end, from the pace so far.
public enum FinishEstimate {
    /// Seconds left: distance at your pace so far, counting stops (pass the time since you started),
    /// or the hiking pace of 2 mph until there are 10 minutes to go on; plus 30 minutes per 1,000 ft
    /// of climbing left. Leans long, because a short guess could leave someone out after dark.
    public static func secondsLeft(distanceLeft: Double, climbLeft: Double, distanceSoFar: Double, movingSeconds: Double) -> Double {
        let speed = (movingSeconds > 600 && distanceSoFar > 300) ? max(0.4, min(1.8, distanceSoFar / movingSeconds)) : HikingPace.metersPerSecond
        return distanceLeft / speed + max(0, climbLeft) * HikingPace.secondsPerMeterClimbed
    }
}

/// Naismith's rule at a hiking pace: 2 mph plus 30 minutes per 1,000 ft of climbing. Used for every
/// time estimate: trail pages, lists, loops, drawn routes, directions and the sunset warning.
public enum HikingPace {
    public static let metersPerSecond = 2.0 * 1609.344 / 3600          // 2 mph
    public static let secondsPerMeterClimbed = 1800.0 / 304.8          // 30 min per 1,000 ft
    public static func minutes(lengthM: Double, gainM: Double) -> Int {
        Int(((lengthM / metersPerSecond + max(0, gainM) * secondsPerMeterClimbed) / 60).rounded())
    }
}

public enum ProfileMath {
    /// Elevation at a distance along the profile, interpolated.
    public static func elevation(_ p: [ProfilePoint], at d: Double) -> Double? {
        guard let first = p.first, let last = p.last else { return nil }
        if d <= first.distance { return first.elevation }
        if d >= last.distance { return last.elevation }
        guard let i = p.firstIndex(where: { $0.distance >= d }), i > 0 else { return first.elevation }
        let a = p[i - 1], b = p[i]
        let f = (d - a.distance) / max(1e-9, b.distance - a.distance)
        return a.elevation + f * (b.elevation - a.elevation)
    }

    /// Grade (rise over run) over about 100 m centred on d.
    public static func grade(_ p: [ProfilePoint], at d: Double, window: Double = 50) -> Double {
        guard let e1 = elevation(p, at: d - window), let e2 = elevation(p, at: d + window) else { return 0 }
        let lo = max(p.first?.distance ?? 0, d - window), hi = min(p.last?.distance ?? 0, d + window)
        return hi > lo ? (e2 - e1) / (hi - lo) : 0
    }

    /// Stretches steeper than `threshold` (absolute grade), as [start, end] distances.
    public static func steepStretches(_ p: [ProfilePoint], threshold: Double) -> [ClosedRange<Double>] {
        guard let last = p.last?.distance, last > 0 else { return [] }
        var out: [ClosedRange<Double>] = []
        var start: Double?
        var d = 0.0
        while d <= last {
            let steep = abs(grade(p, at: d)) >= threshold
            if steep, start == nil { start = d }
            if !steep, let s = start { if d - s >= 40 { out.append(s...d) }; start = nil }
            d += 20
        }
        if let s = start, last - s >= 40 { out.append(s...last) }
        return out
    }

    /// Climb colors: stretches that climb (in walking order) at `medium` (orange) or `big` (red) and up. A
    /// descent is never marked, so an out-and-back's way down reads as easy. Checked on 898 Sedona-area hikes
    /// (Dec 2026, 50 m stretches): 15% shows on 163 of them (Devil's Bridge's stairs, Soldier Pass), 25% on 61
    /// (Cathedral Rock, Bear Mountain), and neither on flat walks like West Fork or Bell Rock Pathway.
    public static let mediumClimb = 0.15, bigClimb = 0.25
    public static func climbStretches(_ p: [ProfilePoint]) -> [(range: ClosedRange<Double>, big: Bool)] {
        guard let last = p.last?.distance, last > 0 else { return [] }
        func level(_ d: Double) -> Int {
            let g = grade(p, at: d)
            return g >= bigClimb ? 2 : g >= mediumClimb ? 1 : 0
        }
        var out: [(ClosedRange<Double>, Bool)] = []
        var start: Double?, cur = 0
        var d = 0.0
        while d <= last {
            let l = level(d)
            if l != cur {
                if let s = start, cur > 0, d - s >= 30 { out.append((s...d, cur == 2)) }
                start = l > 0 ? d : nil
                cur = l
            }
            d += 20
        }
        if let s = start, cur > 0, last - s >= 30 { out.append((s...last, cur == 2)) }
        return out.map { (range: $0.0, big: $0.1) }
    }
}
