"""Probe (Jan 1 2027): which USGS-copy lines the top-up adds to the Forest Service and NPS answers, with and without
the rule that a name the agency already has is never added, in every Arizona and Missouri square the live run built."""
import sys, json
sys.path.insert(0, "pipeline")
from switchback_data import sources as S
for box in [(-111.06, 31.27, -109.94, 32.06)]:
    fs = S.usfs_trails(box); cp = S.usfs_trails_from_usgs(box)
    old = S.missing_from(fs, cp); new = S.missing_from(fs, cp, name_field="trail_name")
    print("Sonoita USFS top-up, old rule:", [(f["properties"]["trail_name"], f["properties"].get("gis_miles")) for f in old])
    print("Sonoita USFS top-up, new rule:", [(f["properties"]["trail_name"], f["properties"].get("gis_miles")) for f in new])
