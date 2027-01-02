"""Probe: named OpenStreetMap lines the trail list would keep that are roads, sidewalks or off-road vehicle routes.
Prints tags and how much of each line runs beside a road. Reads the Geofabrik extracts; writes only to the log."""
import os, re, sys, math, collections, urllib.request
import osmium
from shapely.geometry import LineString, Point
from shapely.strtree import STRtree

sys.path.insert(0, "pipeline")
from switchback_data import osm as O

EXTRACTS = [("arizona", "https://download.geofabrik.de/north-america/us/arizona-latest.osm.pbf", (-115.0, 31.0, -109.0, 37.0), 34.0),
            ("missouri", "https://download.geofabrik.de/north-america/us/missouri-latest.osm.pbf", (-92.0, 36.0, -90.0, 39.0), 37.5)]
ROAD_HW = {"motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "living_street", "service",
           "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link"}
ROADWORD = re.compile(r"\b(road|rd|street|st|avenue|ave|drive|dr|boulevard|blvd|lane|ln|parkway|pkwy|highway|hwy|court|ct|"
                      r"place|pl|circle|cir|terrace|way)\.?$", re.I)


class Rels(osmium.SimpleHandler):
    def __init__(self):
        super().__init__(); self.hike = set(); self.ohv = collections.defaultdict(set)
    def relation(self, r):
        if r.tags.get("type") != "route": return
        k = r.tags.get("route")
        ids = {m.ref for m in r.members if m.type == "w"}
        if k in ("hiking", "foot"): self.hike |= ids
        elif k in ("ohv", "atv", "motorcycle", "4wd", "snowmobile"):
            for i in ids: self.ohv[i].add(k)


class Ways(osmium.SimpleHandler):
    def __init__(self, bbox, lat0, rels):
        super().__init__(); self.bbox = bbox; self.kx = 111_320 * math.cos(math.radians(lat0)); self.rels = rels
        self.roads = []; self.cands = []
    def way(self, w):
        hw = w.tags.get("highway")
        if not hw: return
        try: pts = [(n.lon, n.lat) for n in w.nodes]
        except osmium.InvalidLocationError: return
        if len(pts) < 2: return
        x0, y0, x1, y1 = self.bbox
        if not any(x0 <= p[0] <= x1 and y0 <= p[1] <= y1 for p in pts): return
        xy = [(p[0] * self.kx, p[1] * 110_540) for p in pts]
        if hw in ROAD_HW and w.tags.get("service") not in ("parking_aisle", "driveway") and w.tags.get("access") not in ("private", "no"):
            self.roads.append(LineString(xy))
        t = {k: v for k, v in w.tags}
        if t.get("name") and O._usable_trail(t):
            self.cands.append((w.id, t, LineString(xy)))


def beside(line, tree, roads):
    n = max(2, int(line.length // 20) + 1)
    near = [roads[i] for i in tree.query(line.buffer(15))]
    if not near: return 0.0
    hit = 0
    for k in range(n):
        p = line.interpolate(k / (n - 1), normalized=True)
        if any(r.distance(p) <= 15 for r in near): hit += 1
    return hit / n


KEYS = ("highway", "footway", "access", "foot", "motor_vehicle", "motorcar", "vehicle", "motorcycle", "atv", "ohv", "4wd_only",
        "surface", "tracktype", "service", "sidewalk", "informal", "bicycle")
for name, url, bbox, lat0 in EXTRACTS:
    f = f"/tmp/{name}.osm.pbf"
    if not os.path.exists(f): urllib.request.urlretrieve(url, f)
    rels = Rels(); rels.apply_file(f)
    ws = Ways(bbox, lat0, rels); ws.apply_file(f, locations=True, idx="flex_mem")
    tree = STRtree(ws.roads)
    rows = []
    for wid, t, g in ws.cands:
        inhike = wid in rels.hike
        kept = not O.open_to_vehicles(t, inhike)
        if not kept: continue
        fr = beside(g, tree, ws.roads)
        rows.append((wid, t.get("name"), round(g.length), round(fr, 2), inhike, ",".join(sorted(rels.ohv.get(wid, ()))),
                     ";".join(f"{k}={t[k]}" for k in KEYS if k in t)))
    # by name: a trail is many ways; sum lengths
    byname = collections.defaultdict(lambda: [0, 0.0, set(), set(), set()])
    for wid, nm, L, fr, ih, ohv, tags in rows:
        b = byname[nm]; b[0] += L; b[1] += fr * L; b[2].add(tags.split(";")[0]); b[3].add(ih)
        if ohv: b[4].add(ohv)
    print(f"=== {name}: {len(rows)} kept named trail ways, {len(byname)} names")
    print("--- ROAD-NAMED (name ends in a road word)")
    for nm, (L, frL, hws, ih, ohv) in sorted(byname.items()):
        if ROADWORD.search(nm.strip()):
            tags = collections.Counter(r[6] for r in rows if r[1] == nm).most_common(2)
            print(f"RN\t{nm}\t{L}\tbeside={frL / max(L, 1):.2f}\thike={any(ih)}\tohv={','.join(ohv)}\t{tags}")
    print("--- BESIDE A ROAD (>=60% within 15 m), not road-named")
    for nm, (L, frL, hws, ih, ohv) in sorted(byname.items()):
        if not ROADWORD.search(nm.strip()) and frL / max(L, 1) >= 0.6 and L >= 100:
            tags = collections.Counter(r[6] for r in rows if r[1] == nm).most_common(1)
            print(f"BR\t{nm}\t{L}\tbeside={frL / max(L, 1):.2f}\thike={any(ih)}\t{tags}")
    print("--- IN AN OFF-ROAD VEHICLE ROUTE")
    for nm, (L, frL, hws, ih, ohv) in sorted(byname.items()):
        if ohv: print(f"OHV\t{nm}\t{L}\thike={any(ih)}\t{','.join(ohv)}")
    os.remove(f)
