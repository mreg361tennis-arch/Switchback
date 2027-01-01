"""Probe (Jan 1 2027): the Forest Service line for Kentucky Camp #164, its parts and ends, and how much of our live
listing lies on it."""
import sys, json, zlib, urllib.request
sys.path.insert(0, "pipeline")
from switchback_data import sources as S
from switchback_data.geo import line_length_m, haversine_m
bbox = (-111.06, 31.27, -109.94, 32.06)
fs = [f for f in S.usfs_trails(bbox) if (f["properties"].get("trail_name") or "").strip() in ("KENTUCKY CAMP", "LOBO PASS")]
live = json.loads(zlib.decompress(urllib.request.urlopen(
    "https://github.com/mreg361tennis-arch/Switchback/releases/download/data-areas/az-n31w111.json.deflate").read(), -15))
for f in fs:
    parts = S.lines_from_feature(f)
    nm = f["properties"]["trail_name"]
    print(f"== FS {nm}: {len(parts)} parts, " + "; ".join(f"{line_length_m(p)/1609.34:.2f} mi from {p[0]} to {p[-1]}" for p in parts))
    pts = [c for p in parts for c in p]
    t = next(t for t in live["trails"] if t["name"].upper().startswith(nm) and t["source"] == "usfs")
    c = t["coords"]
    off = [i for i, q in enumerate(c) if min(haversine_m(q, p) for p in pts[::2]) > 60]
    offm = sum(haversine_m(c[i], c[i + 1]) for i in range(len(c) - 1) if i in set(off) and i + 1 in set(off))
    print(f"   our listing: {line_length_m(c)/1609.34:.2f} mi from {c[0]} to {c[-1]}; {offm/1609.34:.2f} mi of it more than 60 m from the FS line"
          + (f", from point {off[0]} {c[off[0]]} to point {off[-1]} {c[off[-1]]}" if off else ""))
    # where does the listing double back over itself?
    seen = 0.0
    for i in range(1, len(c)):
        if any(haversine_m(c[i], c[j]) < 15 for j in range(0, max(0, i - 20), 3)):
            seen += haversine_m(c[i - 1], c[i])
    print(f"   listing over itself (within 15 m of an earlier point): {seen/1609.34:.2f} mi")
