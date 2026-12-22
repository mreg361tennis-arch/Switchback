"""Build the region data bundle and map tiles.

usage: python -m switchback_data.build --region region.json --out site --cache .cache [--skip-tiles]
"""
from __future__ import annotations

import argparse
import datetime as dt
import gzip
import hashlib
import json
import math
import os
import sys
import time
from collections import Counter

from shapely.geometry import LineString, Point, mapping
from shapely.ops import unary_union

from . import osm as osm_mod
from . import sources, tiles, trails as trails_mod
from .elevation import TerrainSampler
from .geo import haversine_m, line_length_m
from .validate import validate


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def build_parks(osm_parks, trails, bbox):
    """Keep named parks that contain at least one trail; simplified outline for downloads."""
    from shapely.geometry import box
    region = box(*bbox)
    parks = []
    for p in osm_parks:
        g = p["geom"]
        if not g.is_valid:
            g = g.buffer(0)
        if not g.intersects(region):
            continue
        if p["kind"] == "park" and g.area < 2e-5:  # small city parks
            continue
        pid = hashlib.sha1(f"{p['osm_type']}{p['osm_id']}".encode()).hexdigest()[:10]
        parks.append({**p, "geom": g, "id": pid})
    # drop duplicate outlines with the same name (keep the largest)
    best = {}
    for p in parks:
        k = p["name"].lower()
        if k not in best or p["geom"].area > best[k]["geom"].area:
            best[k] = p
    return list(best.values())


def park_record(p, trail_ids, deg_area_km2):
    g = p["geom"].intersection(p["clip"]) if "clip" in p else p["geom"]
    simple = g.simplify(0.0008, preserve_topology=True)
    designation = p.get("designation") or {
        "national_park": "National Park", "nature_reserve": "Nature Reserve",
        "protected_area": "Protected Area", "park": "Park"}.get(p["kind"], "")
    return {
        "id": p["id"],
        "name": p["name"],
        "designation": designation,
        "protect_class": p.get("protect_class"),
        "website": p.get("website") or "",
        "bbox": [round(v, 5) for v in g.bounds],
        "area_km2": round(deg_area_km2, 1),
        "outline": json.loads(json.dumps(mapping(simple))),
        "trail_ids": trail_ids,
    }


def km2(geom):
    lat = geom.centroid.y
    return geom.area * (111.32 ** 2) * math.cos(math.radians(lat))


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--region", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--cache", default=".cache")
    ap.add_argument("--skip-tiles", action="store_true")
    ap.add_argument("--protomaps-build", default="")
    ap.add_argument("--pmtiles-bin", default="pmtiles")
    args = ap.parse_args(argv)

    region = json.load(open(args.region))
    bbox = region["bbox"]
    os.makedirs(args.out, exist_ok=True)
    data_dir = os.path.join(args.out, "data")
    os.makedirs(data_dir, exist_ok=True)
    sampler = TerrainSampler(os.path.join(args.cache, "terrain"), zoom=14)

    log("OSM extract")
    pbf = sources.osm_extract(args.cache, bbox)
    od = osm_mod.read_osm(pbf)
    log(f"OSM: {len(od.named_ways)} named trail names, {len(od.route_ways)} routes, "
        f"{len(od.trailheads)} trailheads, {len(od.parking)} parking, {len(od.parks)} park areas")

    log("NPS trails")
    try:
        nps = sources.nps_trails(bbox)
    except Exception as e:
        log("NPS failed:", e)
        nps = []
    log(f"NPS: {len(nps)} features; units: {Counter(f['properties'].get('UNITCODE') for f in nps).most_common(8)}")
    log("USFS trails")
    try:
        usfs = sources.usfs_trails(bbox)
    except Exception as e:
        log("USFS failed:", e)
        usfs = []
    log(f"USFS: {len(usfs)} features")

    cands = trails_mod.collect_candidates(od.named_ways, od.route_ways, nps, usfs)
    log(f"candidates: {len(cands)} ({Counter(c.source for c in cands)})")
    chosen = trails_mod.choose(cands)
    log(f"chosen: {len(chosen)} ({Counter(c.source for c in chosen)})")

    parks = build_parks(od.parks, [], bbox)
    hints = [t[0] for t in od.trailheads] + od.parking
    trails = trails_mod.build_trails(chosen, sampler, hints, parks)
    # keep only trails that start inside the region
    trails = [t for t in trails if bbox[0] <= t["start"][0] <= bbox[2] and bbox[1] <= t["start"][1] <= bbox[3]]
    trails.sort(key=lambda t: t["name"])
    log(f"trails: {len(trails)}")

    by_park = {}
    for t in trails:
        if t["park_id"]:
            by_park.setdefault(t["park_id"], []).append(t["id"])
    park_recs = [park_record(p, by_park[p["id"]], km2(p["geom"])) for p in parks if p["id"] in by_park]
    park_recs.sort(key=lambda p: -len(p["trail_ids"]))
    log(f"parks with trails: {len(park_recs)}")

    trailheads = [{"name": n, "coord": [round(c[0], 6), round(c[1], 6)]} for c, n in od.trailheads
                  if bbox[0] <= c[0] <= bbox[2] and bbox[1] <= c[1] <= bbox[3]]

    errors = validate(trails, region["test_trails"])
    for t in region["test_trails"]:
        log("test trail:", t["name"], "->", next((f"{x['name']} {x['length_m']:.0f} m, gain {x['gain_m']:.0f} m, "
                                                   f"{x['route_type']}, {x['difficulty']}, park {x['park_name']}"
                                                   for x in trails if x.get("_test") == t["name"]), "MISSING"))
    for t in trails:
        t.pop("_test", None)

    tile_meta = {}
    if not args.skip_tiles:
        tile_meta = build_tiles(args, region, sampler, trails, park_recs)

    now = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    bundle = {
        "schema": 1,
        "region": {k: region[k] for k in ("id", "name", "bbox")},
        "built_at": now,
        "sources": {
            "osm": "OpenStreetMap contributors, ODbL (Geofabrik Arizona extract)",
            "nps": f"NPS Public Trails ({len(nps)} segments)",
            "usfs": f"USDA Forest Service National Forest System Trails ({len(usfs)} segments)",
            "terrain": "USGS 3DEP via AWS Terrain Tiles",
        },
        "trails": trails,
        "parks": park_recs,
        "trailheads": trailheads,
        "tiles": tile_meta,
    }
    raw = json.dumps(bundle, separators=(",", ":")).encode()
    with open(os.path.join(data_dir, "region.json"), "wb") as f:
        f.write(raw)
    manifest = {"schema": 1, "built_at": now, "region": region["id"],
                "bundle": "data/region.json", "bundle_bytes": len(raw),
                "bundle_sha1": hashlib.sha1(raw).hexdigest(), "trail_count": len(trails),
                "park_count": len(park_recs)}
    json.dump(manifest, open(os.path.join(data_dir, "manifest.json"), "w"), indent=1)
    log(f"bundle {len(raw)/1e6:.1f} MB")
    if errors:
        for e in errors:
            log("VALIDATION FAILED:", e)
        sys.exit(1)
    log("validation passed")


def build_tiles(args, region, sampler, trails, park_recs):
    from shapely.geometry import shape
    out = args.out
    base_dir = os.path.join(out, "tiles", "base")
    cont_dir = os.path.join(out, "tiles", "contours")
    pm = args.pmtiles_bin
    build = args.protomaps_build
    log("Protomaps extracts from", build)
    detail = tiles.protomaps_extract(build, os.path.join(args.cache, "detail.pmtiles"), region["bbox"],
                                     0, region["maxzoom"], pm)
    context = tiles.protomaps_extract(build, os.path.join(args.cache, "context.pmtiles"),
                                      region["context_bbox"], 0, region["context_maxzoom"], pm)
    sizes = tiles.pmtiles_to_dir(detail, base_dir)
    s2 = tiles.pmtiles_to_dir(context, base_dir)
    for z, v in s2.items():
        sizes[z] += v
    log("base tiles:", {z: len(v) for z, v in sorted(sizes.items())},
        f"{sum(sum(v) for v in sizes.values())/1e6:.0f} MB")
    log("contours")
    arr, x0, y0 = tiles.terrain_mosaic(sampler, region["bbox"], 13)
    lines = tiles.contour_lines(arr, x0, y0, 13, 40.0)
    csizes = tiles.write_contour_tiles(lines, 13, cont_dir, [11, 12, 13, 14], region["bbox"])
    log("contour tiles:", {z: len(v) for z, v in sorted(csizes.items())},
        f"{sum(sum(v) for v in csizes.values())/1e6:.1f} MB")
    # average terrain tile size per zoom, measured on a sample
    tsz = {}
    for z in range(8, 14):
        xs = list(tiles.tiles_for_bbox(region["bbox"], z))
        sample = xs[:: max(1, len(xs) // 6)][:6]
        n = []
        for x, y in sample:
            from .elevation import TERRARIUM_URL, _http_get
            n.append(len(_http_get(TERRARIUM_URL.format(z=z, x=x, y=y))))
        tsz[z] = sum(n) / len(n)
    avg = {"base": {z: (sum(v) / len(v)) for z, v in sizes.items() if v},
           "contours": {z: (sum(v) / len(v)) for z, v in csizes.items() if v},
           "terrain": tsz}
    dirs = {"base": base_dir, "contours": cont_dir}
    for t in trails:
        poly = LineString(t["coords"]).buffer(0.004)
        t["download_bytes"] = tiles.estimate_bytes(poly, dirs, range(11, 16), avg, 13)
    for p in park_recs:
        g = shape(p["outline"])
        if p["area_km2"] > 2500:
            p["download_bytes"] = None  # too big; use area downloads
            continue
        p["download_bytes"] = tiles.estimate_bytes(g.buffer(0.002), dirs, range(10, 16), avg, 13)
    return {"base_avg_bytes": {str(k): round(v) for k, v in avg["base"].items()},
            "contour_avg_bytes": {str(k): round(v) for k, v in avg["contours"].items()},
            "terrain_avg_bytes": {str(k): round(v) for k, v in avg["terrain"].items()},
            "trail_download_zooms": [11, 15], "park_download_zooms": [10, 15], "area_download_zooms": [10, 15]}


if __name__ == "__main__":
    main()
