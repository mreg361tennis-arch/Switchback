import Foundation

public struct LonLat: Codable, Hashable, Sendable {
    public var lon: Double
    public var lat: Double
    public init(_ lon: Double, _ lat: Double) { self.lon = lon; self.lat = lat }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        lon = try c.decode(Double.self)
        lat = try c.decode(Double.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(lon)
        try c.encode(lat)
    }
}

public enum Difficulty: String, Codable, CaseIterable, Sendable {
    case easy, moderate, hard
    public var label: String { rawValue.capitalized }
}

public enum RouteType: String, Codable, CaseIterable, Sendable {
    case loop
    case outAndBack = "out_and_back"
    public var label: String { self == .loop ? "Loop" : "Out & back" }
}

public struct ProfilePoint: Codable, Hashable, Sendable {
    public var distance: Double  // meters from start
    public var elevation: Double // meters
    public init(distance: Double, elevation: Double) { self.distance = distance; self.elevation = elevation }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        distance = try c.decode(Double.self)
        elevation = try c.decode(Double.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(distance)
        try c.encode(elevation)
    }
}

/// Where another trail meets the route: metres along the route (one way), the turn the route takes
/// there in degrees (+ is right), and the other trails' names. Stored as [along, turn, "names"].
public struct Junction: Codable, Hashable, Sendable {
    public var along: Double
    public var turn: Double
    public var names: String
    /// The trail you are on after this junction (loops and drawn routes); nil means the trail itself.
    public var onto: String?
    /// The route turns back on itself here.
    public var uTurn: Bool
    public init(along: Double, turn: Double, names: String, onto: String? = nil, uTurn: Bool = false) {
        self.along = along; self.turn = turn; self.names = names; self.onto = onto; self.uTurn = uTurn
    }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        along = try c.decode(Double.self)
        turn = try c.decode(Double.self)
        names = try c.decode(String.self)
        var o: String? = nil
        var u = false
        if !c.isAtEnd { o = try c.decodeIfPresent(String.self) }
        if !c.isAtEnd, let b = try? c.decode(Bool.self) { u = b }
        onto = o
        uTurn = u
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(along); try c.encode(turn); try c.encode(names)
        if onto != nil || uTurn { try c.encode(onto) }
        if uTurn { try c.encode(true) }
    }
}

/// A landmark along the route: [along_m, kind, name, lon, lat, via]. "via" names the short side trail it is on,
/// when it isn't on this trail itself ("via Soldier Pass Cave Trail"). Kinds: see LandmarkKind.
public struct Landmark: Codable, Hashable, Sendable, Identifiable {
    public var along: Double
    public var kind: String
    public var name: String
    public var coord: LonLat
    public var via: String? = nil
    public var id: String { "\(kind)-\(Int(along))-\(name)" }
    public init(along: Double, kind: String, name: String, coord: LonLat, via: String? = nil) {
        self.along = along; self.kind = kind; self.name = name; self.coord = coord; self.via = via
    }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        along = try c.decode(Double.self)
        kind = try c.decode(String.self)
        name = try c.decode(String.self)
        coord = LonLat(try c.decode(Double.self), try c.decode(Double.self))
        if !c.isAtEnd, let v = try? c.decode(String.self), !v.isEmpty { via = v }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(along); try c.encode(kind); try c.encode(name); try c.encode(coord.lon); try c.encode(coord.lat)
        if let via { try c.encode(via) }
    }
    /// "Viewpoint", or the name when it has one.
    public var title: String { name.isEmpty ? kindLabel : name }
    public var kindLabel: String { LandmarkKind.label(kind) }
    public var symbol: String { LandmarkKind.symbol(kind) }
}

/// Labels and map symbols shared by trail landmarks and searchable places.
public enum LandmarkKind {
    public static let all = ["viewpoint", "peak", "spring", "waterfall", "arch", "cave", "pool", "sinkhole",
                             "rock", "saddle", "historic", "attraction"]
    public static func label(_ kind: String) -> String {
        switch kind {
        case "viewpoint": return "Viewpoint"
        case "peak": return "Peak"
        case "spring": return "Spring"
        case "waterfall": return "Waterfall"
        case "arch": return "Arch"
        case "cave": return "Cave"
        case "pool": return "Pool"
        case "sinkhole": return "Sinkhole"
        case "rock": return "Rock formation"
        case "saddle": return "Pass"
        case "historic": return "Historic site"
        case "attraction": return "Sight"
        case "trailhead": return "Trailhead"
        case "camp": return "Campground"
        case "plateau": return "Mesa"
        case "locality": return "Place"
        case "named": return "Place"
        case "rest": return "Rest stop"
        case "canyon": return "Canyon"
        case "creek": return "Creek"
        case "tank": return "Tank"
        case "lake": return "Lake"
        case "parking": return "Parking"
        case "saved": return "Saved place"
        case "address": return "Address"
        default: return kind.capitalized
        }
    }
    public static func symbol(_ kind: String) -> String {
        switch kind {
        case "viewpoint": return "binoculars.fill"
        case "peak": return "mountain.2.fill"
        case "spring": return "drop.fill"
        case "waterfall": return "water.waves"
        case "arch": return "circle.bottomhalf.filled"
        case "cave": return "circle.inset.filled"
        case "pool": return "drop.circle.fill"
        case "sinkhole": return "circle.dashed"
        case "rock": return "triangle.fill"
        case "saddle": return "chevron.up.chevron.down"
        case "historic": return "building.columns.fill"
        case "attraction": return "star.fill"
        case "trailhead": return "figure.hiking"
        case "camp": return "tent.fill"
        case "plateau": return "square.fill"
        case "locality": return "mappin"
        case "rest": return "house.fill"
        case "canyon", "creek": return "water.waves"
        case "tank", "lake": return "drop.fill"
        case "parking": return "car.fill"
        case "saved": return "mappin"
        default: return "mappin.and.ellipse"
        }
    }
}

public struct Scenic: Codable, Hashable, Sendable {
    public var score: Double
    public var reasons: [String]
    public init(score: Double, reasons: [String]) { self.score = score; self.reasons = reasons }
}

/// The public car park nearest the trail's start (within 500 m).
public struct TrailParking: Codable, Hashable, Sendable {
    public var name: String
    public var coord: LonLat
    public var distM: Double
    enum CodingKeys: String, CodingKey { case name, coord, distM = "dist_m" }
    public init(name: String, coord: LonLat, distM: Double) { self.name = name; self.coord = coord; self.distM = distM }
}

public struct Trail: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var subtitle: String?
    public var source: String
    public var parkId: String?
    public var parkName: String?
    public var areas: [String]
    public var locality: String?
    public var start: LonLat
    public var routeKind: String
    public var lengthM: Double
    public var oneWayM: Double
    public var gainM: Double
    public var lossM: Double
    public var difficulty: Difficulty
    public var minutes: Int
    public var routeType: RouteType
    public var maxEleM: Double
    public var minEleM: Double
    public var startEleM: Double
    public var coords: [LonLat]
    public var display: [[LonLat]]
    public var profile: [ProfilePoint]
    public var bbox: [Double]
    public var downloadBytes: Int?
    public var junctions: [Junction]? = nil
    /// Other names the same trail is listed under (misspellings merged away in the data build).
    public var aka: [String]? = nil
    /// Nearest city, town or village, and the region's state, for search results.
    public var city: String? = nil
    public var state: String? = nil
    /// Loops made from several trails in the data build.
    public var combo: Combo? = nil
    /// Routes drawn or extended in the app: the stretches of the network they follow.
    public var pieces: [RoutePiece]? = nil
    public var landmarks: [Landmark]? = nil
    public var parking: TrailParking? = nil
    /// Set for trails that came from TrailSplits rather than our own data.
    public var external: String? = nil
    /// How worth doing it is, from views, landmarks and nearby streets (data build). The score only orders
    /// lists; the app shows the reasons, never the number.
    public var scenic: Scenic? = nil
    /// For a suggested hike to a landmark ("Cathedral Rock via Baldwin"): the landmark's name.
    public var viaTo: String? = nil
    /// What OpenStreetMap records about the trail: surface, dogs, wheelchair, fee, toilets, water. Only what
    /// is tagged; a missing key means unknown, never "no".
    public var info: [String: String]? = nil
    /// A suggested route that crosses a creek with no bridge mapped: "Crosses Oak Creek, no bridge mapped".
    public var wetCrossing: String? = nil
    /// A short trail named for the place it leads to ("Soldier Pass Cave Trail" -> "Soldier Pass Cave").
    public var sideTo: String? = nil
    /// A suggested route to a peak that ends where the mapped trail stops, below the top: said plainly.
    public var endNote: String? = nil
    /// A card made from an AllTrails page: how ours compares ("Our route, matched by name and distance...").
    public var matchNote: String? = nil
    /// A card made from an AllTrails page with no route found yet: figures only, until a GPX file adds one.
    public var noRoute: Bool? = nil
    /// The Forest Service or Park Service line this trail was checked against when the data was built.
    public var official: OfficialLine? = nil
    /// Where the trail goes into a park from outside it, in walking order (newer data only).
    public var entries: [ParkEntry]? = nil
    /// Who manages the land at the start, from USGS PAD-US (newer data, US only).
    public var land: LandInfo? = nil
    /// "0.3 mi side trail to Soldier Pass Cave"
    public var sideLine: String? {
        sideTo.map { "\(Units.miles(routeType == .outAndBack ? oneWayM : lengthM)) side trail to \($0)" }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, subtitle, source, areas, locality, start, coords, display, profile, bbox, difficulty, minutes
        case parkId = "park_id", parkName = "park_name", routeKind = "route_kind"
        case lengthM = "length_m", oneWayM = "one_way_m", gainM = "gain_m", lossM = "loss_m"
        case routeType = "route_type", maxEleM = "max_ele_m", minEleM = "min_ele_m", startEleM = "start_ele_m"
        case downloadBytes = "download_bytes", junctions, aka, city, state, combo, pieces, landmarks, parking, external, scenic, viaTo = "via_to", info, wetCrossing = "wet_crossing", sideTo = "side_to", endNote = "end_note", matchNote = "match_note", noRoute = "no_route", official, entries, land
    }

    /// "Good to know" rows in reading order: (label, value).
    public var goodToKnow: [(String, String)] {
        guard let i = info else { return [] }
        var out: [(String, String)] = []
        if let v = i["fee"] { out.append(("Fee or pass", v == "yes" ? "Required" : v == "no" ? "None listed" : v)) }
        if let v = i["dogs"] { out.append(("Dogs", v)) }
        if let v = i["toilets"] { out.append(("Toilets at the start", v == "yes" ? "Yes" : "No")) }
        if let v = i["water"] { out.append(("Drinking water at the start", v == "yes" ? "Yes" : "No")) }
        if let v = i["surface"] { out.append(("Surface", v.prefix(1).uppercased() + v.dropFirst())) }
        if let v = i["wheelchair"] { out.append(("Wheelchair access", v)) }
        return out
    }

    /// "Wide views · Passes Seven Sacred Pools", or "" when there's nothing to say.
    public var scenicLine: String { (scenic?.reasons ?? []).joined(separator: " · ") }

    /// "Red Rock-Secret Mountain Wilderness · Sedona, AZ" for list rows.
    public var placeLine: String {
        if placeRepeatsCity { return place.lowercased().hasPrefix("near ") ? "Near " + cityState : cityState }
        return [place, cityState].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// True when the place is just the town again ("near Sedona" and "Sedona, AZ").
    public var placeRepeatsCity: Bool {
        guard let c = city, !c.isEmpty, !cityState.isEmpty else { return false }
        return place.lowercased().contains(c.lowercased())
    }

    /// "Sedona, AZ", or "" when unknown.
    public var cityState: String { [city ?? "", state ?? ""].filter { !$0.isEmpty }.joined(separator: ", ") }

    /// Where the trail sits, for list rows: park name or nothing.
    public var place: String {
        if let s = subtitle, !s.isEmpty { return s }
        return parkName ?? areas.first ?? locality ?? ""
    }
}

public struct Park: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var designation: String
    public var website: String
    public var bbox: [Double]
    public var areaKm2: Double
    public var outline: GeoJSONPolygonish
    public var trailIds: [String]
    public var downloadBytes: Int?
    public var city: String? = nil
    public var state: String? = nil
    /// Where the website came from: "OpenStreetMap" or "Wikidata".
    public var websiteSource: String? = nil
    /// Who runs it, as OpenStreetMap or the land-manager data has it ("US Forest Service").
    public var manager: String? = nil
    public var cityState: String { [city ?? "", state ?? ""].filter { !$0.isEmpty }.joined(separator: ", ") }

    enum CodingKeys: String, CodingKey {
        case id, name, designation, website, bbox, outline, city, state
        case websiteSource = "website_source", manager = "operator"
        case areaKm2 = "area_km2", trailIds = "trail_ids", downloadBytes = "download_bytes"
    }
}

/// Polygon or MultiPolygon as rings of LonLat.
public struct GeoJSONPolygonish: Codable, Hashable, Sendable {
    public var polygons: [[[LonLat]]]  // polygons -> rings -> points

    enum CodingKeys: String, CodingKey { case type, coordinates }

    public init(polygons: [[[LonLat]]]) { self.polygons = polygons }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "Polygon":
            polygons = [try c.decode([[LonLat]].self, forKey: .coordinates)]
        case "MultiPolygon":
            polygons = try c.decode([[[LonLat]]].self, forKey: .coordinates)
        default:
            polygons = []
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("MultiPolygon", forKey: .type)
        try c.encode(polygons, forKey: .coordinates)
    }
}

public struct Trailhead: Codable, Hashable, Sendable {
    public var name: String?
    public var coord: LonLat
}

public struct TileStats: Codable, Hashable, Sendable {
    public var baseAvgBytes: [String: Double]?
    public var contourAvgBytes: [String: Double]?
    public var terrainAvgBytes: [String: Double]?

    enum CodingKeys: String, CodingKey {
        case baseAvgBytes = "base_avg_bytes", contourAvgBytes = "contour_avg_bytes", terrainAvgBytes = "terrain_avg_bytes"
    }
}

public struct RegionInfo: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var bbox: [Double]
    public var state: String? = nil
}

public struct RegionBundle: Codable, Sendable {
    public var schema: Int
    public var region: RegionInfo
    public var builtAt: String
    public var trails: [Trail]
    public var parks: [Park]
    public var trailheads: [Trailhead]
    public var tiles: TileStats?
    /// Ids of merged duplicate listings, mapped to the trail kept, so saved items still open.
    public var aliases: [String: String]? = nil
    /// Every trail and short link path cut at its junctions, for drawing and extending routes.
    public var network: TrailNetwork? = nil
    /// Named peaks, viewpoints, springs, waterfalls, arches and trailheads.
    public var places: [Place]? = nil
    /// OpenStreetMap hiking route relations, each as mapped (newer data only).
    public var routes: [OsmRoute]? = nil
    /// Forest Service fee, pass and permit notes at sites near our trails' starts (newer data only).
    public var fees: [FeeSite]? = nil
    /// Tribal land and land closed to the public, from PAD-US (newer data only).
    public var landAreas: [LandArea]? = nil

    enum CodingKeys: String, CodingKey {
        case schema, region, trails, parks, trailheads, tiles, aliases, network, places, routes, fees
        case builtAt = "built_at", landAreas = "land_areas"
    }

    /// Decodes and fills each trail's and park's state from the region.
    public static func decode(_ data: Data) throws -> RegionBundle {
        var b = try JSONDecoder().decode(RegionBundle.self, from: data)
        if let st = b.region.state, !st.isEmpty {
            for i in b.trails.indices where b.trails[i].state == nil { b.trails[i].state = st }
            for i in b.parks.indices where b.parks[i].state == nil { b.parks[i].state = st }
        }
        for i in b.trails.indices where b.trails[i].display.isEmpty { b.trails[i].display = [b.trails[i].coords] }
        // one pace everywhere, whatever the data was built with
        for i in b.trails.indices { b.trails[i].minutes = HikingPace.minutes(lengthM: b.trails[i].lengthM, gainM: b.trails[i].gainM) }
        return b
    }
}

/// The official line a trail was checked against in the data build (our line covers at least 70% of it).
public struct OfficialLine: Codable, Hashable, Sendable {
    public var source: String?
    public var trailNo: String?
    enum CodingKeys: String, CodingKey { case source = "official_source", trailNo = "trail_no" }
    public init(source: String?, trailNo: String? = nil) { self.source = source; self.trailNo = trailNo }
}


public struct LandInfo: Codable, Hashable, Sendable {
    public var manager: String?
    public var type: String?
    public var designation: String?
    public var unit: String?
    public var source: String?
    /// in no area of the public land data
    public var unknown: Bool?
    public init(manager: String?, designation: String?, unit: String?, unknown: Bool? = nil) {
        self.manager = manager; self.designation = designation; self.unit = unit; self.unknown = unknown; self.source = "USGS PAD-US 4.0"
    }
}

/// Tribal land (public access not given) or land PAD-US codes closed to the public, as rings (even-odd).
public struct LandArea: Codable, Hashable, Sendable {
    public var name: String
    /// "tribal" or "closed"
    public var kind: String
    public var access: String?
    public var source: String?
    public var rings: [[LonLat]]
    public init(name: String, kind: String, rings: [[LonLat]]) { self.name = name; self.kind = kind; self.rings = rings; self.source = "USGS PAD-US 4.0" }

    public func contains(_ p: LonLat) -> Bool {
        guard let outer = rings.first, !outer.isEmpty else { return false }
        var minX = outer[0].lon, maxX = minX, minY = outer[0].lat, maxY = minY
        for q in outer { minX = min(minX, q.lon); maxX = max(maxX, q.lon); minY = min(minY, q.lat); maxY = max(maxY, q.lat) }
        guard p.lon >= minX, p.lon <= maxX, p.lat >= minY, p.lat <= maxY else { return false }
        var inside = false
        for r in rings where r.count > 2 {
            var j = r.count - 1
            for i in 0..<r.count {
                let a = r[i], b = r[j]
                if (a.lat > p.lat) != (b.lat > p.lat),
                   p.lon < (b.lon - a.lon) * (p.lat - a.lat) / (b.lat - a.lat) + a.lon { inside.toggle() }
                j = i
            }
        }
        return inside
    }
}

/// Where a line runs on tribal or closed land, by distance along it.
public enum LandCheck {
    public struct Crossing: Hashable, Sendable {
        public var area: LandArea
        public var fromM: Double
        public var toM: Double
    }
    public static func area(at p: LonLat, _ areas: [LandArea]) -> LandArea? { areas.first { $0.contains(p) } }

    public static func crossings(_ coords: [LonLat], _ areas: [LandArea]) -> [Crossing] {
        guard !areas.isEmpty, !coords.isEmpty else { return [] }
        var out: [Crossing] = [], along = 0.0, cur: (LandArea, Double)?
        for (i, p) in coords.enumerated() {
            if i > 0 { along += Geo.distance(coords[i - 1], p) }
            let a = area(at: p, areas)
            if let (ca, from) = cur, a?.name != ca.name {
                out.append(Crossing(area: ca, fromM: from, toM: along)); cur = nil
            }
            if let a, cur == nil { cur = (a, along) }
        }
        if let (ca, from) = cur { out.append(Crossing(area: ca, fromM: from, toM: along)) }
        return out
    }

    /// Plain words for the card and Navigate.
    public static func words(_ c: Crossing, total: Double) -> String {
        let part = c.fromM < 1 && c.toM >= total - 1 ? "The whole route" :
            c.toM >= total - 1 ? "From \(Units.miles(c.fromM)) to the end" : "\(Units.miles(c.fromM)) to \(Units.miles(c.toM))"
        return c.area.kind == "closed"
            ? "\(part) is in \(c.area.name), closed to the public (\(c.area.source ?? "USGS PAD-US"))."
            : "\(part) is on \(c.area.name), tribal land. A tribal permit or permission may be needed, and some areas are closed to non-members."
    }
}

public struct ParkEntry: Codable, Hashable, Sendable {
    public var park: String
    public var parkId: String
    public var at: LonLat
    public var along: Double
    enum CodingKeys: String, CodingKey { case park, at, along, parkId = "park_id" }
    public init(park: String, parkId: String, at: LonLat, along: Double) { self.park = park; self.parkId = parkId; self.at = at; self.along = along }
}

/// A Forest Service recreation site's fee, pass and permit notes, with the date the data build read them.
public struct FeeSite: Codable, Hashable, Sendable {
    public var at: LonLat
    public var site: String
    public var kind: String?
    public var source: String
    public var read: String
    /// true: a fee is charged; false: the Forest Service lists none; nil: not said
    public var fee: Bool?
    public var feeType: String?
    public var feeText: String?
    public var passes: String?
    public var permit: String?
    public var season: String?
    enum CodingKeys: String, CodingKey {
        case at, site, kind, source, read, fee, passes, permit, season
        case feeType = "fee_type", feeText = "fee_text"
    }
    public init(at: LonLat, site: String, source: String = "USDA Forest Service recreation sites", read: String, fee: Bool?) {
        self.at = at; self.site = site; self.source = source; self.read = read; self.fee = fee
    }
}

/// What to check before going: official notes only, each with its source and date; no data never means free.
public enum BeforeYouGo {
    public struct Line: Hashable, Sendable {
        public var title: String
        public var detail: String
        public var link: String?
    }

    public static func lines(_ t: Trail, fees: [FeeSite], parks: [Park], land: [LandArea] = []) -> [Line] {
        var out: [Line] = []
        for c in LandCheck.crossings(t.coords, land) {
            out.append(Line(title: c.area.kind == "closed" ? "Closed land: \(c.area.name)" : "Tribal land: \(c.area.name)",
                            detail: LandCheck.words(c, total: t.lengthM) + " From \(c.area.source ?? "USGS PAD-US").", link: nil))
        }
        let starts = [t.start] + (t.parking.map { [$0.coord] } ?? [])
        let site = fees.filter { f in starts.contains { Geo.distance($0, f.at) <= 400 } }
            .min { a, b in starts.map { Geo.distance($0, a.at) }.min()! < starts.map { Geo.distance($0, b.at) }.min()! }
        if let f = site {
            let src = "\(f.source), read \(f.read)."
            switch f.fee {
            case true?:
                out.append(Line(title: "Fee at \(f.site)" + (f.feeType.map { ": \($0)" } ?? ""),
                                detail: [f.feeText, src].compactMap { $0 }.joined(separator: " "), link: nil))
            case false?:
                out.append(Line(title: "The Forest Service lists no fee at \(f.site)", detail: src, link: nil))
            case nil: break
            }
            if let p = f.passes { out.append(Line(title: "Passes accepted", detail: p + " " + src, link: nil)) }
            if let p = f.permit { out.append(Line(title: "Permit", detail: p + " " + src, link: nil)) }
            if let s = f.season { out.append(Line(title: "Open season", detail: s + " " + src, link: nil)) }
        }
        for e in t.entries ?? [] {
            out.append(Line(title: "Enters \(e.park) at \(Units.miles(e.along))",
                            detail: "Check for a pass or permit here.", link: parks.first { $0.id == e.parkId }.flatMap(link)))
        }
        if let l = t.land {
            if l.unknown == true || (l.manager ?? "").lowercased() == "unknown" {
                out.append(Line(title: "Land manager not in the public land data", detail: "Check signs before you go.", link: nil))
            } else if let m = l.manager {
                let what = [l.designation].compactMap { $0 }.filter { !$0.isEmpty }.joined()
                out.append(Line(title: l.unit.map { "On \($0)" } ?? "Managed by \(m)",
                                detail: "Managed by \(m)" + (what.isEmpty ? "" : ", \(what)") + ". From \(l.source ?? "USGS PAD-US").", link: nil))
                let low = m.lowercased()
                if low.contains("national park service") {
                    out.append(Line(title: "National Park Service land", detail: "Drones aren't allowed in national parks, with few exceptions.",
                                    link: parks.first { $0.id == t.parkId }.flatMap(link)))
                }
                if (t.state ?? "") == "AZ", low.contains("state land") || low.contains("department of land") || low.contains("trust") {
                    out.append(Line(title: "Arizona State Trust Land",
                                    detail: "The Arizona State Land Department asks for a recreation permit to hike here, except on the Arizona Trail and the Maricopa Trail themselves.",
                                    link: nil))
                }
            }
        }
        let entryIds = Set((t.entries ?? []).map(\.parkId))
        let inParks = parks.filter { $0.id == t.parkId || entryIds.contains($0.id) }
        for p in inParks where t.land == nil {
            let who = "\(p.manager ?? "") \(p.designation) \(p.name)".lowercased()
            if who.contains("national park service") || p.designation == "National Park" || who.contains("national park") && !who.contains("state") {
                out.append(Line(title: "National Park Service land",
                                detail: "Drones aren't allowed in national parks, with few exceptions.", link: link(p)))
            }
            if who.contains("state trust") {
                out.append(Line(title: "Arizona State Trust Land",
                                detail: "The Arizona State Land Department asks for a recreation permit to hike here, except on the Arizona Trail and the Maricopa Trail themselves.",
                                link: nil))
            }
        }
        if site == nil && (t.entries ?? []).isEmpty {
            out.append(Line(title: "No fee or permit information here", detail: "Check before you go.",
                            link: parks.first { $0.id == t.parkId }.flatMap(link)))
        }
        return out
    }

    static func link(_ p: Park) -> String? { p.website.hasPrefix("http") ? p.website : nil }
}
