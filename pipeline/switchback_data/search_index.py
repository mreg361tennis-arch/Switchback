"""Trail name index for search across a whole region (a US state or a country), from an OpenStreetMap extract.

One entry per trail: the pieces of a trail with one name that touch or lie within 1 km of each other make one entry;
the same name farther apart stays separate (told apart by park and town). Hiking only: the trail ways the data build
keeps (osm._usable_trail), minus tracks open to vehicles, plus named hiking and foot route relations.
Each entry: name, a point on the trail near its middle, its box, its length, the park it is in, the nearest town.
Usage: python -m switchback_data.search_index extract.osm.pbf "Region name" out.json
"""
import json, math, re, sys
from collections import defaultdict

import osmium
from shapely.geometry import Point
from shapely import wkb as swkb
from shapely.strtree import STRtree

from .osm import _usable_trail, open_to_vehicles, ROUTE_KINDS, PARK_TAGS, other_names, landmark_kind

JOIN_M = 1000.0
NEAR_TRAIL_DEG = 0.003      # a place counts when a trail way (named or not) passes within about 300 m
PLACE_KINDS = {"peak": "Peak", "arch": "Arch", "waterfall": "Waterfall", "rock": "Rock", "saddle": "Saddle",
               "viewpoint": "Viewpoint", "cave": "Cave", "pool": "Lake", "spring": "Spring", "attraction": "Sight",
               "canyon": "Canyon"}


def place_kind(t):
    """Named places people hike to: canyons and valleys, peaks, viewpoints, waterfalls, arches, rocks, lakes."""
    if not t.get("name"):
        return None
    if t.get("natural") in ("gorge", "valley", "canyon") or t.get("geological") == "canyon":
        return "canyon"
    k = landmark_kind(t)
    return k if k in PLACE_KINDS else None
PLACES = {"city": 3, "town": 2, "village": 1, "hamlet": 0}


def norm(name: str) -> str:
    s = name.lower().replace("&", " and ").replace("'", "").replace("\u2019", "")
    return " ".join(re.sub(r"[^a-z0-9]+", " ", s).split())


def seg_m(a, b):
    k = 111_320 * math.cos(math.radians(a[1]))
    return math.hypot((b[0] - a[0]) * k, (b[1] - a[1]) * 110_540)


class Routes(osmium.SimpleHandler):
    def __init__(self):
        super().__init__(); self.member = defaultdict(list); self.names = []

    def relation(self, r):
        t = r.tags
        if t.get("type") != "route" or t.get("route") not in ROUTE_KINDS or not t.get("name"):
            return
        i = len(self.names); self.names.append(t.get("name"))
        for m in r.members:
            if m.type == "w": self.member[m.ref].append(i)


class Main(osmium.SimpleHandler):
    def __init__(self, routes):
        super().__init__(); self.routes = routes; self.pieces = []; self.route_lines = defaultdict(list)
        self.places = []; self.parks = []; self.wkb = osmium.geom.WKBFactory()
        self.sights = []; self.trail_cells = set()

    def sight(self, t, pt):
        k = place_kind(t)
        if k: self.sights.append((t.get("name"), other_names(t), pt, k))

    def node(self, n):
        p = n.tags.get("place")
        if p in PLACES and n.tags.get("name"):
            self.places.append((n.location.lon, n.location.lat, n.tags.get("name"), PLACES[p]))
        if n.tags.get("name") and not p:
            self.sight({k: v for k, v in n.tags}, (n.location.lon, n.location.lat))

    def way(self, w):
        t = {k: v for k, v in w.tags}
        rels = self.routes.member.get(w.id, [])
        try:
            pts = [(n.lon, n.lat) for n in w.nodes]
        except osmium.InvalidLocationError:
            return
        if len(pts) < 2: return
        for i in rels: self.route_lines[i].append(pts)
        if t.get("name") and not t.get("highway"):
            self.sight(t, pts[len(pts) // 2])                 # a canyon's or lake's line or outline: a point on it
        if t.get("highway") and _usable_trail(t) and not open_to_vehicles(t, bool(rels)):
            for (x0, y0), (x1, y1) in zip(pts, pts[1:]):     # along each segment, a point every half cell
                n = max(1, int(max(abs(x1 - x0), abs(y1 - y0)) / (NEAR_TRAIL_DEG / 2)))
                for i in range(n + 1):
                    x, y = x0 + (x1 - x0) * i / n, y0 + (y1 - y0) * i / n
                    self.trail_cells.add((math.floor(x / NEAR_TRAIL_DEG), math.floor(y / NEAR_TRAIL_DEG)))
        name = t.get("name")
        if not name or not re.search(r"[A-Za-z]{3}", name): return
        if not _usable_trail(t) or open_to_vehicles(t, bool(rels)): return
        self.pieces.append((name, other_names(t), pts))

    def area(self, a):
        t = a.tags
        if t.get("name") and not a.from_way() and place_kind({k: v for k, v in t}):
            try:
                g = swkb.loads(self.wkb.create_multipolygon(a), hex=True)
                rp = g.representative_point(); self.sight({k: v for k, v in t}, (rp.x, rp.y))
            except Exception:
                pass
        if not t.get("name") or not any(t.get(k) == v for k, v in PARK_TAGS): return
        try:
            g = swkb.loads(self.wkb.create_multipolygon(a), hex=True)
        except Exception:
            return
        if g.is_valid and g.area > 0: self.parks.append((g, t.get("name")))


def groups(pieces):
    """pieces: (name, alts, pts, kind). Same normalized name and within JOIN_M of each other: one entry."""
    by = defaultdict(list)
    for p in pieces: by[norm(p[0])].append(p)
    out = []
    pad = JOIN_M / 111_000
    for key, ps in by.items():
        if not key: continue
        boxes = [(min(x for x, _ in p[2]), min(y for _, y in p[2]), max(x for x, _ in p[2]), max(y for _, y in p[2])) for p in ps]
        parent = list(range(len(ps)))
        def find(i):
            while parent[i] != i: parent[i] = parent[parent[i]]; i = parent[i]
            return i
        cell = defaultdict(list)
        for i, b in enumerate(boxes):
            for cx in range(int((b[0] - pad) / 0.05), int((b[2] + pad) / 0.05) + 1):
                for cy in range(int((b[1] - pad) / 0.05), int((b[3] + pad) / 0.05) + 1):
                    for j in cell[(cx, cy)]:
                        c = boxes[j]
                        if b[0] - pad <= c[2] and c[0] - pad <= b[2] and b[1] - pad <= c[3] and c[1] - pad <= b[3]:
                            parent[find(i)] = find(j)
                    cell[(cx, cy)].append(i)
        g = defaultdict(list)
        for i in range(len(ps)): g[find(i)].append(i)
        for idx in g.values():
            names = defaultdict(float); alts = set(); kind = "trail"; L = 0.0; allpts = []
            for i in idx:
                n, al, pts, k = ps[i]
                l = sum(seg_m(a, b) for a, b in zip(pts, pts[1:]))
                names[n] += l + 1; alts.update(al); L += l; allpts.extend(pts)
                if k == "route": kind = "route"
                elif k.startswith("place:"): kind = k
            bx = (min(boxes[i][0] for i in idx), min(boxes[i][1] for i in idx), max(boxes[i][2] for i in idx), max(boxes[i][3] for i in idx))
            cx, cy = (bx[0] + bx[2]) / 2, (bx[1] + bx[3]) / 2
            mid = min(allpts, key=lambda q: (q[0] - cx) ** 2 + (q[1] - cy) ** 2)
            out.append(dict(name=max(names, key=names.get), alt=sorted(a for a in alts if norm(a) != key)[:3], at=mid, box=bx,
                            len=L, kind=kind))
    return out


def run(pbf, region, out_path):
    r = Routes(); r.apply_file(pbf)
    m = Main(r); m.apply_file(pbf, locations=True, idx="flex_mem")
    pieces = [(n, al, pts, "trail") for n, al, pts in m.pieces]
    near = lambda p: any((math.floor(p[0] / NEAR_TRAIL_DEG) + dx, math.floor(p[1] / NEAR_TRAIL_DEG) + dy) in m.trail_cells
                         for dx in (-1, 0, 1) for dy in (-1, 0, 1))
    kept = [(n, al, [pt], "place:" + PLACE_KINDS[k]) for n, al, pt, k in m.sights if near(pt)]
    print(f"{region}: {len(m.sights)} named places, {len(kept)} with a trail within about 300 m")
    for i, lines in m.route_lines.items():
        for pts in lines: pieces.append((r.names[i], [], pts, "route"))
    entries = groups(pieces) + groups(kept)
    # a route and its own named ways: one entry (the route's), when they share the name and place
    tree = STRtree([g for g, _ in m.parks]) if m.parks else None
    grid = defaultdict(list)
    for p in m.places: grid[(int(p[0] / 0.2), int(p[1] / 0.2))].append(p)
    for e in entries:
        x, y = e["at"]; e["park"] = ""; e["town"] = ""
        if tree is not None:
            hit = [m.parks[i] for i in tree.query(Point(x, y), predicate="within")] if False else \
                  [m.parks[i] for i in tree.query(Point(x, y)) if m.parks[i][0].contains(Point(x, y))]
            if hit: e["park"] = min(hit, key=lambda h: h[0].area)[1]
        best = None
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for p in grid[(int(x / 0.2) + dx, int(y / 0.2) + dy)]:
                    d = seg_m((x, y), p[:2]) / (1 + 0.5 * p[3])   # a city a little farther beats a hamlet
                    if best is None or d < best[0]: best = (d, p[2])
        if best: e["town"] = best[1]
        e["region"] = region
    json.dump(entries, open(out_path, "w"), separators=(",", ":"))
    print(f"{region}: {len(m.pieces)} named trail ways, {len(r.names)} routes, {len(m.parks)} parks, {len(m.places)} places -> {len(entries)} entries")


if __name__ == "__main__":
    run(sys.argv[1], sys.argv[2], sys.argv[3])
