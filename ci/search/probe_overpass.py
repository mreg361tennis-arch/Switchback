"""How OpenStreetMap maps hikes known by a place's name (read only, light use)."""
import json, time, urllib.parse, urllib.request
UA = "Switchback-hiking-app/0.7 (personal use; https://github.com/mreg361tennis-arch/Switchback)"
cases = [("Narrows", (37.27, -112.98, 37.40, -112.90)), ("Riverside", (37.27, -112.98, 37.32, -112.93)),
         ("Incline", (38.83, -104.96, 38.87, -104.90)), ("Hawksbill|Whitaker", (35.88, -93.42, 35.95, -93.33)),
         ("Subway", (37.28, -113.12, 37.33, -113.05)), ("Old Rag", (38.53, -78.36, 38.58, -78.28))]
for pat, b in cases:
    q = f'[out:json][timeout:25];nwr["name"~"{pat}",i]{b};out tags center;'
    try:
        req = urllib.request.Request("https://overpass-api.de/api/interpreter", data=("data=" + urllib.parse.quote(q)).encode(), headers={"User-Agent": UA})
        d = json.loads(urllib.request.urlopen(req, timeout=60).read())
        for e in d.get("elements", []):
            t = e.get("tags", {}); keep = {k: v for k, v in t.items() if k in ("name", "alt_name", "natural", "waterway", "highway", "tourism", "route", "type", "leisure", "boundary", "sac_scale", "amenity", "geological", "landuse")}
            print("OSM", pat, "|", e["type"], e["id"], "|", keep)
    except Exception as ex:
        print("OSM", pat, "FAILED", ex)
    time.sleep(3)
