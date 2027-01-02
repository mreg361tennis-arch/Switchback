"""Read trails, trailheads, parking and parks from an OSM extract (pyosmium)."""
from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

import re

import osmium
import shapely.wkb

from .geo import Coord

PLACE_KINDS = {"city", "town", "village", "hamlet", "suburb", "locality"}
TRAIL_HIGHWAYS = {"path", "footway", "track", "bridleway", "steps", "cycleway"}
ROADS_FOR_SCENERY = {"motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential",
                     "living_street", "motorway_link", "trunk_link", "primary_link", "secondary_link"}
STREETS = {"residential", "unclassified", "living_street", "service", "tertiary"}   # walkable links, never listed
PARK_TAGS = {
    ("boundary", "national_park"),
    ("boundary", "protected_area"),
    ("leisure", "nature_reserve"),
    ("leisure", "park"),
}


@dataclass
class OsmData:
    named_ways: Dict[str, List[List[Coord]]] = field(default_factory=lambda: defaultdict(list))
    route_ways: Dict[str, List[List[Coord]]] = field(default_factory=lambda: defaultdict(list))
    trailheads: List[Tuple[Coord, Optional[str]]] = field(default_factory=list)
    parking: List[Coord] = field(default_factory=list)
    parks: List[dict] = field(default_factory=list)  # {name, kind, geom(shapely), osm_id, protect_class}
    places: List[Tuple[Coord, str, str]] = field(default_factory=list)  # (coord, name, kind)
    # unnamed paths and parking-lot lanes: not listed as trails, but they join trails into a network
    connectors: List[List[Coord]] = field(default_factory=list)
    vehicle_tracks: int = 0   # named tracks open to vehicles, left out of the trail list
    # every road and track open to vehicles (named or not): an official "trail" that runs on one is a road
    vehicle_ways: List[List[Coord]] = field(default_factory=list)
    borderline_tracks: set = field(default_factory=set)
    road_lines: list = field(default_factory=list)            # (name, why): road-named lines not listed as trails
    roadside_candidates: list = field(default_factory=list)   # (name, coords): named paths, checked against the roads
    road_named_kept: list = field(default_factory=list)       # (name, tags, metres): road-named lines kept as trails, for the log
    not_names: list = field(default_factory=list)             # names that don't name a trail, read as unnamed
    roadside: list = field(default_factory=list)              # (name, metres): paths beside a road, not listed   # tracks kept only because the name says trail
    landmarks: List[Tuple[Coord, Optional[str], str]] = field(default_factory=list)  # (coord, name, kind)
    # named places hikes turn around at that aren't sights on a trail (a campground, a mesa): for search and for
    # matching a page's name ("Plateau Point via Havasupai Gardens"); never shown as trail landmarks
    named_areas: List[Tuple[Coord, str, str]] = field(default_factory=list)  # (coord, name, kind)
    public_parking: List[Tuple[Coord, Optional[str]]] = field(default_factory=list)  # (coord, name)
    # every named point, path or area with a nature, tourism or history tag: written to the ci-data branch
    # so landmark gaps can be checked without downloading the extract
    debug_named: List[list] = field(default_factory=list)
    # every street and road, for the scenic score's "near streets" part (never listed or routed on)
    streets: List[List[Coord]] = field(default_factory=list)
    # longer streets and drivable tracks open to walkers: cut into short road links where a trailhead has no
    # path to its trail (never listed, never routed on beyond the cut)
    long_roads: List[List[Coord]] = field(default_factory=list)
    # "good to know" tags of each named trail's ways (surface, dog, wheelchair, fee), with each way's length
    way_info: Dict[str, List[Tuple[dict, float]]] = field(default_factory=lambda: defaultdict(list))
    # toilets, drinking water and fee/pass tags at trailheads and car parks: (coord, kind, value)
    facilities: List[Tuple[Coord, str, str]] = field(default_factory=list)
    # every year-round creek and river (named or not), bridges and fords: a suggested route avoids crossing
    # water where no bridge is mapped, and says so when it has to
    waterways: List[Tuple[str, List[Coord]]] = field(default_factory=list)
    bridges: List[List[Coord]] = field(default_factory=list)
    fords: List[Coord] = field(default_factory=list)
    # named creeks and rivers, for "Along Oak Creek"
    streams: List[Tuple[str, List[Coord]]] = field(default_factory=list)
    # each hiking route relation as its own record, its ways in member order (nested routes flattened):
    # {id, name, ref, aka, from, to, via, roundtrip, network, osmc, lines}
    route_relations: List[dict] = field(default_factory=list)
    # other names of a trail's ways (alt_name, loc_name, old_name, official_name, ref), by the way's name
    way_aka: Dict[str, set] = field(default_factory=lambda: defaultdict(set))


WATER_KINDS = {"pond", "pool", "lake", "reservoir", "basin", "lagoon", "stream_pool", "rock_pool", "tinaja"}
HISTORIC_KINDS = {"archaeological_site", "ruins", "monument", "memorial", "rock_art", "petroglyph", "building", "cabin", "mine", "yes"}


def landmark_kind(t) -> Optional[str]:
    """Kind of trail landmark for an OSM tag set, or None. Peaks, rocks, water and ruins only count when named."""
    name = t.get("name")
    if t.get("tourism") == "viewpoint":
        return "viewpoint"
    nat = t.get("natural")
    if nat in ("peak", "volcano") and name:
        return "peak"
    if nat == "spring":
        return "spring"
    if nat == "arch" or t.get("geological") == "arch":
        return "arch"
    if t.get("waterway") == "waterfall" or nat == "waterfall":
        return "waterfall"
    if nat == "cave_entrance" or (name and t.get("geological") == "cave"):
        return "cave"
    if nat == "sinkhole" and name:
        return "sinkhole"
    if name and (nat == "water" or t.get("water") in WATER_KINDS) and \
            t.get("water") not in ("wastewater", "canal", "ditch", "river") and t.get("landuse") != "reservoir" and \
            re.search(r"\b(pools?|tinajas?|potholes?|lake|pond)\b", name, re.I) and not re.search(r"\btanks?\b", name, re.I):
        return "pool"   # named pools and lakes; stock tanks ("Sugarloaf Tank Number One") are not sights
    if name and (nat in ("rock", "stone", "cliff", "saddle", "ridge", "rock_formation") or
                 t.get("geological") in ("outcrop", "hoodoo", "volcanic_vent")):
        return "rock" if nat != "saddle" else "saddle"
    if name and (t.get("historic") in HISTORIC_KINDS or t.get("historic") == "archaeological_site"):
        return "historic"
    if name and t.get("tourism") == "attraction" and not t.get("highway") and not t.get("amenity") and not t.get("shop"):
        return "attraction"
    return None


def area_kind(t) -> Optional[str]:
    """Named campgrounds, huts and mesas: places a hike goes to that aren't trail landmarks."""
    if not t.get("name"):
        return None
    if t.get("tourism") in ("camp_site", "wilderness_hut", "alpine_hut") or t.get("amenity") == "shelter" and t.get("shelter_type") == "basic_hut":
        return "camp"
    # a named rest stop on a trail ("Mile-and-a-Half Resthouse"): a shelter, or water or toilets with a name of
    # their own; bus shelters left out
    if t.get("amenity") == "shelter" and t.get("shelter_type") not in ("public_transport", "parking"):
        return "rest"
    if t.get("amenity") in ("drinking_water", "toilets") and re.search(r"rest ?house|resthouse|station|shelter", t.get("name", ""), re.I):
        return "rest"
    if t.get("natural") in ("plateau", "mesa", "butte", "bench"):
        return "plateau"
    return None


DEBUG_KEYS = ("natural", "tourism", "historic", "geological", "water", "waterway", "leisure", "highway", "place",
              "man_made", "landuse", "ele", "access", "foot")


def _debug_tags(t) -> dict:
    return {k: t.get(k) for k in DEBUG_KEYS if t.get(k)}


def public_parking(t) -> bool:
    return t.get("amenity") == "parking" and t.get("access", "yes") in ("yes", "public", "permissive", "")


# a name that says the line is a motor route ("Jeep" is left out: an old jeep trail is as often a hiking trail now,
# Jan 1 2027: Old Jeep Trail in the McDowell Sonoran Preserve, closed to motor vehicles; the tags decide there)
_MOTOR_NAME = re.compile(r"\b(ohv|atv|utv|4x4|4wd|motori[sz]ed|motorcycles?|snowmobiles?)\b", re.I)
_CLOSED = ("no", "private", "agricultural", "forestry")
# a name whose last word says road or street ("Honeymoon Trail Road", "Aries Court"): the name of a road, even with "Trail"
# earlier in it (Jan 2 2027)
ROAD_NAME = re.compile(r"\b(road|rd|street|st|avenue|ave|drive|dr|boulevard|blvd|lane|ln|parkway|pkwy|highway|hwy|court|ct|"
                       r"place|pl|circle|cir|terrace|way)\.?\s*$", re.I)
_OPEN = ("yes", "designated", "permissive", "destination")


# a road named by its number ("Forest Road 783", "County Road 274", "FR 783", "FS 606", "CR 274"): ROAD_NAME only reads the
# last word, so these slipped past it (Jan 2 2027, rest of Missouri); the tags still decide, as for other road names
# a street named in Spanish or French ("Calle 16 de Septiembre", "Avenida Obregón", "Rue du Lac"): its first word says
# street, so ROAD_NAME's last word misses it (Jan 2 2027: a Nogales street in an Arizona border square)
STREET_FIRST = re.compile(r"^\s*(calle|avenida|av\.|calzada|carretera|callej[oó]n|privada|cerrada|bulevar|rue)\b", re.I)
NUMBERED_ROAD = re.compile(r"\b(road|rd|route|rte|highway|hwy)\s*#?\s*\d+[a-z]?\s*$"
                           r"|^\s*(fr|fs|fsr|nfsr|nf|cr|sr|co\.?\s*rd)\s*[-#]?\s*\d+[a-z]?\s*$", re.I)
# a name that is only a code ("606", "606A", "147C", "10 & 11"): not listed (her rule: number-only lines stay out);
# "101 Trail" and "152 Trail" are names and stay
CODE_ONLY = re.compile(r"^\s*#?\d+[a-z]?(\s*(?:&|and|/|,|\+|-)\s*#?\d+[a-z]?)*\s*$", re.I)
# a name that says what kind of line it is rather than which trail ("Unnamed Trail", "Connector", "Spur",
# "Parking Access", "Area Access Trail"): not a hike; "White Connector 1" and "Bluff Spur" name real trails and stay
GENERIC_NAME = re.compile(r"^\s*(unnamed(\s+(trail|path|road))?|(informal\s+)?connector(\s+trail)?|spur(\s+trail)?"
                          r"|parking(\s+lot)?\s+access(\s+trail)?|(area\s+)?access(\s+trail|\s+path)?|trail|path|footpath)\s*$", re.I)


def _tagdict(t) -> dict:
    if isinstance(t, dict):
        return dict(t)
    return {tg.k: tg.v for tg in t}


def not_a_name(name: str) -> bool:
    """A name that doesn't name a trail: listed as no hike, but the line still joins trails together."""
    return bool(name) and bool(CODE_ONLY.match(name) or GENERIC_NAME.match(name))


_PATHWORD = re.compile(r"\b(path|trail|greenway|cycleway|bikeway|walkway|footpath|cycle path|bike path)\b", re.I)


def road_named(tags) -> bool:
    name = (tags.get("name") or "").strip()
    m = ROAD_NAME.search(name) or NUMBERED_ROAD.search(name) or STREET_FIRST.search(name)
    if not m:
        return False
    # a line mapped as a path whose name says path, trail or cycleway is not named for a road because it ends like one
    # ("lago cycle path-two way"); "Arizona Trail Road" and "Old Path Road" still are: the road word follows "Trail"/"Path"
    if tags.get("highway") in ("path", "footway", "cycleway", "bridleway", "steps"):
        head = name[:m.start()].strip()
        if _PATHWORD.search(head) and not re.search(r"\b(trail|path)\W*$", head, re.I):
            return False
    return True


def motor_allowed(tags) -> bool:
    """Tags that let motor vehicles on: a car, or an OHV, ATV or motorcycle, allowed or built for."""
    return any(tags.get(k) in _OPEN for k in ("motor_vehicle", "motorcar", "vehicle", "ohv", "atv", "motorcycle", "4wd_only")) \
        or tags.get("4wd_only") == "recommended"


def road_line(tags, in_hiking_route: bool, length_m: float) -> Optional[str]:
    """A named path or track whose name says road, listed as a trail only when its tags keep motor vehicles off it and it
    is more than a short link between streets. Returns why it isn't a trail, or None. The name alone never decides:
    it takes the name and the tags, or the name and the length."""
    if not road_named(tags):
        return None
    closed = any(tags.get(k) in _CLOSED for k in ("motor_vehicle", "motorcar", "vehicle", "access"))
    if motor_allowed(tags) and not closed:
        return "road open to vehicles"
    if tags.get("highway") == "track" and not closed:
        # a road-named track: a hiking route may walk it, but it is listed under the route's name, not as a trail
        return "road walk on a hiking route" if in_hiking_route else "road (a track with a road's name)"
    if tags.get("highway") != "track" and not in_hiking_route and length_m < 400 and not closed:
        return "short link between streets"
    return None


def open_to_vehicles(tags, in_hiking_route: bool = False) -> bool:
    """A track people can drive: forest roads, jeep and 4x4 roads are highway=track in OpenStreetMap.
    Kept as trails: tracks that are part of a hiking route or marked for walking, and tracks closed
    to motor vehicles. Left out: tracks the tags open to motor vehicles or mark as 4x4, whatever the
    name. A track with no tags either way counts as a road unless its name says trail (borderline)."""
    if in_hiking_route or tags.get("foot") == "designated":
        return False
    # a path or track named as a motor route (OHV, ATV, motorcycle), or built for such vehicles by its tags
    # (designated), is not a hike. Motorcycles merely allowed (motorcycle=yes) on a shared single-track don't make it
    # one: many Forest Service hiking trails are tagged so (Jan 1 2027 test: Hoot Owl, Military and Telegraph Line
    # trails went that way)
    if _MOTOR_NAME.search(tags.get("name") or "") \
            or any(tags.get(k) == "designated" for k in ("motorcycle", "atv", "ohv", "snowmobile")):
        return True
    # otherwise tags that close a line to motor vehicles keep it, whatever else its name says ("Old Jeep Trail")
    if any(tags.get(k) in _CLOSED for k in ("motor_vehicle", "motorcar", "vehicle")):
        return False
    if tags.get("highway") != "track":
        return False
    if tags.get("access") in _CLOSED:
        return False
    name = (tags.get("name") or "").lower()
    if any(tags.get(k) in ("yes", "designated", "permissive", "destination") for k in ("motor_vehicle", "motorcar", "4wd_only")) \
            or tags.get("4wd_only") == "recommended" or "vehicle" in name:
        return True
    # an untagged track counts as a trail only when its name ends as one ("Honeymoon Trail Road" is a road)
    return road_named(tags) or not (" trail" in name or name.startswith("trail"))


def borderline_track(tags, in_hiking_route: bool = False) -> bool:
    """Tracks kept only because the name says trail, with nothing in the tags either way."""
    return tags.get("highway") == "track" and not open_to_vehicles(tags, in_hiking_route) and not in_hiking_route \
        and tags.get("foot") != "designated" \
        and not any(tags.get(k) in ("no", "private", "agricultural", "forestry") for k in ("motor_vehicle", "motorcar", "vehicle", "access"))


def _usable_trail(tags) -> bool:
    hw = tags.get("highway")
    if hw not in TRAIL_HIGHWAYS:
        return False
    if tags.get("access") in ("private", "no") or tags.get("foot") in ("private", "no"):
        return False
    if tags.get("footway") in ("sidewalk", "crossing", "access_aisle"):
        return False
    if hw == "cycleway" and tags.get("foot") not in ("yes", "designated"):
        return False
    if tags.get("informal") == "yes" and not tags.get("name"):
        return False
    return True


def _seg_m(a, b) -> float:
    import math
    k = 111_320 * math.cos(math.radians(a[1]))
    return math.hypot((b[0] - a[0]) * k, (b[1] - a[1]) * 110_540)


ROUTE_KINDS = ("hiking", "foot")
OTHER_NAME_KEYS = ("alt_name", "loc_name", "old_name", "official_name", "short_name")


def other_names(t) -> List[str]:
    """alt_name and the like, split on ';'."""
    out = []
    for k in OTHER_NAME_KEYS:
        for v in (t.get(k) or "").split(";"):
            v = v.strip()
            if len(v) >= 3 and v not in out:
                out.append(v)
    return out


class _Relations(osmium.SimpleHandler):
    """Pass 1: hiking route relations (and the superroutes holding them), kept whole."""

    def __init__(self):
        super().__init__()
        self.rels: Dict[int, dict] = {}

    def relation(self, r):
        t = r.tags
        kind = t.get("type")
        if kind not in ("route", "superroute", "route_master"):
            return
        if t.get("route") not in ROUTE_KINDS and t.get("route_master") not in ROUTE_KINDS:
            return
        self.rels[r.id] = {
            "id": r.id, "type": kind, "name": t.get("name") or "", "ref": t.get("ref") or "",
            "aka": other_names(t), "from": t.get("from") or "", "to": t.get("to") or "", "via": t.get("via") or "",
            "roundtrip": t.get("roundtrip") or "", "network": t.get("network") or "", "osmc": t.get("osmc:symbol") or "",
            "members": [(m.type, m.ref, m.role or "") for m in r.members],
        }

    def flatten(self) -> Dict[int, List[int]]:
        """Each named route's ways in member order, nested routes opened in place (a loop stops recursion)."""
        out: Dict[int, List[int]] = {}

        def ways(rid, seen):
            res = []
            for typ, ref, role in self.rels[rid]["members"]:
                if typ == "w" and role not in ("alternative", "excursion", "approach", "connection", "platform"):
                    res.append(ref)
                elif typ == "r" and ref in self.rels and ref not in seen \
                        and (self.rels[rid]["type"] != "route" or self.rels[ref]["type"] == "route"):
                    # a stage can't hold the whole superroute it belongs to
                    res += ways(ref, seen | {ref})
            return res
        for rid in self.rels:
            out[rid] = ways(rid, {rid})
        return out

    @property
    def way_routes(self) -> Dict[int, List[str]]:
        wr: Dict[int, List[str]] = defaultdict(list)
        for rid, ws in self.flatten().items():
            name = self.rels[rid]["name"]
            if name and self.rels[rid]["type"] == "route":
                for w in ws:
                    wr[w].append(name)
        return wr


class _Main(osmium.SimpleHandler):
    def __init__(self, way_routes, wanted=None):
        super().__init__()
        self.way_routes = way_routes
        self.wanted = wanted or set()          # ways some route relation holds: keep their lines
        self.way_lines: Dict[int, List[Coord]] = {}
        self.way_names: Dict[int, str] = {}
        self.data = OsmData()
        self.wkb = osmium.geom.WKBFactory()

    def _facilities(self, c, t):
        if t.get("amenity") == "toilets":
            self.data.facilities.append((c, "toilets", "yes"))
        if t.get("amenity") == "drinking_water" or t.get("drinking_water") == "yes":
            self.data.facilities.append((c, "water", "yes"))
        if (t.get("highway") == "trailhead" or t.get("amenity") == "parking") and t.get("fee"):
            self.data.facilities.append((c, "fee", t.get("fee")))
        if t.get("highway") == "trailhead" and t.get("toilets") in ("yes", "no"):
            self.data.facilities.append((c, "toilets", t.get("toilets")))

    def node(self, n):
        t = n.tags
        self._facilities((n.location.lon, n.location.lat), t)
        if t.get("ford") in ("yes", "stepping_stones"):
            self.data.fords.append((n.location.lon, n.location.lat))
        if t.get("highway") == "trailhead":
            self.data.trailheads.append(((n.location.lon, n.location.lat), t.get("name")))
        elif t.get("amenity") == "parking":
            self.data.parking.append((n.location.lon, n.location.lat))
            if public_parking(t):
                self.data.public_parking.append(((n.location.lon, n.location.lat), t.get("name")))
        kind = landmark_kind(t)
        if kind:
            self.data.landmarks.append(((n.location.lon, n.location.lat), t.get("name"), kind))
        elif area_kind(t):
            self.data.named_areas.append(((n.location.lon, n.location.lat), t.get("name"), area_kind(t)))
        if t.get("name") and any(t.get(k) for k in DEBUG_KEYS[:8]):
            self.data.debug_named.append(["n", t.get("name"), round(n.location.lon, 6), round(n.location.lat, 6), _debug_tags(t), kind])
        if t.get("place") in PLACE_KINDS and t.get("name"):
            self.data.places.append(((n.location.lon, n.location.lat), t.get("name"), t.get("place")))

    def way(self, w):
        t = w.tags
        try:
            coords = [(nd.lon, nd.lat) for nd in w.nodes]
        except osmium.InvalidLocationError:
            return
        if len(coords) < 2:
            return
        routes = self.way_routes.get(w.id, [])
        if t.get("name") and not_a_name(t.get("name")) and (_usable_trail(t) or t.get("highway") in STREETS):
            # read as unnamed: it joins trails together but is never listed as a hike
            self.data.not_names.append(t.get("name"))
            t = _tagdict(t)
            t.pop("name", None)
        if w.id in self.wanted:
            self.way_lines[w.id] = coords
            if t.get("name"):
                self.way_names[w.id] = t.get("name")
        if t.get("highway") in ROADS_FOR_SCENERY:
            self.data.streets.append(coords[::2] + ([coords[-1]] if len(coords) % 2 == 0 else []))
        if (t.get("highway") in ROADS_FOR_SCENERY | STREETS and t.get("service") not in ("parking_aisle", "driveway")
                and t.get("motor_vehicle") not in ("no", "private") and t.get("access") not in ("no", "private")) \
                or (t.get("highway") == "track" and (any(t.get(k) in ("yes", "designated", "permissive", "destination")
                                                         for k in ("motor_vehicle", "motorcar", "vehicle", "4wd_only"))
                                                     or t.get("4wd_only") == "recommended")):
            # tracks count only where the tags open them to vehicles: an untagged old road can be a trail
            self.data.vehicle_ways.append(coords)
        if t.get("waterway") in ("river", "stream") and t.get("name") and t.get("intermittent") != "yes":
            self.data.streams.append((t.get("name"), coords))
        if t.get("waterway") in ("river", "stream") and t.get("intermittent") != "yes" and t.get("seasonal") != "yes":
            self.data.waterways.append((t.get("name") or "", coords[::2] + ([coords[-1]] if len(coords) % 2 == 0 else [])))
        if t.get("bridge") not in (None, "no") or t.get("man_made") == "bridge":
            self.data.bridges.append(coords)
        if t.get("ford") in ("yes", "stepping_stones"):
            self.data.fords.extend(coords)
        if t.get("name") and (any(t.get(k) for k in DEBUG_KEYS[:8]) or t.get("highway") in TRAIL_HIGHWAYS):
            xs, ys = zip(*coords)
            self.data.debug_named.append(["w", t.get("name"), round(sum(xs) / len(xs), 6), round(sum(ys) / len(ys), 6),
                                          _debug_tags(t), landmark_kind(t),
                                          [[round(coords[0][0], 6), round(coords[0][1], 6)], [round(coords[-1][0], 6), round(coords[-1][1], 6)]]])
        if area_kind(t) and not landmark_kind(t):
            xs, ys = zip(*coords)
            self.data.named_areas.append(((sum(xs) / len(xs), sum(ys) / len(ys)), t.get("name"), area_kind(t)))
        if coords[0] != coords[-1] and landmark_kind(t) in ("cave", "rock", "saddle", "historic", "attraction"):
            # a named feature drawn as an open line: pin it at its middle
            mid = coords[len(coords) // 2]
            self.data.landmarks.append((mid, t.get("name"), landmark_kind(t)))
        if not t.get("name") and not routes and t.get("access") not in ("private", "no") and t.get("foot") not in ("private", "no") \
                and (_usable_trail(t) or (t.get("highway") == "service" and t.get("service") == "parking_aisle")):
            self.data.connectors.append(coords)
        if t.get("highway") in STREETS | {"track"} and t.get("access") not in ("private", "no") and t.get("foot") not in ("private", "no") \
                and t.get("service") not in ("driveway", "drive-through", "parking_aisle") \
                and sum(_seg_m(a, b) for a, b in zip(coords, coords[1:])) >= 600:
            self.data.long_roads.append(coords)
        if t.get("highway") in STREETS and t.get("access") not in ("private", "no") and t.get("foot") not in ("private", "no") \
                and t.get("service") not in ("driveway", "drive-through", "parking_aisle") \
                and sum(_seg_m(a, b) for a, b in zip(coords, coords[1:])) < 600:
            # a short quiet street can join two trailheads (Jordan Trail to the Soldier Pass lot); never listed
            self.data.connectors.append(coords)
            return
        if t.get("name") and _usable_trail(t) and sum(_seg_m(a, b) for a, b in zip(coords, coords[1:])) < 150:
            # a short named piece can be left out when its trail is assembled (the 40 m of Adobe Jack Trail
            # joining the Jordan Trail to the Soldier Pass lot); as a link it still joins trails together
            self.data.connectors.append(coords)
        if t.get("name") and _usable_trail(t) and open_to_vehicles(t, bool(routes)):
            # a road you can drive is not listed as a hike; a short one can still join trails together
            self.data.vehicle_tracks += 1
            if sum(_seg_m(a, b) for a, b in zip(coords, coords[1:])) < 400:
                self.data.connectors.append(coords)
            return
        if t.get("name") and _usable_trail(t):
            why = road_line(t, bool(routes), sum(_seg_m(a, b) for a, b in zip(coords, coords[1:])))
            if why:
                # not listed as a trail; it can still join trails together, and a hiking route keeps its line
                self.data.road_lines.append((t.get("name"), why))
                self.data.connectors.append(coords)
                if not routes:
                    return
                t = _tagdict(t); t.pop("name", None)
            elif road_named(t):
                self.data.road_named_kept.append((t.get("name"), {k: t.get(k) for k in ("highway", "motor_vehicle", "access", "foot", "surface")
                                                                  if t.get(k)}, round(sum(_seg_m(a, b) for a, b in zip(coords, coords[1:])))))
        if t.get("name") and _usable_trail(t) and borderline_track(t, bool(routes)):
            self.data.borderline_tracks.add(t.get("name"))
        if _usable_trail(t) or (routes and t.get("highway")):
            name = t.get("name")
            if name and _usable_trail(t):
                # a stretch two trails share is often named for both ("Dogwood Trail / White Connector 1"):
                # it belongs to each, so neither trail comes out in pieces
                parts = [p for p in re.split(r"\s*(?:\s/\s|;)\s*", name) if len(p) >= 3]
                ref = (t.get("ref") or "").strip()
                alts = other_names(t) + ([f"{name} {ref}"] if ref and ref.lower() not in name.lower() else [])
                keys = parts if len(parts) > 1 else [name]
                if t.get("highway") != "track" and not routes:
                    # checked once the roads are read: a path that runs beside a road is a sidewalk or roadside path
                    self.data.roadside_candidates.append((keys, coords))
                for n in keys:
                    self.data.named_ways[n].append(coords)
                    self.data.way_aka[n].update(alts)
                    info = {k: t[k] for k in ("surface", "dog", "wheelchair", "fee") if t.get(k)}
                    self.data.way_info[n].append((info, sum(_seg_m(a, b) for a, b in zip(coords, coords[1:]))))
            for rn in routes:
                self.data.route_ways[rn].append(coords)
        if coords[0] == coords[-1] and (t.get("amenity") in ("parking", "toilets", "drinking_water") or t.get("highway") == "trailhead"):
            xs, ys = zip(*coords)
            self._facilities((sum(xs) / len(xs), sum(ys) / len(ys)), t)
        if t.get("amenity") == "parking" and coords[0] == coords[-1]:
            xs, ys = zip(*coords)
            self.data.parking.append((sum(xs) / len(xs), sum(ys) / len(ys)))
            if public_parking(t):
                self.data.public_parking.append(((sum(xs) / len(xs), sum(ys) / len(ys)), t.get("name")))
        if t.get("highway") == "trailhead":
            self.data.trailheads.append((coords[0], t.get("name")))

    def area(self, a):
        t = a.tags
        name = t.get("name")
        if not name:
            return
        lk = landmark_kind(t)
        if lk and lk not in ("viewpoint", "spring", "waterfall"):
            # pools, caves, sinkholes, rock formations and ruins are often drawn as areas
            try:
                g = shapely.wkb.loads(self.wkb.create_multipolygon(a), hex=True)
                rp = g.representative_point()
                if g.area < 0.0004:   # about 4 km2: a pool or a ruin, not a lake or a mesa top
                    self.data.landmarks.append(((rp.x, rp.y), name, lk))
            except Exception:
                pass
        kind = None
        for k, v in PARK_TAGS:
            if t.get(k) == v:
                kind = v
                break
        if not kind:
            return
        try:
            geom = shapely.wkb.loads(self.wkb.create_multipolygon(a), hex=True)
        except Exception:
            return
        self.data.parks.append({
            "name": name,
            "kind": kind,
            "protect_class": t.get("protect_class"),
            "designation": t.get("protection_title") or t.get("designation") or "",
            "website": t.get("website") or "",
            "wikidata": t.get("wikidata") or "",
            "operator": t.get("operator") or "",
            "geom": geom,
            "osm_id": a.orig_id(),
            "osm_type": "way" if a.from_way() else "relation",
        })


def read_osm(path: str) -> OsmData:
    rel = _Relations()
    rel.apply_file(path)
    flat = rel.flatten()
    main = _Main(rel.way_routes, {w for ws in flat.values() for w in ws})
    main.apply_file(path, locations=True, idx="flex_mem")
    main.data.route_relations = relation_records(rel.rels, flat, main.way_lines, main.way_names)
    drop_roadside(main.data)
    return main.data


ROADSIDE_M = 15.0      # a path this close to a road's centre line runs beside it
ROADSIDE_SHARE = 0.8   # for this much of its length: a sidewalk or roadside path, not a hike


def beside_share(coords: List[Coord], tree, roads) -> float:
    from shapely.geometry import LineString
    import math
    lat0 = coords[0][1]; kx = 111_320 * math.cos(math.radians(lat0)); ky = 110_540.0
    tol = ROADSIDE_M / ky
    line = LineString(coords)
    near = [roads[i] for i in tree.query(line.buffer(tol * 2))]
    if not near:
        return 0.0
    L = sum(_seg_m(a, b) for a, b in zip(coords, coords[1:]))
    n = max(2, int(L // 20) + 1)
    hit = 0
    for k in range(n):
        p = line.interpolate(k / (n - 1), normalized=True)
        # distances in metres: scale the degree offsets
        for r in near:
            q = r.interpolate(r.project(p))
            if math.hypot((q.x - p.x) * kx, (q.y - p.y) * ky) <= ROADSIDE_M:
                hit += 1
                break
    return hit / n


def drop_roadside(d: "OsmData") -> None:
    """A sidewalk is not listed as a trail: a path named as a street or a sidewalk that runs beside a road for most of its
    length. It still joins trails together. Neither the name nor the place decides alone (Jan 2 2027)."""
    if not d.roadside_candidates or not d.vehicle_ways:
        return
    from shapely.geometry import LineString
    from shapely.strtree import STRtree
    roads = [LineString(c) for c in d.vehicle_ways if len(c) >= 2]
    tree = STRtree(roads)
    for keys, coords in d.roadside_candidates:
        # only a sidewalk goes: a path named as a street or as a sidewalk. A named greenway, shared path, bridle path or
        # a trail's bypass beside a road is still a walking path and stays (Jan 2 2027)
        if not any(road_named({"name": k, "highway": "path"}) or re.search(r"\bsidewalks?\b", k, re.I) for k in keys):
            continue
        if beside_share(coords, tree, roads) < ROADSIDE_SHARE:
            continue
        for name in keys:
            ways = d.named_ways.get(name, [])
            for i, c in enumerate(ways):
                if c is coords:
                    ways.pop(i)
                    if i < len(d.way_info.get(name, [])):
                        d.way_info[name].pop(i)
                    break
            if name in d.named_ways and not ways:
                d.named_ways.pop(name, None)
        d.connectors.append(coords)
        d.roadside.append((" / ".join(keys), round(sum(_seg_m(a, b) for a, b in zip(coords, coords[1:])))))


def relation_records(rels: Dict[int, dict], flat: Dict[int, List[int]], lines: Dict[int, List[Coord]],
                     way_names: Optional[Dict[int, str]] = None) -> List[dict]:
    """Named or numbered hiking routes with their ways' lines; a superroute keeps its own name over its stages."""
    out = []
    for rid, r in rels.items():
        if not (r["name"] or r["ref"]) or r["type"] == "route_master":
            continue
        ls = [lines[w] for w in flat.get(rid, []) if w in lines]
        if not ls:
            continue
        rec = {k: r[k] for k in ("id", "name", "ref", "aka", "from", "to", "via", "roundtrip", "network", "osmc")}
        rec["superroute"] = r["type"] == "superroute"
        rec["lines"] = ls
        names = []
        for w in flat.get(rid, []):
            n = (way_names or {}).get(w)
            if n and n not in names:
                names.append(n)
        rec["members"] = names
        out.append(rec)
    return out
