"""Checks the free services a worldwide Switchback would use, from GitHub (they're blocked where it's written).
Prints what each answers and how fast. Light use: a handful of requests per run, run by hand."""
import json, sys, time, urllib.parse, urllib.request

UA = "Switchback-hiking-app/0.7 (personal use; https://github.com/mreg361tennis-arch/Switchback)"


def get(url, data=None, timeout=90):
    req = urllib.request.Request(url, data=data, headers={"User-Agent": UA})
    t = time.time()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        body = r.read()
    return body, time.time() - t


ONLY_OVERPASS = "overpass" in sys.argv[1:]
if ONLY_OVERPASS:
    # the app's live lookup: a small named-trail query on each server, a pause between
    q = '[out:json][timeout:25];way["highway"~"^(path|footway|track)$"]["name"~"Brins|Soldier",i](around:15000,34.87,-111.76);out geom;'
    for srv in ("https://overpass-api.de/api/interpreter", "https://overpass.private.coffee/api/interpreter"):
        for i in range(2):
            try:
                b, t = get(srv, data=urllib.parse.urlencode({"data": q}).encode())
                el = json.loads(b)["elements"]
                print(f"{srv.split('/')[2]} try {i + 1}: {len(el)} ways in {t:.1f} s:", sorted({x['tags']['name'] for x in el}))
            except Exception as e:
                print(f"{srv.split('/')[2]} try {i + 1}: FAILED {e}")
            time.sleep(5)
    sys.exit(0)

print("== Photon name search")
for q, near in (("Dogwood Trail", (38.61, -90.68)), ("Dogwood Trail", None), ("Hörnli", (46.0, 7.75)),
                ("Babler", (38.61, -90.68)), ("Brins Mesa", (34.87, -111.76)), ("Sentiero", (46.0, 11.0))):
    p = {"q": q, "limit": 8}
    if near:
        p.update({"lat": near[0], "lon": near[1]})
    try:
        b, s = get("https://photon.komoot.io/api/?" + urllib.parse.urlencode(p))
        fs = json.loads(b)["features"]
        print(f"{q} near {near}: {len(fs)} in {s:.2f} s")
        for f in fs:
            pr = f["properties"]
            print("   ", pr.get("name"), "|", pr.get("osm_key"), pr.get("osm_value"), "|", pr.get("city") or pr.get("county"),
                  pr.get("state"), pr.get("country"), "| type", pr.get("type"))
    except Exception as e:
        print(q, "FAILED", e)

QUERY = """[out:json][timeout:60];
(
  way["highway"~"^(path|footway|track|bridleway|steps)$"]({b});
  relation["route"~"^(hiking|foot)$"]({b});
  node["highway"="trailhead"]({b});
  node["natural"~"^(peak|spring|saddle)$"]({b});
  node["tourism"="viewpoint"]({b});
  nwr["amenity"="parking"]({b});
);
out body geom qt;"""
print("\n== Overpass trails for one area")
areas = {"Babler State Park, Missouri": (38.59, -90.72, 38.64, -90.66),
         "Zermatt, Switzerland": (45.98, 7.70, 46.05, 7.80),
         "Lake District, England": (54.42, -3.20, 54.50, -3.05),
         "Sedona (reference)": (34.83, -111.83, 34.92, -111.73)}
servers = ["https://overpass.private.coffee/api/interpreter", "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
           "https://overpass-api.de/api/interpreter"]
for name, (s, w, n, e) in areas.items():
    q = QUERY.replace("{b}", f"{s},{w},{n},{e}")
    for srv in servers[:2]:
        try:
            b, t = get(srv, data=urllib.parse.urlencode({"data": q}).encode())
            el = json.loads(b)["elements"]
            ways = [x for x in el if x["type"] == "way" and x.get("tags", {}).get("highway")]
            named = [x for x in ways if x["tags"].get("name")]
            sac = sum(1 for x in ways if "sac_scale" in x["tags"])
            rels = [x for x in el if x["type"] == "relation"]
            print(f"{name} via {srv.split('/')[2]}: {len(b) / 1e6:.2f} MB in {t:.1f} s; {len(ways)} paths, {len(named)} named, "
                  f"{sac} with sac_scale, {len(rels)} hiking routes: {sorted({x['tags'].get('name', '?') for x in rels})[:6]}")
            print("    names:", sorted({x['tags']['name'] for x in named})[:15])
        except Exception as ex:
            print(f"{name} via {srv.split('/')[2]}: FAILED {ex}")
        time.sleep(2)

print("\n== AWS terrain tiles (elevation)")
for z, x, y in ((14, 4122, 6331), (12, 1062, 1446), (14, 8540, 5798)):
    try:
        b, t = get(f"https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png")
        print(f"z{z} {x}/{y}: {len(b) / 1e3:.0f} KB in {t:.2f} s")
    except Exception as e:
        print("terrain FAILED", e)
