"""Probe: the fields the Forest Service and USGS trail layers carry about motor vehicles and hikers."""
import requests, sys
sys.path.insert(0, "pipeline")
from switchback_data import sources as S
for u in (S.USFS_TRAILS, S.USGS_TRAILS, S.NPS_TRAILS):
    j = requests.get(u.rsplit("/query", 1)[0], params={"f": "json"}, headers=S.UA, timeout=60).json()
    print("==", u.split("/services/")[1][:60], [f["name"] for f in j.get("fields", [])])
# the values on a few Forest Service lines named road or jeep, in Arizona
bbox = (-114.9, 31.3, -109.0, 37.0)
for where, name_f, u in (("UPPER(trail_name) LIKE '%ROAD%' OR UPPER(trail_name) LIKE '%JEEP%'", "trail_name", S.USFS_TRAILS),):
    j = requests.get(u, params={"where": where, "geometry": ",".join(map(str, bbox)), "geometryType": "esriGeometryEnvelope",
                                "inSR": "4326", "outFields": "*", "returnGeometry": "false", "f": "json", "resultRecordCount": 40},
                     headers=S.UA, timeout=120).json()
    for f in j.get("features", [])[:40]:
        a = f["attributes"]
        print("  ", {k: v for k, v in a.items() if v not in (None, "", " ") and any(w in k.lower() for w in
              ("name", "managed", "accpt", "restricted", "type", "class", "allowed", "motor", "atv", "fourwd", "hiker"))})
