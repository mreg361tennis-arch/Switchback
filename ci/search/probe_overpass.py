"""What a tap on a search result outside our squares gets: the same Overpass query the app sends (LiveOSM.named)."""
import json, math, re, time, urllib.parse, urllib.request
UA = "Switchback-hiking-app/0.7 (personal use; https://github.com/mreg361tennis-arch/Switchback)"
def esc(name):  # NSRegularExpression.escapedPattern, then backslashes doubled and quotes escaped, as the app does
    e = re.sub(r'([\\^$.|?*+()\[\]{}])', r'\\\1', name)
    return e.replace("\\", "\\\\").replace('"', '\\"')
def q(name, b, route):
    n = "^" + esc(name) + "$"; bb = f"({b[1]},{b[0]},{b[3]},{b[2]})"
    s = f'[out:json][timeout:25];(way["highway"~"^(path|footway|track|bridleway|steps)$"]["name"~"{n}",i]{bb};'
    if route: s += f'relation["route"~"^(hiking|foot)$"]["name"~"{n}",i]{bb};way(r){bb};'
    return s + ");out geom;"
def L(pts): return sum(math.hypot((b[0]-a[0])*111320*math.cos(math.radians(a[1])), (b[1]-a[1])*110540) for a, b in zip(pts, pts[1:]))
cases = [("Angels Landing Trail", (-112.96, 37.25, -112.94, 37.28), False), ("Mist Trail", (-119.56, 37.71, -119.53, 37.74), False),
         ("Devil's Den Trail", (-94.26, 35.77, -94.23, 35.79), False), ("Appalachian Trail", (-78.5, 38.4, -78.26, 38.6), True),
         ("Precipice Trail", (-68.20, 44.34, -68.18, 44.36), False)]
for name, b, route in cases:
    t = time.time()
    try:
        req = urllib.request.Request("https://overpass-api.de/api/interpreter", data=("data=" + urllib.parse.quote(q(name, b, route))).encode(),
                                     headers={"User-Agent": UA})
        d = json.loads(urllib.request.urlopen(req, timeout=60).read())
        ways = [[(p["lon"], p["lat"]) for p in e["geometry"]] for e in d.get("elements", []) if e.get("geometry")]
        print("OVERPASS", name, "|", len(ways), "ways,", round(sum(L(w) for w in ways) / 1609, 2), "mi in all |", round(time.time() - t, 1), "s", d.get("remark", ""))
    except Exception as e:
        print("OVERPASS", name, "FAILED", e)
    time.sleep(3)
