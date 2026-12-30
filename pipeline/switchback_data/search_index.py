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

from .osm import _usable_trail, open_to_vehicles, ROUTE_KINDS, PARK_TAGS, other_names

JOIN_M = 1000.0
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

    def node(self, n):
        p = n.tags.get("place")
        if p in PLACES and n.tags.get("name"):
            self.places.append((n.location.lon, n.location.lat, n.tags.get("name"), PLACES[p]))

    def way(self, w):
        t = {k: v for k, v in w.tags}
        rels = self.routes.member.get(w.id, [])
        try:
            pts = [(n.lon, n.lat) for n in w.nodes]
        except osmium.InvalidLocationError:
            return
        if len(pts) < 2: return
        for i in rels: self.route_lines[i].append(pts)
        name = t.get("name")
        if not name or not re.search(r"[A-Za-z]{3}", name): return
        if not _usable_trail(t) or open_to_vehicles(t, bool(rels)): return
        self.pieces.append((name, other_names(t), pts))

    def area(self, a):
        t = a.tags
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
    for i, lines in m.route_lines.items():
        for pts in lines: pieces.append((r.names[i], [], pts, "route"))
    entries = groups(pieces)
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
