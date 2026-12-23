"""Read trails, trailheads, parking and parks from an OSM extract (pyosmium)."""
from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

import osmium
import shapely.wkb

from .geo import Coord

PLACE_KINDS = {"city", "town", "village", "hamlet", "suburb", "locality"}
TRAIL_HIGHWAYS = {"path", "footway", "track", "bridleway", "steps", "cycleway"}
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
    landmarks: List[Tuple[Coord, Optional[str], str]] = field(default_factory=list)  # (coord, name, kind)
    public_parking: List[Tuple[Coord, Optional[str]]] = field(default_factory=list)  # (coord, name)


def landmark_kind(t) -> Optional[str]:
    """Kind of trail landmark for an OSM tag set, or None. Peaks only count when named."""
    if t.get("tourism") == "viewpoint":
        return "viewpoint"
    nat = t.get("natural")
    if nat == "peak" and t.get("name"):
        return "peak"
    if nat == "spring":
        return "spring"
    if nat == "arch" or t.get("geological") == "arch":
        return "arch"
    if t.get("waterway") == "waterfall" or nat == "waterfall":
        return "waterfall"
    return None


def public_parking(t) -> bool:
    return t.get("amenity") == "parking" and t.get("access", "yes") in ("yes", "public", "permissive", "")


def open_to_vehicles(tags, in_hiking_route: bool = False) -> bool:
    """A track or road people can drive: forest roads and 4x4 roads are highway=track in OpenStreetMap.
    Closed roads (motor vehicles no/private), ways marked for walking, and ways that are part of a
    hiking route stay as trails."""
    hw = tags.get("highway")
    if hw != "track":
        return False
    if in_hiking_route:
        return False
    if tags.get("foot") == "designated":
        return False
    for k in ("motor_vehicle", "motorcar", "vehicle", "access"):
        if tags.get(k) in ("no", "private", "agricultural", "forestry"):
            return False
    name = (tags.get("name") or "").lower()
    if " trail" in name or name.startswith("trail") or "trailhead" in name:
        return False
    return True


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


class _Relations(osmium.SimpleHandler):
    """Pass 1: hiking route relations -> member way ids."""

    def __init__(self):
        super().__init__()
        self.way_routes: Dict[int, List[str]] = defaultdict(list)

    def relation(self, r):
        t = r.tags
        if t.get("type") == "route" and t.get("route") in ("hiking", "foot") and t.get("name"):
            name = t.get("name")
            for m in r.members:
                if m.type == "w":
                    self.way_routes[m.ref].append(name)


class _Main(osmium.SimpleHandler):
    def __init__(self, way_routes):
        super().__init__()
        self.way_routes = way_routes
        self.data = OsmData()
        self.wkb = osmium.geom.WKBFactory()

    def node(self, n):
        t = n.tags
        if t.get("highway") == "trailhead":
            self.data.trailheads.append(((n.location.lon, n.location.lat), t.get("name")))
        elif t.get("amenity") == "parking":
            self.data.parking.append((n.location.lon, n.location.lat))
            if public_parking(t):
                self.data.public_parking.append(((n.location.lon, n.location.lat), t.get("name")))
        kind = landmark_kind(t)
        if kind:
            self.data.landmarks.append(((n.location.lon, n.location.lat), t.get("name"), kind))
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
        if not t.get("name") and not routes and t.get("access") not in ("private", "no") and t.get("foot") not in ("private", "no") \
                and (_usable_trail(t) or (t.get("highway") == "service" and t.get("service") == "parking_aisle")):
            self.data.connectors.append(coords)
        if t.get("name") and _usable_trail(t) and open_to_vehicles(t, bool(routes)):
            # a road you can drive is not listed as a hike; a short one can still join trails together
            self.data.vehicle_tracks += 1
            if sum(_seg_m(a, b) for a, b in zip(coords, coords[1:])) < 400:
                self.data.connectors.append(coords)
            return
        if _usable_trail(t) or (routes and t.get("highway")):
            name = t.get("name")
            if name and _usable_trail(t):
                self.data.named_ways[name].append(coords)
            for rn in routes:
                self.data.route_ways[rn].append(coords)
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
            "geom": geom,
            "osm_id": a.orig_id(),
            "osm_type": "way" if a.from_way() else "relation",
        })


def read_osm(path: str) -> OsmData:
    rel = _Relations()
    rel.apply_file(path)
    main = _Main(rel.way_routes)
    main.apply_file(path, locations=True, idx="flex_mem")
    return main.data
