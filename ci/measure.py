import sys, math, hashlib, collections
from common import *
from shapely.geometry import LineString, Point, MultiLineString
from shapely.ops import unary_union
from shapely.strtree import STRtree
A = "https://services1.arcgis.com/"
S = {
 "AZ": dict(lines=[(A + "UpxtrwRYNaXVpkGe/arcgis/rest/services/AZSPTrails/FeatureServer/3", "TrailName", "1=1")], pts=[],
   areas={"South Mountain": (-112.15, 33.30, -111.98, 33.37), "Camelback-Piestewa": (-112.05, 33.50, -111.94, 33.58), "Sabino": (-110.85, 32.29, -110.72, 32.38)}),
 "MO": dict(lines=[("https://gis.dnr.mo.gov/host/rest/services/sphs_trails/SPHS_trails/MapServer/0", "TRAIL_NAME", "1=1"), ("https://gisblue.mdc.mo.gov/arcgis/rest/services/Infrastructure/Trails/MapServer/0", "Trail_Name", "1=1")], pts=[],
   areas={"West St. Louis County": (-90.75, 38.52, -90.50, 38.68), "St. Francois Mts": (-90.95, 37.50, -90.62, 37.70)}),
 "UT": dict(lines=[(A + "99lidPhWCzftIe9K/arcgis/rest/services/TrailsAndPathways/FeatureServer/0", "PrimaryName", "Status='EXISTING' AND Class NOT IN ('Sidewalk','Link','Grade Separated Crossing')")], pts=[(A + "99lidPhWCzftIe9K/arcgis/rest/services/UtahTrailheads/FeatureServer/0", "PrimaryName")],
   areas={"Park City": (-111.62, 40.58, -111.45, 40.72), "Moab": (-109.72, 38.48, -109.48, 38.66)}),
 "CT": dict(lines=[(A + "FjPcSmEFuDYlIdKC/arcgis/rest/services/DEEP_Trails_Set/FeatureServer/3", "TRAILNAME", "TRAILSTAT='Constructed'")], pts=[(A + "FjPcSmEFuDYlIdKC/arcgis/rest/services/DEEP_Trails_Set/FeatureServer/2", "MAPLABEL"), (A + "FjPcSmEFuDYlIdKC/arcgis/rest/services/DEEP_Trails_Set/FeatureServer/1", "SITENAME")],
   areas={"Sleeping Giant": (-72.95, 41.40, -72.80, 41.52), "Peoples-Barkhamsted": (-73.05, 41.88, -72.90, 42.0)}),
}
USGS = "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer/37"
STOP = set("trail trails the tr path loop route a of and to".split())
def norm(s): return " ".join(re.sub(r"[^a-z0-9 ]", " ", (s or "").lower().replace("'", "")).split())
def core(s): return frozenset(w for w in norm(s).split() if w not in STOP)
def feats(u, f, w, b):
    out, off = [], 0
    while True:
        j = jget(u + "/query", {"where": w, "geometry": ",".join(map(str, b)), "geometryType": "esriGeometryEnvelope", "inSR": 4326, "outSR": 4326, "spatialRel": "esriSpatialRelIntersects", "outFields": f, "returnGeometry": "true", "resultOffset": off, "resultRecordCount": 1000}, 90, True)
        fs = j.get("features", []); out += fs; off += len(fs)
        if not fs or not j.get("exceededTransferLimit"): return out
def osm(b):
    q = f"[out:json][timeout:60][bbox:{b[1]},{b[0]},{b[3]},{b[2]}];(way[highway];);out tags geom;relation[route~'^(hiking|foot|mtb|bicycle|horse)$'][name];out tags;nwr[name][~'^(natural|tourism|historic|waterway|highway|information|leisure|man_made|amenity|mountain_pass|water)$'~'.'];out tags center;"
    for k in range(3):
        try: return json.loads(get("https://overpass-api.de/api/interpreter", {"data": q}, 100, True))["elements"]
        except Exception as e: err = e; time.sleep(12)
    raise err
def run(st, nm, b):
    c = S[st]; kx = 111320 * math.cos(math.radians((b[1] + b[3]) / 2)); P = lambda x, y: ((x - b[0]) * kx, (y - b[1]) * 110900)
    names, roads, paths, pts = [], [], [], []
    for e in osm(b):
        t = e.get("tags", {})
        nn = [t[k] for k in ("name", "alt_name", "ref", "official_name", "loc_name") if t.get(k)]
        if e["type"] == "relation" and "center" not in e: names += [(core(n), None) for n in nn]; continue
        if "geometry" in e and t.get("highway"):
            g = LineString([P(p["lon"], p["lat"]) for p in e["geometry"]]) if len(e["geometry"]) > 1 else None
            if not g: continue
            (paths if t["highway"] in ("path", "footway", "track", "bridleway", "cycleway", "steps", "pedestrian") else roads).append(g); names += [(core(n), g) for n in nn]
        elif nn:
            q = e.get("center") or e
            if "lat" in q: p = Point(P(q["lon"], q["lat"])); pts.append((core(nn[0]), p)); names += [(core(n), p) for n in nn]
    def lines(fs, f):
        for x in fs:
            for r in (x.get("geometry") or {}).get("paths", []):
                if len(r) > 1: yield x["attributes"].get(f), LineString([P(*p[:2]) for p in r])
    ug = list(lines(feats(USGS, "name,sourceoriginator", "1=1", b), "name"))
    sg = [y for u, f, w in c["lines"] for y in lines(feats(u, f, w, b), f)]
    mi = lambda g: g.length / 1609.344
    res = {}
    for tag, base, nmz in (("vs OSM", paths + roads, names), ("vs OSM+USGS", paths + roads + [g for _, g in ug], names + [(core(n), g) for n, g in ug if n])):
        T = STRtree(base); buf = lambda g: unary_union([base[i].buffer(30, 4) for i in T.query(g.buffer(30))]); NG = [(n, g) for n, g in nmz if g is not None]; NT = STRtree([g for _, g in NG]); rel = [n for n, g in nmz if g is None]
        newmi = 0; by = collections.defaultdict(lambda: [0, 0, []]); ends = []
        for n, g in sg:
            d = g.difference(buf(g)); parts = [p for p in getattr(d, "geoms", [d]) if p.length > 160]; k = sum(p.length for p in parts); newmi += k
            ends += parts
            if core(n): r = by[norm(n)]; r[0] += g.length; r[1] += k; r[2].append(g)
        nn_new, nn_name, hs = 0, 0, []
        for n, (L, k, gs) in by.items():
            if L < 160 or re.search(r"unnamed|unknown|connector|^\d+$", n): continue
            cn = core(n); near = [NG[i][0] for g in gs for i in NT.query(g.buffer(400))] + rel
            if any(x and (x <= cn or cn <= x) for x in near): continue
            hs.append(n)
            if k > .5 * L: nn_new += 1
            else: nn_name += 1
        # links: new pieces joining two path networks that are not joined now
        net = [g for g in base if not any(g is r for r in ())]; par = list(range(len(net)))
        def fd(i):
            while par[i] != i: par[i] = par[par[i]]; i = par[i]
            return i
        for i, g in enumerate(net):
            for p in (g.coords[0], g.coords[-1]):
                for j in T.query(Point(p).buffer(12)):
                    if net[j].distance(Point(p)) < 12: par[fd(i)] = fd(j)
        links = 0
        for p in ends:
            e = [{fd(j) for j in T.query(Point(q).buffer(45)) if net[j].distance(Point(q)) < 45} for q in (p.coords[0], p.coords[-1])]
            if e[0] and e[1] and not (e[0] & e[1]): links += 1; par[fd(min(e[0]))] = fd(min(e[1]))
        res[tag] = (newmi / 1609.344, nn_new, nn_name, links, hs)
    PT = STRtree([p for _, p in pts]) if pts else None; dt = dn = 0
    for u, f in c["pts"]:
        for x in feats(u, f, "1=1", b):
            n = core(x["attributes"].get(f)); g = x.get("geometry")
            if not n or not g or n <= frozenset("scenic view bridge geologic outcrop picnic area bench sign parking trailhead overlook informational".split()): continue
            dt += 1; p = Point(P(g["x"], g["y"]))
            if not any(pts[i][0] and (pts[i][0] <= n or n <= pts[i][0]) for i in PT.query(p.buffer(500))): dn += 1
    print(f"\n{st} {nm}: state {sum(mi(g) for _, g in sg):.0f} mi, {len({norm(n) for n, _ in sg if core(n)})} names | OSM paths {sum(mi(g) for g in paths):.0f} mi | USGS {sum(mi(g) for _, g in ug):.0f} mi | state places {dt}, new {dn}")
    for t, (m, a, d, l, hs) in res.items(): print(f"   {t}: {m:.1f} mi not mapped; new named trails {a} on new ground + {d} naming a line already there; joins {l}")
    hs = res["vs OSM+USGS"][4]
    if st in ("AZ", "MO"): print("   h:", " ".join(hashlib.sha1(x.encode()).hexdigest()[:8] for x in hs))
    if st in ("UT", "CT"): print("   e.g.", "; ".join(sorted(hs)[:14]))
for st in sys.argv[1:]:
    for nm, b in S[st]["areas"].items():
        try: run(st, nm, b)
        except Exception as e: print(f"\n{st} {nm} FAILED {type(e).__name__} {str(e)[:200]}")
        sys.stdout.flush()
