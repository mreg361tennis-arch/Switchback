import Foundation

public enum Units {
    public static let metersPerMile = 1609.344
    public static let feetPerMeter = 3.28084

    public static func miles(_ m: Double) -> String {
        let mi = m / metersPerMile
        return mi < 10 ? String(format: "%.1f mi", mi) : String(format: "%.0f mi", mi)
    }

    public static func feet(_ m: Double) -> String {
        let ft = Int((m * feetPerMeter).rounded())
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return (f.string(from: NSNumber(value: ft)) ?? "\(ft)") + " ft"
    }

    public static func duration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// For tight columns: "45m", "1h 33m", "10h 45m", "2h".
    public static func shortDuration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    public static func clock(seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    /// Short distances for turn prompts: feet under a tenth of a mile, rounded to 50 ft; miles beyond.
    public static func shortDistance(_ m: Double) -> String {
        let ft = m * feetPerMeter
        if ft < 528 { return "\(max(50, Int((ft / 50).rounded()) * 50)) ft" }
        return String(format: "%.1f mi", m / metersPerMile)
    }

    public static func bytes(_ b: Int) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: Int64(b))
    }

    /// Minutes per mile, from meters and seconds.
    public static func pace(meters: Double, seconds: Double) -> String {
        guard meters > 50, seconds > 0 else { return "–" }
        let minPerMile = seconds / 60 / (meters / metersPerMile)
        let m = Int(minPerMile), s = Int((minPerMile - Double(m)) * 60)
        return String(format: "%d:%02d /mi", m, s)
    }
}

public enum GPX {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func track(name: String, points: [LonLat], elevations: [Double]? = nil, times: [Date]? = nil) -> String {
        let iso = ISO8601DateFormatter()
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Switchback" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>\(esc(name))</name><trkseg>

        """
        for (i, p) in points.enumerated() {
            s += String(format: "<trkpt lat=\"%.6f\" lon=\"%.6f\">", p.lat, p.lon)
            if let e = elevations, i < e.count { s += String(format: "<ele>%.1f</ele>", e[i]) }
            if let t = times, i < t.count { s += "<time>\(iso.string(from: t[i]))</time>" }
            s += "</trkpt>\n"
        }
        s += "</trkseg></trk>\n</gpx>\n"
        return s
    }

    public static func trail(_ t: Trail) -> String {
        let line = Polyline(t.coords)
        let elev = t.coords.indices.map { i -> Double in
            let d = line.cumulative[i]
            return t.profile.min(by: { abs($0.distance - d) < abs($1.distance - d) })?.elevation ?? 0
        }
        return track(name: t.name, points: t.coords, elevations: elev)
    }
}

public enum TileMath {
    public static func tileXY(_ p: LonLat, zoom z: Int) -> (x: Double, y: Double) {
        let n = pow(2.0, Double(z))
        let x = (p.lon + 180) / 360 * n
        let latR = p.lat * .pi / 180
        let y = (1 - asinh(tan(latR)) / .pi) / 2 * n
        return (x, y)
    }

    public static func tileCount(bbox: [Double], zoom z: Int) -> Int {
        let a = tileXY(LonLat(bbox[0], bbox[3]), zoom: z)
        let b = tileXY(LonLat(bbox[2], bbox[1]), zoom: z)
        return (Int(b.x) - Int(a.x) + 1) * (Int(b.y) - Int(a.y) + 1)
    }

    /// Highest zoom of the terrain-shading tiles (raster-dem, 256 px). Zoom 12 is about 31 m per
    /// pixel at Sedona's latitude, plenty for soft shading, and a quarter of zoom 13's download.
    public static let terrainMaxZoom = 12

    /// What a download of an area holds, by source. OpenFreeMap's base map stops at zoom 14,
    /// terrain shading at `terrainMaxZoom`, and contours cover zooms 11 to 14.
    public struct AreaEstimate: Equatable, Sendable {
        public var baseTiles: Int
        public var baseBytes: Int
        public var terrainBytes: Int
        public var contourBytes: Int
        public var totalBytes: Int { baseBytes + terrainBytes + contourBytes }
    }

    public static func estimate(bbox: [Double], zooms: ClosedRange<Int>, stats: TileStats?) -> AreaEstimate {
        var e = AreaEstimate(baseTiles: 0, baseBytes: 0, terrainBytes: 0, contourBytes: 0)
        for z in zooms {
            let n = tileCount(bbox: bbox, zoom: z)
            let k = String(z)
            if z <= 14 {
                e.baseTiles += n
                e.baseBytes += Int(Double(n) * (stats?.baseAvgBytes?[k] ?? 20_000))
            }
            if z >= 11 && z <= 14 { e.contourBytes += Int(Double(n) * (stats?.contourAvgBytes?[k] ?? 5_000)) }
            if z <= terrainMaxZoom { e.terrainBytes += Int(Double(n) * (stats?.terrainAvgBytes?[k] ?? 60_000)) }
        }
        return e
    }

    public static func estimateBytes(bbox: [Double], zooms: ClosedRange<Int>, stats: TileStats?) -> Int {
        estimate(bbox: bbox, zooms: zooms, stats: stats).totalBytes
    }

    /// Splits an area into a grid of parts that each stay within a per-download limit on base-map
    /// tiles and bytes. Returns nil when it would take more than `maxParts` parts.
    public static func split(bbox: [Double], zooms: ClosedRange<Int>, stats: TileStats?,
                             maxTiles: Int, maxBytes: Int, maxParts: Int = 30) -> [[Double]]? {
        func fits(_ b: [Double]) -> Bool {
            let e = estimate(bbox: b, zooms: zooms, stats: stats)
            return e.baseTiles <= maxTiles && e.baseBytes <= maxBytes
        }
        if fits(bbox) { return [bbox] }
        let midLat = (bbox[1] + bbox[3]) / 2 * .pi / 180
        let widthM = (bbox[2] - bbox[0]) * cos(midLat), heightM = bbox[3] - bbox[1]
        var options: [(cols: Int, rows: Int)] = []
        for c in 1...maxParts { for r in 1...maxParts where c * r <= maxParts && c * r > 1 { options.append((c, r)) } }
        // fewest parts first; among equal counts, cells closest to square
        options.sort { a, b in
            if a.cols * a.rows != b.cols * b.rows { return a.cols * a.rows < b.cols * b.rows }
            let sa = abs(log((widthM / Double(a.cols)) / (heightM / Double(a.rows))))
            let sb = abs(log((widthM / Double(b.cols)) / (heightM / Double(b.rows))))
            return sa < sb
        }
        for o in options {
            let dx = (bbox[2] - bbox[0]) / Double(o.cols), dy = (bbox[3] - bbox[1]) / Double(o.rows)
            var parts: [[Double]] = []
            for r in 0..<o.rows {      // north row first, west to east, like reading a page
                for c in 0..<o.cols {
                    let top = bbox[3] - Double(r) * dy
                    parts.append([bbox[0] + Double(c) * dx, top - dy, bbox[0] + Double(c + 1) * dx, top])
                }
            }
            if parts.allSatisfy(fits) { return parts }
        }
        return nil
    }
}
