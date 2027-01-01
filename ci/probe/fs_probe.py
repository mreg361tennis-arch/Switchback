"""Probe (Jan 1 2027): the Forest Service and USGS answers for the Sonoita square, fetched the new way (every id,
in order) and the old way (pages), and what each says about Kentucky Camp Trail and Lobo Pass Trail."""
import sys, json, collections
sys.path.insert(0, "pipeline")
from switchback_data import sources as S
from switchback_data.geo import line_length_m

bbox = (-111.06, 31.27, -109.94, 32.06)
def mi(f):
    return sum(line_length_m(l) for l in S.lines_from_feature(f)) / 1609.34
def show(tag, feats, key, pat):
    print(f"== {tag}: {len(feats)} features, {len({json.dumps(f.get('id'))for f in feats})} distinct ids")
    by = collections.defaultdict(list)
    for f in feats:
        p = f.get("properties") or {}
        by[(p.get(key) or "").strip()].append(f)
    for n, fs in sorted(by.items()):
        if any(x in n.lower() for x in pat):
            print(f"  {n!r}: {len(fs)} pieces, {sum(mi(f) for f in fs):.2f} mi of line; "
                  + "; ".join(f"id {f.get('id')} {mi(f):.2f} mi " + json.dumps({k: v for k, v in (f.get('properties') or {}).items() if k not in (key,)})
                              for f in fs[:6]))
pat = ("kentucky", "lobo", "elata", "ophir", "barrel", "casa blanca", "box ridge")
new = S.usfs_trails(bbox)
show("Forest Service, new fetch", new, "trail_name", pat)
old = S._arcgis_pages(S.USFS_TRAILS, bbox, "trail_name,trail_no,gis_miles,admin_org", "1=1", 1000)
ids = collections.Counter(f.get("id") for f in old)
print(f"== Forest Service, old paging: {len(old)} features, {len(ids)} distinct, repeated: {sum(1 for v in ids.values() if v > 1)}; count says {S.arcgis_count(S.USFS_TRAILS, bbox)}")
cp = S.arcgis_query(S.USGS_TRAILS, bbox, "name,trailnumber,trailtype,hikerpedestrian,sourceoriginator,lengthmiles",
                    where="sourceoriginator='U.S. Forest Service'")
show("USGS copy of Forest Service lines", cp, "name", pat)
nps = S.nps_trails(bbox); print("== NPS new fetch:", len(nps), "count", S.arcgis_count(S.NPS_TRAILS, bbox))
ug = S.usgs_trails(bbox); print("== USGS trails new fetch:", len(ug))
az = S.az_state_parks_trails(bbox); print("== AZ State Parks new fetch:", len(az))
