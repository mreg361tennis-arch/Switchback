"""Experiment (Jan 2 2027): a general rule for lake walks. For a title that says the walk follows a lake's shore, once
the place is trusted, follow the walkable OpenStreetMap paths along that lake's edge from the start, to AllTrails'
distance. Measured on lake walks whose own OSM line is known: the walk's name is hidden (its ways stay as unnamed
paths), the rule builds a route from the walk's start and distance alone, and the route is compared with the walk.
Also: what the app's live lookup returns for Lake Louise Lakeshore (Alberta). Writes only to the log."""
import os, re, sys, math, json, heapq, collections, urllib.request, urllib.parse
import osmium
from shapely.geometry import LineString, Point, Polygon, MultiPolygon
from shapely.ops import unary_union
from shapely.strtree import STRtree
from shapely import wkb as WKB

sys.path.insert(0, "pipeline")
from switchback_data import osm as O

STOP = {"trail", "trails", "tr", "loop", "the", "via", "to", "and", "of", "a", "trailhead", "th", "path", "hike", "route", "out",
        "back", "from", "at", "in", "on", "with", "connector", "spur"}
def tokens(s):
    w = re.split(r"[^a-z0-9]+", s.lower().replace("'", "").replace("\u2019", ""))
    return [x for x in dict.fromkeys(w) if x and x not in STOP]
LAKEWALK = re.compile(r"\b(lake ?shore|shoreline|lakeside|lake loop|lake trail|around the lake|lake walk|shore trail|shore path|"
                      r"loop around)\b|\blake\b.*\b(loop|trail|walk|path)\b|\b(loop|trail|walk|path)\b.*\blake\b", re.I)

# ---------- A. the app's live lookup for Lake Louise Lakeshore ----------
def overpass(q):
    d = urllib.parse.urlencode({"data": q}).encode()
    req = urllib.request.Request("https://overpass-api.de/api/interpreter", data=d, headers={"User-Agent": "switchback-ci-probe"})
    return json.load(urllib.request.urlopen(req, timeout=90))
def app_lookup(title, lat, lon):
    words = [w for w in tokens(title) if len(w) >= 4][:4]
    q = ('[out:json][timeout:25];way["highway"~"^(path|footway|track|bridleway|steps)$"]["name"~"%s",i](around:15000,%f,%f);out geom;'
         % ("|".join(words), lat, lon))
    try: els = overpass(q)["elements"]
    except Exception as e: print("A: overpass failed", e); return
    pt = set(tokens(title))
    print(f"A: {title}: query words {words}; {len(els)} ways named with them within 15 km")
    names = collections.Counter(e["tags"].get("name") for e in els)
    for n, c in names.most_common(25):
        q_ = set(tokens(n)); cov = len(q_ & pt) / max(1, len(q_))
        near = min(math.hypot((g["lon"] - lon) * 111320 * math.cos(math.radians(lat)), (g["lat"] - lat) * 110540)
                   for e in els if e["tags"].get("name") == n for g in e["geometry"])
        print(f"A:   {n!r} ways={c} covers={cov:.2f} {'KEPT' if cov >= 0.66 else 'dropped'} nearest={near:.0f} m")
    q2 = '[out:json][timeout:25];way["highway"~"^(path|footway|track|bridleway|steps)$"](around:1500,%f,%f);out tags;' % (lat, lon)
    try:
        els2 = overpass(q2)["elements"]
        print("A: all paths within 1.5 km:", collections.Counter((e["tags"].get("name") or "(no name)") for e in els2).most_common(20))
    except Exception as e: print("A: second query failed", e)
if os.environ.get("PART_A"): app_lookup("Lake Louise Lakeshore", 51.4165, -116.2143)

# ---------- B. the lake-walk rule, measured ----------
REGIONS = [("alberta", "https://download.geofabrik.de/north-america/canada/alberta-latest.osm.pbf", 52.0),
           ("colorado", "https://download.geofabrik.de/north-america/us/colorado-latest.osm.pbf", 39.0),
           ("washington", "https://download.geofabrik.de/north-america/us/washington-latest.osm.pbf", 47.3),
           ("minnesota", "https://download.geofabrik.de/north-america/us/minnesota-latest.osm.pbf", 46.0),
           ("missouri", "https://download.geofabrik.de/north-america/us/missouri-latest.osm.pbf", 38.0)]
WALK_HW = {"path", "footway", "track", "bridleway", "steps", "cycleway", "pedestrian"}


class H(osmium.SimpleHandler):
    def __init__(self, kx):
        super().__init__(); self.kx = kx; self.lakes = []; self.ways = []
        self.fab = osmium.geom.WKBFactory()
    def P(self, lon, lat): return (lon * self.kx, lat * 110_540)
    def area(self, a):
        t = a.tags
        if not (t.get("natural") == "water" and t.get("water") in (None, "lake", "reservoir", "pond") or t.get("landuse") == "reservoir"):
            return
        if not t.get("name"): return
        try: g = WKB.loads(self.fab.create_multipolygon(a), hex=True)
        except Exception: return
        from shapely import affinity
        g = affinity.scale(g, xfact=self.kx, yfact=110_540, origin=(0, 0))
        if 20_000 <= g.area <= 60_000_000: self.lakes.append((t.get("name"), g))
    def way(self, w):
        t = {k: v for k, v in w.tags}
        if t.get("highway") not in WALK_HW: return
        if t.get("access") in ("private", "no") or t.get("foot") in ("private", "no") or t.get("footway") == "sidewalk": return
        if t.get("highway") == "track" and O.open_to_vehicles(t): return
        try: pts = [self.P(n.lon, n.lat) for n in w.nodes]; ids = [n.ref for n in w.nodes]
        except osmium.InvalidLocationError: return
        if len(pts) >= 2: self.ways.append((w.id, t.get("name") or "", ids, pts))


def seglen(a, b): return math.hypot(b[0] - a[0], b[1] - a[1])


def build_route(start, target_m, loop, lake, G, pos):
    """Paths along the lake's edge from the start: a loop of about the target, or there and back to half of it."""
    shore = lake.boundary
    def onshore(u, v): return shore.distance(LineString([pos[u], pos[v]]).interpolate(0.5, normalized=True)) <= 80
    E = collections.defaultdict(dict)
    for u in G:
        for v, L in G[u].items():
            if onshore(u, v): E[u][v] = L
    if not E: return None
    s = min(E, key=lambda n: seglen(pos[n], start))
    if seglen(pos[s], start) > 150: return None
    def dij(src, w=lambda u, v, L: L):
        dist = {src: 0.0}; prev = {}; pq = [(0.0, src)]
        while pq:
            d, u = heapq.heappop(pq)
            if d > dist[u]: continue
            for v, L in E[u].items():
                nd = d + w(u, v, L)
                if nd < dist.get(v, 1e18): dist[v] = nd; prev[v] = u; heapq.heappush(pq, (nd, v))
        return dist, prev
    def path(prev, a, b):
        out = [b]
        while out[-1] != a: out.append(prev[out[-1]])
        return out[::-1]
    dist, prev = dij(s)
    c = lake.centroid
    ang = lambda n: math.atan2(pos[n][1] - c.y, pos[n][0] - c.x)
    a0 = ang(s)
    if loop:
        best = None
        for p in dist:
            dang = abs((ang(p) - a0 + math.pi) % (2 * math.pi) - math.pi)
            if dang < 2.6: continue
            p1 = path(prev, s, p); used = set(zip(p1, p1[1:])) | set(zip(p1[1:], p1))
            d2, pr2 = dij(s, lambda u, v, L: L * (20 if (u, v) in used else 1))
            if p not in d2: continue
            p2 = path(pr2, s, p)
            share = sum(1 for e in zip(p2, p2[1:]) if e in used) / max(1, len(p2) - 1)
            L = dist[p] + sum(E[u][v] for u, v in zip(p2, p2[1:]))
            if share > 0.2: continue
            score = abs(L - target_m) / target_m
            if best is None or score < best[0]: best = (score, p1 + p2[::-1][1:])
        if best and best[0] <= 0.25: return [pos[n] for n in best[1]]
        return None
    # there and back: the shore node whose path from the start is nearest half the distance, going furthest round
    half = target_m / 2
    cands = [p for p in dist if abs(dist[p] - half) <= 0.25 * half]
    if not cands: return None
    p = max(cands, key=lambda n: abs((ang(n) - a0 + math.pi) % (2 * math.pi) - math.pi))
    pp = path(prev, s, p)
    return [pos[n] for n in pp + pp[::-1][1:]]


def near_frac(a, b, tol=25.0):
    """share of line a within tol of line b"""
    n = max(2, int(a.length // 20) + 1); bb = b.buffer(tol)
    return sum(1 for k in range(n) if bb.contains(a.interpolate(k / (n - 1), normalized=True))) / n


totals = collections.Counter(); rows = []
for region, url, lat0 in REGIONS:
    f = f"/tmp/{region}.osm.pbf"
    import subprocess
    if subprocess.run(["curl", "-4", "-sSfL", "--retry", "4", "--retry-delay", "10", "-o", f, url]).returncode != 0:
        print("B:", region, "download failed"); continue
    kx = 111_320 * math.cos(math.radians(lat0))
    h = H(kx); h.apply_file(f, locations=True, idx="flex_mem")
    os.remove(f)
    lakes = h.lakes
    if not lakes: continue
    ltree = STRtree([g for _, g in lakes])
    # the network: every walkable way, named or not, split at shared nodes
    G = collections.defaultdict(dict); pos = {}
    for wid, nm, ids, pts in h.ways:
        for (a, pa), (b, pb) in zip(zip(ids, pts), zip(ids[1:], pts[1:])):
            pos[a] = pa; pos[b] = pb; L = seglen(pa, pb); G[a][b] = L; G[b][a] = L
    named = [(nm, LineString(pts)) for wid, nm, ids, pts in h.ways if nm]
    wtree = STRtree([g for _, g in named])
    # the test walks: named ways whose name says lake walk, joined by name, mostly along one lake's shore
    byname = collections.defaultdict(list)
    for wid, nm, ids, pts in h.ways:
        if nm and LAKEWALK.search(nm): byname[nm].append(pts)
    tested = 0
    for nm, parts in sorted(byname.items()):
        line = unary_union([LineString(p) for p in parts])
        try:
            from shapely.ops import linemerge
            m = linemerge(line)
        except Exception: continue
        if m.geom_type != "LineString": continue   # a walk in several pieces can't be compared as one route
        if not (800 <= m.length <= 15_000): continue
        cand = [lakes[i] for i in ltree.query(m.buffer(100))]
        best = None
        for ln, lg in cand:
            fr = near_frac(m, lg.boundary, 80)
            if best is None or fr > best[0]: best = (fr, ln, lg)
        if not best or best[0] < 0.7: continue
        loop = Point(m.coords[0]).distance(Point(m.coords[-1])) <= 100
        # other named paths near this shore that aren't the walk: the hard cases
        near_idx = wtree.query(Point(m.coords[0]).buffer(3000))
        others = len({named[i][0] for i in near_idx if named[i][0] != nm and best[2].boundary.distance(named[i][1]) <= 80})
        r = build_route(m.coords[0], m.length, loop, best[2], G, pos)
        if r is None or len(r) < 2: verdict = "no route"
        else:
            rl = LineString(r)
            ok = near_frac(rl, m) >= 0.8 and near_frac(m, rl) >= 0.7
            verdict = "right" if ok else "wrong"
        totals[verdict] += 1; tested += 1
        rows.append((region, nm, best[1], round(m.length), "loop" if loop else "there and back", others, verdict))
        if tested >= 12: break
    print(f"B: {region}: tested {tested}")
print("B: results", dict(totals))
for r in rows: print("B:", *r, sep="\t")
