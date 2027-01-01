"""Every NPS, USGS (NPS- and Forest Service-originated) and Forest Service line in the built areas, with the fields that
say what it is, so a rule can keep only hiking trails. Prints TSV: source, name, length mi, fields."""
import sys, math, collections, requests
sys.path.insert(0, "pipeline")
from switchback_data import sources as S
BOXES = {"arizona": [-114.82, 31.33, -109.04, 37.0], "missouri-east": [-92.0, 35.99, -89.1, 39.0]}
def mi(f):
    t = 0.0
    for l in S.lines_from_feature(f):
        for (x0, y0), (x1, y1) in zip(l, l[1:]):
            t += math.hypot((x1 - x0) * 111320 * math.cos(math.radians(y0)), (y1 - y0) * 110540)
    return t / 1609.344
def rows(src, feats, keys, name):
    agg = collections.defaultdict(float)
    for f in feats:
        p = f.get("properties") or {}
        agg[(src, p.get(name) or "", tuple(str(p.get(k) or "") for k in keys))] += mi(f)
    for (s, n, v), m in sorted(agg.items()):
        print("\t".join([s, n, f"{m:.2f}"] + [f"{k}={x}" for k, x in zip(keys, v)]))
meta = requests.get(S.USGS_TRAILS.rsplit("/query", 1)[0], params={"f": "json"}, timeout=60).json()
allf = [f["name"] for f in meta.get("fields", [])]
print("USGS FIELDS", allf)
want = {"trailtype", "primarytrailmaintainer", "hikerpedestrian", "motorcycle", "atv", "fourwd", "bicycle", "packsaddle",
        "snowmobile", "nonmotorizedwatercraft", "motorizedwatercraft", "ohvover50inches", "nationaltraildesignation"}
uk = [f for f in allf if f.lower() in want]
for area, b in BOXES.items():
    print("## area", area)
    nk = ["UNITCODE", "TRLUSE", "TRLCLASS", "TRLSTATUS", "OPENTOPUBLIC", "PUBLICDISPLAY"]
    rows("nps", S.arcgis_query(S.NPS_TRAILS, b, "TRLNAME,MAPLABEL," + ",".join(nk)), nk, "TRLNAME")
    for orig, src in (("National Park Service", "usgs-nps"), ("U.S. Forest Service", "usgs-usfs")):
        try:
            rows(src, S.arcgis_query(S.USGS_TRAILS, b, "name," + ",".join(uk), where=f"sourceoriginator='{orig}'"), uk, "name")
        except Exception as e:
            print("ERR", src, e)
    fk = ["trail_type", "trail_class", "hiker_pedestrian_managed", "hiker_pedestrian_accpt", "national_trail_designation"]
    rows("usfs", S.arcgis_query(S.USFS_TRAILS, b, "trail_name," + ",".join(fk)), fk, "trail_name")
# OpenStreetMap today: the Buford Mountain and Council Bluff lines
try:
    q = '[out:json][timeout:60];way["name"~"Buford|Council Bluff"](37.5,-91.2,37.9,-90.6);out meta;'
    r = requests.post("https://overpass-api.de/api/interpreter", data={"data": q}, timeout=90).json()
    for e in r.get("elements", []):
        print("OSM", e["id"], e.get("tags", {}).get("name"), e.get("tags", {}).get("highway"), e.get("timestamp", ""))
except Exception as e:
    print("ERR overpass", e)
