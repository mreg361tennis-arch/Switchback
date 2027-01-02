"""Probe (Jan 2 2027): Parks Canada's official trail lines (Trails APCA, Open Government Licence - Canada) as a source.
Reads the ArcGIS layer's fields, then named trails in boxes around well-known hikes; joins segments by official name and
measures them. Writes only to the log."""
import json, math, urllib.request, urllib.parse, collections
BASE = "https://services2.arcgis.com/wCOMu5IS7YdSyPNx/arcgis/rest/services/Trails_Sentiers_APCA_Temporary_Temporaire_APCA_OpenOuvert/FeatureServer/0"
def get(path, **q):
    q.setdefault("f", "json")
    u = f"{BASE}{path}?{urllib.parse.urlencode(q)}"
    return json.load(urllib.request.urlopen(urllib.request.Request(u, headers={"User-Agent": "switchback-ci-probe"}), timeout=60))
meta = get("")
print("name:", meta.get("name"), "| maxRecordCount:", meta.get("maxRecordCount"), "| geometry:", meta.get("geometryType"))
print("fields:", [(f["name"], f["type"][13:]) for f in meta.get("fields", [])])
print("description:", (meta.get("description") or "")[:600].replace("\n", " "))
print("copyright:", (meta.get("copyrightText") or "")[:300])
print("count all:", get("/query", where="1=1", returnCountOnly="true").get("count"))
pub = [f["name"] for f in meta.get("fields", []) if "ublic" in f["name"]]
for f in pub:
    vals = get("/query", where="1=1", outFields=f, returnDistinctValues="true", returnGeometry="false")
    print("distinct", f, [x["attributes"][f] for x in vals.get("features", [])][:20])
def L(paths):
    t = 0
    for p in paths:
        for a, b in zip(p, p[1:]):
            t += math.hypot((b[0] - a[0]) * 111320 * math.cos(math.radians(a[1])), (b[1] - a[1]) * 110540)
    return t
def ends(paths):
    c = collections.Counter()
    for p in paths:
        for e in (p[0], p[-1]): c[(round(e[0], 5), round(e[1], 5))] += 1
    return sum(1 for v in c.values() if v % 2)   # odd ends: 2 = one line, 0 = a loop
def byname(w):
    r = get("/query", where=w, outFields="Name_Official_e,General_Activity", returnGeometry="true", outSR="4326", resultRecordCount="2000")
    g = collections.defaultdict(list); act = collections.defaultdict(set)
    for f in r.get("features", []):
        n = f["attributes"]["Name_Official_e"]; g[n].extend(f.get("geometry", {}).get("paths", [])); act[n].add(f["attributes"]["General_Activity"])
    return g, act
for key in ["Lake Louise Lakeshore", "Moraine Lakeshore", "Lake Agnes", "Plain of Six Glaciers", "Johnston Canyon", "Tunnel Mountain",
            "Larch Valley", "Consolation", "Cory Pass", "Sulphur", "Emerald Lake", "Iceline", "Marble Canyon", "Stanley Glacier",
            "Bertha", "Crypt", "Rainforest", "Dickson", "Skyline", "Fairview", "Beehive", "Sentinel", "Tunnel"]:
    g, act = byname(f"Name_Official_e LIKE '%{key}%'")
    print("N", key, "|", "; ".join(f"{n} {L(p)/1000:.2f} km odd={ends(p)} act={sorted(a for a in act[n] if a is not None)}" for n, p in g.items())[:700] or "none")
r = get("/query", where="1=1", outFields="General_Activity", returnDistinctValues="true", returnGeometry="false")
print("activities:", sorted({f["attributes"]["General_Activity"] for f in r.get("features", [])}, key=str))
import sys; sys.exit(0)
print("extent:", meta.get("extent"))
for w in ("Name_Official_e LIKE '%Louise%'", "Name_Official_e LIKE '%Moraine%'", "Name_Official_e LIKE '%Agnes%'", "Name_Official_e LIKE '%Maligne%'"):
    r = get("/query", where=w, outFields="Name_Official_e,Trail_system_reseau_de_sentiers,URL_e,General_Activity,Section_Type",
            returnGeometry="true", outSR="4326", resultRecordCount="50")
    fs = r.get("features", [])
    print("W", w, len(fs), sorted({(f["attributes"]["Name_Official_e"], f["attributes"]["Trail_system_reseau_de_sentiers"]) for f in fs})[:12])
    if fs: print("   first point:", fs[0].get("geometry", {}).get("paths", [[None]])[0][:1], fs[0]["attributes"])
r = get("/query", where="1=1", outFields="Trail_system_reseau_de_sentiers", returnDistinctValues="true", returnGeometry="false")
print("systems:", sorted({str(f["attributes"]["Trail_system_reseau_de_sentiers"]) for f in r.get("features", [])})[:80])
HIKES = [("Lake Louise Lakeshore", -116.2143, 51.4165), ("Moraine Lake Shoreline", -116.1834, 51.3267), ("Lake Agnes", -116.2194, 51.4175),
         ("Plain of Six Glaciers", -116.23, 51.41), ("Johnston Canyon", -115.84, 51.245), ("Tunnel Mountain", -115.56, 51.18),
         ("Larch Valley", -116.19, 51.32), ("Consolation Lakes", -116.18, 51.32), ("Cory Pass", -115.67, 51.2),
         ("Maligne Canyon", -117.99, 52.92), ("Valley of the Five Lakes", -118.03, 52.81), ("Path of the Glacier", -118.06, 52.69),
         ("Wilcox Pass", -117.22, 52.22), ("Sulphur Skyline", -117.65, 53.15), ("Emerald Lake", -116.53, 51.44),
         ("Iceline", -116.48, 51.5), ("Takakkaw Falls", -116.48, 51.5), ("Marble Canyon", -116.12, 51.19),
         ("Stanley Glacier", -116.05, 51.19), ("Bertha Lake", -113.91, 49.05), ("Crypt Lake", -113.87, 49.08),
         ("Rainforest Trail", -125.66, 49.03), ("Dickson Falls", -64.99, 45.6), ("Skyline Trail", -60.75, 46.73)]
fields = "Name_Official_e,Name_Official_f,Noms_Alt_Names" + ("," + ",".join(pub) if pub else "")
for name, lon, lat in HIKES:
    d = 0.06
    env = f"{lon - d},{lat - d},{lon + d},{lat + d}"
    try:
        r = get("/query", where="1=1", geometry=env, geometryType="esriGeometryEnvelope", inSR="4326", outSR="4326",
                spatialRel="esriSpatialRelIntersects", outFields=fields, returnGeometry="true", resultRecordCount="2000")
    except Exception as e:
        print("Q", name, "failed", e); continue
    by = collections.defaultdict(list)
    for ft in r.get("features", []):
        nm = (ft["attributes"].get("Name_Official_e") or "").strip()
        by[nm].extend(ft.get("geometry", {}).get("paths", []))
    key = name.lower().split(" trail")[0]
    hits = {n: p for n, p in by.items() if key in n.lower() or n.lower() in name.lower() and n}
    print(f"Q {name}: {len(r.get('features', []))} segments, {len(by)} names, exceeded={r.get('exceededTransferLimit', False)}")
    for n, p in hits.items():
        print(f"   {n!r}: {len(p)} pieces, {L(p) / 1000:.2f} km, odd ends {ends(p)}")
    if not hits: print("   names there:", sorted(by)[:15])
