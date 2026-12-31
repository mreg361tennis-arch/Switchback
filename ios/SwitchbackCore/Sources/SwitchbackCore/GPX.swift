import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A route or recorded track read from a .gpx file (AllTrails' "GPX Track" export, or any other app's).
public struct GPXFile: Sendable {
    public var name: String
    public var creator: String
    public var points: [LonLat]
    public var elevations: [Double?]
    /// true when the file had only route points (rtept), a few waypoints rather than the walked line.
    public var isRouteOnly: Bool

    public var fromAllTrails: Bool { creator.lowercased().contains("alltrails") }

    public init(name: String, creator: String, points: [LonLat], elevations: [Double?], isRouteOnly: Bool) {
        self.name = name; self.creator = creator; self.points = points; self.elevations = elevations; self.isRouteOnly = isRouteOnly
    }

    /// Reads the longest track (all its segments joined) or, failing that, the longest route.
    public static func parse(_ data: Data) -> GPXFile? {
        let p = Parser()
        let x = XMLParser(data: data)
        x.delegate = p
        guard x.parse() || !p.tracks.isEmpty || !p.routes.isEmpty else { return nil }
        let useTrack = p.tracks.contains { $0.pts.count >= 2 }
        let pick = (useTrack ? p.tracks : p.routes).max { $0.pts.count < $1.pts.count }
        guard let best = pick, best.pts.count >= 2 else { return nil }
        let name = [best.name, p.metaName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "Imported route"
        return GPXFile(name: name, creator: p.creator, points: best.pts.map(\.0), elevations: best.pts.map(\.1), isRouteOnly: !useTrack)
    }

    private final class Parser: NSObject, XMLParserDelegate {
        struct Line { var name: String?; var pts: [(LonLat, Double?)] = [] }
        var tracks: [Line] = [], routes: [Line] = []
        var creator = "", metaName: String?
        private var cur: Line?, inTrack = false, inMeta = false
        private var pt: LonLat?, ele: Double?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?,
                    attributes a: [String: String] = [:]) {
            text = ""
            switch el.lowercased() {
            case "gpx": creator = a["creator"] ?? ""
            case "metadata": inMeta = true
            case "trk": cur = Line(); inTrack = true
            case "rte": cur = Line(); inTrack = false
            case "trkpt", "rtept":
                if let la = a["lat"].flatMap(Double.init), let lo = a["lon"].flatMap(Double.init),
                   abs(la) <= 90, abs(lo) <= 180 { pt = LonLat(lo, la) } else { pt = nil }
                ele = nil
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ parser: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }
        func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch el.lowercased() {
            case "ele": ele = Double(t)
            case "name":
                if pt == nil, cur != nil, cur?.name == nil { cur?.name = t }
                else if inMeta, metaName == nil { metaName = t }
            case "trkpt", "rtept":
                if let p = pt { cur?.pts.append((p, ele)) }
                pt = nil
            case "trk": if let c = cur { tracks.append(c) }; cur = nil
            case "rte": if let c = cur { routes.append(c) }; cur = nil
            case "metadata": inMeta = false
            default: break
            }
            text = ""
        }
    }
}

public enum GPXImport {
    /// Walks back the way it came: the second half retraces the first.
    static func isRetrace(_ pts: [LonLat], cum: [Double]) -> Int? {
        guard pts.count >= 6, let total = cum.last, total > 100 else { return nil }
        guard Geo.distance(pts[0], pts[pts.count - 1]) < 60 else { return nil }
        // the turnaround: the point farthest along the way out, at about half the length
        let half = total / 2
        guard let k = cum.firstIndex(where: { $0 >= half }) else { return nil }
        let out = Polyline(Array(pts[0...k]))
        let back = pts[k...]
        let near = back.filter { out.project($0).distanceFromLine <= 25 }.count
        return Double(near) >= 0.9 * Double(back.count) ? k : nil
    }

    /// Elevation for each point: the file's own, gaps filled from neighbours, smoothed over about 60 m
    /// (GPS and DEM noise, not the climb), resampled every 10 m for the profile and the climb.
    static func profile(_ pts: [LonLat], _ ele: [Double?]) -> (d: [Double], e: [Double])? {
        let known = ele.compactMap { $0 }
        guard known.count >= max(2, pts.count / 2) else { return nil }
        var e = ele
        var last: Double? = nil
        for i in e.indices { if let v = e[i] { last = v } else { e[i] = last } }
        last = nil
        for i in e.indices.reversed() { if let v = e[i] { last = v } else { e[i] = last } }
        let vals = e.map { $0 ?? known[0] }
        var cum = [0.0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + Geo.distance(pts[i - 1], pts[i])) }
        guard let total = cum.last, total > 0 else { return nil }
        var d: [Double] = [], out: [Double] = []
        var j = 0
        var x = 0.0
        while x <= total {
            while j < cum.count - 2 && cum[j + 1] < x { j += 1 }
            let span = cum[j + 1] - cum[j]
            let f = span > 0 ? (x - cum[j]) / span : 0
            d.append(x); out.append(vals[j] + (vals[j + 1] - vals[j]) * f)
            x += 10
        }
        // 60 m moving average
        let w = 3
        let sm = out.indices.map { i -> Double in
            let lo = max(0, i - w), hi = min(out.count - 1, i + w)
            return out[lo...hi].reduce(0, +) / Double(hi - lo + 1)
        }
        return (d, sm)
    }

    /// A full trail from the file: its exact line (not moved onto our trails), climb, chart, difficulty,
    /// time, and turns where it follows trails we know (`builder`, when the area is loaded).
    public static func makeTrail(_ f: GPXFile, id: String, builder: RouteBuilder? = nil) -> Trail? {
        var pts: [LonLat] = []
        var eles: [Double?] = []
        for (p, e) in zip(f.points, f.elevations) where pts.last.map({ Geo.distance($0, p) > 0.5 }) ?? true {
            pts.append(p); eles.append(e)
        }
        guard pts.count >= 2 else { return nil }
        var cum = [0.0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + Geo.distance(pts[i - 1], pts[i])) }
        let total = cum.last ?? 0
        guard total > 20 else { return nil }
        let k = isRetrace(pts, cum: cum)
        // a walk that ends somewhere else is kept as .loop with its ends apart: routeLabel says "Point to point"
        let type: RouteType = k != nil ? .outAndBack : .loop
        // an out-and-back keeps the way out as its line, like every other out-and-back trail
        let line = k.map { Array(pts[0...$0]) } ?? pts
        let lineEle = k.map { Array(eles[0...$0]) } ?? eles
        let oneWay = k.map { cum[$0] } ?? total
        let walk = type == .outAndBack ? 2 * oneWay : total
        var dists: [Double] = [], vals: [Double] = []
        if let pr = profile(line, lineEle) { dists = pr.d; vals = pr.e }
        let (up, down) = vals.isEmpty ? (0.0, 0.0) : TrailStats.gainLoss(vals)
        let gain = type == .outAndBack ? up + down : up
        let loss = type == .outAndBack ? up + down : down
        let step = max(1, dists.count / 300)
        var prof = stride(from: 0, to: dists.count, by: step).map { ProfilePoint(distance: dists[$0], elevation: vals[$0]) }
        if let ld = dists.last, prof.last?.distance != ld { prof.append(ProfilePoint(distance: ld, elevation: vals.last ?? 0)) }
        let lons = pts.map(\.lon), lats = pts.map(\.lat)
        let near: Trail? = builder.flatMap { b in b.snap(pts[0], within: 300).flatMap { b.trail(b.network.edges[$0.edge].line) } }
        return Trail(id: id, name: f.name, subtitle: nil, source: f.fromAllTrails ? "alltrails" : "gpx",
                     parkId: near?.parkId, parkName: near?.parkName, areas: near?.areas ?? [], locality: near?.locality,
                     start: pts[0], routeKind: "import",
                     lengthM: walk, oneWayM: oneWay, gainM: gain, lossM: loss,
                     difficulty: vals.isEmpty ? .moderate : TrailStats.difficulty(gainM: gain, lengthM: walk, dists: dists, eles: vals),
                     minutes: HikingPace.minutes(lengthM: walk, gainM: gain), routeType: type,
                     maxEleM: vals.max() ?? 0, minEleM: vals.min() ?? 0, startEleM: vals.first ?? 0,
                     coords: line, display: [line], profile: prof,
                     bbox: [lons.min() ?? 0, lats.min() ?? 0, lons.max() ?? 0, lats.max() ?? 0], downloadBytes: nil,
                     junctions: builder.map { turns(line, using: $0) }, aka: nil, city: near?.city, state: near?.state)
    }

    /// Turns along the line where it moves from one named trail to another we know (within 15 m).
    public static func turns(_ line: [LonLat], using b: RouteBuilder) -> [Junction] {
        var out: [Junction] = []
        var along = 0.0
        var runName: String? = nil, runStart = 0.0
        var prevName: String? = nil
        var lastPt = line[0]
        var nextSample = 0.0
        var i = 0
        let poly = Polyline(line)
        while i < line.count {
            if i > 0 { along += Geo.distance(lastPt, line[i]) }
            lastPt = line[i]
            if along >= nextSample {
                nextSample = along + 10
                let n = b.snap(line[i], within: 15).map { b.name(of: b.network.edges[$0.edge].line) }.flatMap { $0.isEmpty ? nil : $0 }
                if let n, n != runName {
                    // a new named trail: a cue where we joined it, once we've been on the last one 50 m or more
                    if let p = prevName, p != n, along - runStart >= 50, along > 15, along < poly.length - 15 {
                        let turn = turnAngle(poly, at: along)
                        if out.last.map({ along - $0.along >= 25 }) ?? true {
                            out.append(Junction(along: along, turn: turn, names: n, onto: n))
                        }
                    }
                    runName = n; runStart = along; prevName = n
                }
            }
            i += 1
        }
        return out
    }
}

extension GPXImport {
    /// Signed turn in degrees (negative is left) at a distance along a line, from 15 m before to 15 m after.
    static func turnAngle(_ poly: Polyline, at x: Double) -> Double {
        let p0 = poly.point(at: max(0, x - 15)), p1 = poly.point(at: x), p2 = poly.point(at: min(poly.length, x + 15))
        func bearing(_ a: LonLat, _ b: LonLat) -> Double {
            atan2((b.lon - a.lon) * cos(a.lat * .pi / 180), b.lat - a.lat) * 180 / .pi
        }
        var d = bearing(p1, p2) - bearing(p0, p1)
        while d > 180 { d -= 360 }
        while d <= -180 { d += 360 }
        return d.rounded()
    }
}
