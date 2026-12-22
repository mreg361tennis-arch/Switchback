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
    public init(along: Double, turn: Double, names: String) { self.along = along; self.turn = turn; self.names = names }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        along = try c.decode(Double.self)
        turn = try c.decode(Double.self)
        names = try c.decode(String.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(along); try c.encode(turn); try c.encode(names)
    }
}

/// A landmark along the route: [along_m, kind, name, lon, lat]. Kinds: viewpoint, peak, spring, waterfall, arch.
public struct Landmark: Codable, Hashable, Sendable, Identifiable {
    public var along: Double
    public var kind: String
    public var name: String
    public var coord: LonLat
    public var id: String { "\(kind)-\(Int(along))" }
    public init(along: Double, kind: String, name: String, coord: LonLat) {
        self.along = along; self.kind = kind; self.name = name; self.coord = coord
    }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        along = try c.decode(Double.self)
        kind = try c.decode(String.self)
        name = try c.decode(String.self)
        coord = LonLat(try c.decode(Double.self), try c.decode(Double.self))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(along); try c.encode(kind); try c.encode(name); try c.encode(coord.lon); try c.encode(coord.lat)
    }
    /// "Viewpoint", or the name when it has one.
    public var title: String { name.isEmpty ? kind.capitalized : name }
    public var symbol: String {
        switch kind {
        case "viewpoint": return "binoculars.fill"
        case "peak": return "mountain.2.fill"
        case "spring": return "drop.fill"
        case "waterfall": return "water.waves"
        case "arch": return "circle.bottomhalf.filled"
        default: return "mappin"
        }
    }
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
    public var landmarks: [Landmark]? = nil
    public var parking: TrailParking? = nil
    /// Set for trails that came from TrailSplits rather than our own data.
    public var external: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, subtitle, source, areas, locality, start, coords, display, profile, bbox, difficulty, minutes
        case parkId = "park_id", parkName = "park_name", routeKind = "route_kind"
        case lengthM = "length_m", oneWayM = "one_way_m", gainM = "gain_m", lossM = "loss_m"
        case routeType = "route_type", maxEleM = "max_ele_m", minEleM = "min_ele_m", startEleM = "start_ele_m"
        case downloadBytes = "download_bytes", junctions, landmarks, parking, external
    }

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

    enum CodingKeys: String, CodingKey {
        case id, name, designation, website, bbox, outline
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
}

public struct RegionBundle: Codable, Sendable {
    public var schema: Int
    public var region: RegionInfo
    public var builtAt: String
    public var trails: [Trail]
    public var parks: [Park]
    public var trailheads: [Trailhead]
    public var tiles: TileStats?

    enum CodingKeys: String, CodingKey {
        case schema, region, trails, parks, trailheads, tiles
        case builtAt = "built_at"
    }

    public static func decode(_ data: Data) throws -> RegionBundle {
        try JSONDecoder().decode(RegionBundle.self, from: data)
    }
}
