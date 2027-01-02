"""Build the region data bundle and map tiles.

usage: python -m switchback_data.build --region regions/ID.json --out site --cache .cache [--skip-tiles]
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

import numpy as np
import shapely

from . import geo as geo
import re
from collections import Counter
from typing import Dict, List, Optional

from shapely.geometry import LineString, Point, mapping
from shapely.ops import unary_union

from . import osm as osm_mod
from . import keep_ids, sources, tiles, trails as trails_mod
from .elevation import TerrainSampler
from .geo import haversine_m, line_length_m, simplify_m
from .validate import validate
from . import combos, dedupe, extras, junctions, network, scenic, vias


LOOPS_PER_START = 5


def trim_loops(trails: list, log) -> list:
    """The loop search keeps a few extra loops per start; here each start keeps its LOOPS_PER_START most scenic
    (side-trip versions go with the loop they extend)."""
    base = [t for t in trails if t.get("source") != "combo"]
    loops = [t for t in trails if t.get("source") == "combo"]
    by_start = {}
    for t in loops:
        if " with " in t["name"] and t.get("combo", {}).get("spur_of"):
            continue
        by_start.setdefault((round(t["start"][0], 4), round(t["start"][1], 4)), []).append(t)
    keep = set()
    for group in by_start.values():
        for t in sorted(group, key=lambda t: -t["scenic"]["score"])[:LOOPS_PER_START]:
            keep.add(t["id"])
    kept = [t for t in loops if t["id"] in keep or (t.get("combo", {}).get("spur_of") in keep)]
    log(f"loops kept after the per-start limit (most scenic {LOOPS_PER_START} per start): {len(kept)} of {len(loops)}")
    for t in kept:
        t.get("combo", {}).pop("spur_of", None)
    return base + kept


WALK_IN_M = 1200   # a route or loop may start this far along trails from a road, car park or trailhead by a road


def network_short(name: str) -> str:
    return re.sub(r"\s+trail$", "", name, flags=re.I).strip()


def kind_watch(p) -> bool:
    """Places worth printing in the build log while landmarks are being checked."""
    n = p[0].lower()
    return any(w in n for w in ("soldier", "sacred", "devil", "cave", "kitchen"))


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
        "website_source": p.get("website_source") or ("OpenStreetMap" if p.get("website") else ""),
        "operator": p.get("operator") or "",
        "bbox": [round(v, 5) for v in g.bounds],
        "area_km2": round(deg_area_km2, 1),
        "outline": json.loads(json.dumps(mapping(simple))),
        "trail_ids": trail_ids,
    }


def km2(geom):
    lat = geom.centroid.y
    return geom.area * (111.32 ** 2) * math.cos(math.radians(lat))


def published_trail_count(region_id: str):
    """Trail count of the data now live on the site, or None if it can't be read."""
    import urllib.request
    site = os.environ.get("SITE_URL", "https://mreg361tennis-arch.github.io/Switchback")
    try:
        with urllib.request.urlopen(f"{site}/data/regions/{region_id}.meta.json", timeout=30) as r:
            m = json.load(r)
            # compare like with like: listed trails, without the loops made from them
            n = int(m.get("base_trail_count") or 0) or None
            # the data published from b801863 counted its ~120 suggested routes as trails: allow for that once
            if n and m.get("via_count") is None:
                n = int(n * 0.89)
            return n
    except Exception:
        return None


def published_sources(region_id: str):
    """How many live trails came from each source ({"osm": 700, "nps": 8, ...}), or None if unreadable:
    the area square in the release, else the region on the site."""
    import urllib.request
    import zlib
    urls = []
    if os.environ.get("BASE"):
        urls.append((f"{os.environ['BASE']}/{region_id}.json.deflate", True))
    urls.append((f"{os.environ.get('SITE_URL', 'https://mreg361tennis-arch.github.io/Switchback')}/data/regions/{region_id}.json", False))
    for u, deflated in urls:
        try:
            with urllib.request.urlopen(u, timeout=60) as r:
                b = r.read()
            if deflated:
                try:
                    b = zlib.decompress(b, -15)
                except zlib.error:
                    b = zlib.decompress(b)
            return Counter(t.get("source") for t in json.loads(b).get("trails", []))
        except Exception:
            continue
    return None


def live_square_trails(region_id: str):
    """The live trails: the area square in the release, else the region on the site (Sedona); None for a first
    build or when neither can be read."""
    import urllib.request
    import zlib
    urls = []
    if os.environ.get("BASE"):
        urls.append((f"{os.environ['BASE']}/{region_id}.json.deflate", True))
    urls.append((f"{os.environ.get('SITE_URL', 'https://mreg361tennis-arch.github.io/Switchback')}/data/regions/{region_id}.json", False))
    for u, deflated in urls:
        try:
            with urllib.request.urlopen(u, timeout=60) as r:
                b = r.read()
            if deflated:
                try:
                    b = zlib.decompress(b, -15)
                except zlib.error:
                    b = zlib.decompress(b)
            return json.loads(b).get("trails", [])
        except Exception:
            continue
    return None


def _one_way_m(t: dict) -> float:
    if t.get("one_way_m"):
        return float(t["one_way_m"])
    c = t.get("coords") or []
    if len(c) > 1 and not isinstance(c[0][0], (list, tuple)):
        return line_length_m(c)
    return float(t.get("length_m") or 0)


def compare_with_live(region_id: str, trails: List[dict], live: Optional[List[dict]] = None,
                      also_names=()) -> List[str]:
    """What makes this build worse than the live square, in words (empty: not worse). Logs every official trail
    lost and every official line whose length jumped, so a week's changes can be read in the log.

    Worse: more than 3 official trails (NPS, Forest Service, USGS, state) of 1 km or more gone under any name; an
    official source down by more than 10% and 3 lines; or the listed trails down by more than 10%."""
    if live is None:
        live = live_square_trails(region_id)
    if not live:
        log("live comparison: no live square to compare with")
        return []
    listed = lambda ts: [t for t in ts if t.get("source") not in ("combo", "via")]
    L, N = listed(live), listed(trails)
    official = lambda t: t.get("source") not in ("osm", "combo", "via")
    names = {t["name"] for t in N} | {a for t in N for a in (t.get("aka") or [])} | set(also_names)
    lost = sorted({t["name"] for t in L if official(t) and _one_way_m(t) >= 1000 and t["name"] not in names})
    def lengths(ts):
        out: Dict[tuple, float] = {}
        for t in ts:
            if official(t):
                out[(t["source"], t["name"])] = out.get((t["source"], t["name"]), 0) + _one_way_m(t)
        return out
    l0, l1 = lengths(L), lengths(N)
    jumps = sorted((k[1], round(l0[k] / 1609.34, 1), round(l1[k] / 1609.34, 1)) for k in set(l0) & set(l1)
                   if abs(l1[k] - l0[k]) > 3000 and abs(l1[k] - l0[k]) > 0.5 * max(l0[k], l1[k]))
    c0, c1 = Counter(t["source"] for t in L if official(t)), Counter(t["source"] for t in N if official(t))
    log(f"live comparison: listed {len(L)} -> {len(N)}; official {dict(c0)} -> {dict(c1)}; official trails gone: {lost}; "
        f"official lines whose length jumped (name, live mi, new mi, one way as listed): {jumps}")
    worse = []
    if len(lost) > 3:
        worse.append(f"{len(lost)} official trails gone: {lost[:8]}")
    for src, n in c0.items():
        if n - c1.get(src, 0) > max(3, 0.10 * n):
            worse.append(f"{src} lines {n} -> {c1.get(src, 0)}")
    if len(N) < 0.90 * len(L):
        worse.append(f"listed trails {len(L)} -> {len(N)}")
    return worse


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--region", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--cache", default=".cache")
    ap.add_argument("--skip-tiles", action="store_true")
    args = ap.parse_args(argv)

    region = json.load(open(args.region))
    bbox = region["bbox"]
    # an area square reads a little beyond its edges, so trails that start inside keep their far ends
    grab = region.get("extract_bbox", bbox)
    excluded = region.get("exclude_bboxes", [])   # covered by another region (Sedona and Flagstaff)

    def owned(c):
        return (bbox[0] <= c[0] <= bbox[2] and bbox[1] <= c[1] <= bbox[3]
                and not any(e[0] <= c[0] <= e[2] and e[1] <= c[1] <= e[3] for e in excluded))
    os.makedirs(args.out, exist_ok=True)
    data_dir = os.path.join(args.out, "data")
    os.makedirs(data_dir, exist_ok=True)
    sampler = TerrainSampler(os.path.join(args.cache, "terrain"), zoom=14)

    log("OSM extract")
    pbf = sources.osm_extract(args.cache, grab, region.get("osm_extract", sources.GEOFABRIK_AZ), region["id"])
    od = osm_mod.read_osm(pbf)
    log(f"OSM: {len(od.named_ways)} named trail names, {len(od.route_ways)} routes, "
        f"{len(od.trailheads)} trailheads, {len(od.parking)} parking, {len(od.parks)} park areas, "
        f"{od.vehicle_tracks} named roads open to vehicles left out of the trail list")
    log(f"borderline tracks kept (name says trail, tags say nothing about vehicles): {sorted(od.borderline_tracks)}")
    rl = Counter(w for _, w in od.road_lines)
    log(f"road-named lines not listed as trails: {len({n for n, _ in od.road_lines})} names {dict(rl)}: "
        f"{sorted({(n, w) for n, w in od.road_lines})[:400]}")
    log(f"paths beside a road (sidewalks, roadside paths) not listed as trails: {len(od.roadside)}: {sorted(od.roadside)[:400]}")
    log(f"road-named lines kept as trails (their tags keep cars off, or they are mapped as paths): {len(od.road_named_kept)}: "
        f"{sorted(od.road_named_kept, key=lambda x: x[0])[:400]}")
    log(f"names that don't name a trail, read as unnamed links: {len(od.not_names)} {dict(Counter(od.not_names))}")

    gaps = []
    # an agency's own service that didn't answer in full: USGS's copy stands in only where the live square has none of
    # that agency's lines. The copy cuts and names lines differently (Jan 1 2027: Kentucky Camp Trail 9.6 mi round
    # trip from the copy, 38.7 from the Forest Service), so a square that had the agency's lines keeps them
    stood_in = []
    log("NPS trails")
    try:
        nps = sources.nps_trails(grab)
    except Exception as e:
        log("NPS failed:", e)
        nps = []
        # the same lines from USGS's National Map, which carries the Park Service's trails
        try:
            nps = sources.nps_trails_from_usgs(grab)
            stood_in.append(("NPS trails", "nps"))
            log(f"NPS trails from USGS's National Map instead: {len(nps)} features")
        except Exception as e2:
            log("USGS copy of NPS trails failed too:", e2)
            gaps.append("NPS trails")
    else:
        # the service can answer for some parks and leave others out (Dec 28: Grand Canyon missing from an
        # answer that had Pipe Spring); top it up from USGS's copy with the lines it doesn't already have
        try:
            more = sources.missing_from(nps, sources.nps_trails_from_usgs(grab), name_field="TRLNAME")
            nps = nps + more
            log(f"NPS trails added from USGS's National Map that the NPS answer left out: {len(more)}")
        except Exception as e2:
            log("USGS copy of NPS trails (to top up the NPS answer) failed:", e2)
    log(f"NPS: {len(nps)} features; units: {Counter(f['properties'].get('UNITCODE') for f in nps).most_common(8)}")
    log("USFS trails")
    try:
        usfs = sources.usfs_trails(grab)
    except Exception as e:
        log("USFS failed:", e)
        usfs = []
        try:
            usfs = sources.usfs_trails_from_usgs(grab)
            stood_in.append(("Forest Service trails", "usfs"))
            log(f"Forest Service trails from USGS's National Map instead: {len(usfs)} features")
        except Exception as e2:
            log("USGS copy of Forest Service trails failed too:", e2)
            gaps.append("Forest Service trails")
    else:
        try:
            more = sources.missing_from(usfs, sources.usfs_trails_from_usgs(grab), name_field="trail_name")
            usfs = usfs + more
            log(f"Forest Service trails added from USGS's National Map that the Forest Service answer left out: {len(more)}")
        except Exception as e2:
            log("USGS copy of Forest Service trails (to top up the answer) failed:", e2)
    log(f"USFS: {len(usfs)} features")
    if gaps and not os.environ.get("ALLOW_SHRINK"):
        # a government service down for the day would drop the trails only it has: stop where the live data has
        # such trails; elsewhere it only means fewer checks against an official line, said in the log
        live = published_sources(region["id"])
        need = {"NPS trails": "nps", "Forest Service trails": "usfs"}
        lost = {g: (live or {}).get(need[g], 0) for g in gaps}
        if live is None or any(lost.values()):
            log(f"STOP: {' and '.join(gaps)} didn't answer and the live data has {lost} trails only they give; "
                "keeping the published data. Set ALLOW_SHRINK=1 to publish anyway.")
            sys.exit(3)
        log(f"{' and '.join(gaps)} didn't answer; the live data has no trails only they give, so this goes ahead "
            "with fewer official-line checks")

    if stood_in and not os.environ.get("ALLOW_SHRINK"):
        live = published_sources(region["id"])
        had = {name: (live or {}).get(src, 0) for name, src in stood_in}
        if live is None or any(had.values()):
            log(f"STOP: {' and '.join(had)} didn't answer in full and the live square has {had} of their lines; "
                "USGS's copy cuts and names them differently, so the published data is kept. Set ALLOW_SHRINK=1 to publish anyway.")
            sys.exit(3)

    # extra official layers for a test build only (EXTRA_SOURCES=usgs,azsp,npspoi); never set for the live release
    extra_on = {x for x in os.environ.get("EXTRA_SOURCES", "").split(",") if x}
    extra = {}
    for key, fn in (("usgs", "usgs_trails"), ("azsp", "az_state_parks_trails"), ("mosec", "mo_trail_sections")):
        if key in extra_on:
            try:
                extra[key] = getattr(sources, fn)(grab)
                log(f"extra {key}: {len(extra[key])} features")
            except Exception as e:
                log(f"extra {key} failed: {e}")
                live = published_sources(region["id"]) if not os.environ.get("ALLOW_SHRINK") else None
                if live and live.get(key, 0):
                    log(f"STOP: the {key} layer didn't answer in full and the live square has {live[key]} of its lines; "
                        "keeping the published data. Set ALLOW_SHRINK=1 to publish anyway.")
                    sys.exit(3)
    cands = trails_mod.collect_candidates(od.named_ways, od.route_ways, nps, usfs, extra)
    log(f"candidates: {len(cands)} ({Counter(c.source for c in cands)})")
    chosen = trails_mod.choose(cands)
    # OSM lines that another source's line of the same name replaced, or shorter copies left out: they still carry
    # OSM's junctions (Dec 28: USGS's Trail Among the Trees replaced ours and Lime Kiln Loop lost its link to it), so
    # their parts that no chosen line covers join the walking network as named links, never listed
    # only lines another source's line replaced: shorter OSM copies of a chosen OSM line stay out, as before
    kept_ids = {id(c) for c in chosen}
    dropped_osm = [{"name": c.name, "coords": list(e.coords), "start": tuple(e.coords[0])}
                   for c in cands if c.source == "osm" and id(c) not in kept_ids and c.meta.get("replaced_by")
                   for e in c.piece.edges if len(e.coords) > 1] if os.environ.get("DROPPED_LINKS", "yes") != "no" else []
    chosen, closed_loops = trails_mod.close_named_loops(chosen, cands)
    for nm, by, gap in closed_loops:
        log(f"closed loop: {nm} by {by} ({gap} m gap)")
    log(f"chosen: {len(chosen)} ({Counter(c.source for c in chosen)})")

    parks = build_parks(od.parks, [], bbox)
    hints = [t[0] for t in od.trailheads] + od.parking
    trails = trails_mod.build_trails(chosen, sampler, hints, parks, places=od.places)
    # official lines that aren't hiking trails (water routes, roads, walkways) are never listed
    log(f"official lines that are not hiking trails, left out: {len(trails_mod.NOT_HIKES)}: "
        f"{[(s, n, w, round(m)) for s, n, w, m in trails_mod.NOT_HIKES]}")
    trails, on_roads = trails_mod.on_vehicle_roads(trails, getattr(od, "vehicle_ways", []), {"nps", "usfs"} | set(extra))
    log(f"official lines lying on roads open to vehicles, left out: {len(on_roads)}: {on_roads}")
    # keep only trails that start inside the region
    if extra:
        # before trails are kept by the square they start in: an Ozark Trail section lying on our line that starts in
        # the next square is still caught (Courtois, Current River)
        trails, folded = trails_mod.fold_covered_extras(trails, extra.keys(), bbox=grab)
        trails, unlisted = trails_mod.drop_unlisted_extras(trails, extra.keys())
        log(f"extra layers: {len(unlisted)} lines left out (number or code names, roads, hunting): {unlisted[:20]}")
        log(f"extra layers: {len(folded)} trails already on our map under another name, kept as other names: {folded[:40]}")
    extra_credits: dict = {}
    if os.environ.get("GOV_TRAILHEADS") == "yes":
        from . import gov_trailheads as gth
        pts = gth.fs_points(bbox, log=log) + gth.ridb_points(bbox, log=log)
        kept, why = gth.check(pts, trails, [c for c, _ in od.trailheads], list(od.parking) + [c for c, _ in od.public_parking],
                              od.streets, log=log)
        log(f"government trailheads kept: {len(kept)} of {len(pts)}; left out: {dict(why)}")
        for at, name, src, agency in kept:
            log(f"government trailhead: {name} ({src}) agency point {agency[1]:.5f},{agency[0]:.5f} -> our start {at[1]:.5f},{at[0]:.5f}")
        od.trailheads = list(od.trailheads) + [(at, name) for at, name, _, _ in kept]
        if kept:
            gov_credit = sorted({ {"usfs": "USDA Forest Service Recreation Opportunities", "ridb": "Recreation.gov RIDB"}[s] for _, _, s, _ in kept})
            extra_credits["trailheads"] = "Trailhead names: " + ", ".join(gov_credit) + " (checked against our own trails; start points are ours)"
    # trails that start in a neighbouring square but come within the read margin: they join this square's walking
    # network as named links (never listed here), so a hike, a loop or directions can cross the square's edge
    edge_trails = [t for t in trails if not owned(t["start"]) and t.get("source") not in ("combo", "via")
                   and len(t.get("coords") or []) > 1] if os.environ.get("EDGE_LINKS", "yes") != "no" else []
    trails = [t for t in trails if owned(t["start"])]
    # a name that doesn't name a trail ("606A", "Unnamed Trail", "Connector"), from any source: not a hike, but its
    # line still joins trails together
    unnamed = [t for t in trails if t.get("source") not in ("combo", "via") and osm_mod.not_a_name(t.get("name") or "")]
    if unnamed:
        log(f"not listed, the name doesn't name a trail: {sorted((t['name'], t.get('source')) for t in unnamed)}")
        edge_trails += [t for t in unnamed if len(t.get("coords") or []) > 1]
        gone = {id(t) for t in unnamed}; trails = [t for t in trails if id(t) not in gone]
    # a square on a state line holds real trails on both sides: every one stays, listed with the state it is really
    # in (the state that holds most of its length) and no town from this state's list; a street abroad goes
    try:
        shapes = sources.state_shapes(grab)
    except Exception as e:
        log("state outlines not read, every trail keeps the region's state:", e)
        shapes = {}
    if shapes:
        from shapely.geometry import LineString, Point
        here = region.get("state", "")
        relabelled, abroad = Counter(), []
        for t in trails:
            if t.get("source") in ("combo", "via"):
                continue
            c = [p[:2] for p in (t.get("coords") or [])]
            geom = LineString(c) if len(c) > 1 else Point(t["start"])
            share = {st: (geom.intersection(sh).length if len(c) > 1 else float(sh.contains(geom))) for st, sh in shapes.items()}
            st = max(share, key=share.get) if share and max(share.values()) > 0 else ""
            if not st:
                if osm_mod.road_named({"name": t.get("name") or "", "highway": "track"}):
                    abroad.append(t)
                continue
            if st != here:
                t["state"] = st
                t.pop("city", None)   # the nearest town on this state's list is across the line
                relabelled[st] += 1
        log(f"trails listed with a neighbouring state: {dict(relabelled)}; streets outside the US, not listed: "
            f"{sorted(t['name'] for t in abroad)}")
        gone = {id(t) for t in abroad}; trails = [t for t in trails if id(t) not in gone]
    trails.sort(key=lambda t: t["name"])
    names_before_merge = {t["name"] for t in trails}
    trails, aliases, merged = dedupe.dedupe(trails)
    log(f"merged {len(merged)} duplicate listings: {merged}")
    log(f"trails: {len(trails)}")
    worse = compare_with_live(region["id"], trails, also_names=names_before_merge)
    if worse and not os.environ.get("ALLOW_SHRINK"):
        log("STOP: this square came out worse than the live one (" + "; ".join(worse) + "); keeping the published data. "
            "Set ALLOW_SHRINK=1 to publish anyway.")
        sys.exit(3)
    prev = published_trail_count(region["id"])
    if prev and len(trails) < prev * 0.90 and not os.environ.get("ALLOW_SHRINK"):
        log(f"STOP: {len(trails)} trails, down from {prev} published. A source probably answered short; "
            "keeping the published data. Set ALLOW_SHRINK=1 to publish anyway.")
        sys.exit(3)
    links = [simplify_m(c, 2.0) for c in network.useful_connectors(trails + edge_trails + dropped_osm, od.connectors)]
    log(f"unnamed link paths: {len(links)} of {len(od.connectors)} touch the trails")
    # every drawn piece of a trail joins the walking network as a link with the trail's name, and short road cuts
    # join trailheads no path reaches (shown on a card as road, never listed as trails)
    pieces = network.trail_pieces(trails)
    edge = network.edge_lines(edge_trails, [t["coords"] for t in trails] + [c for _, c in pieces] + links)
    log(f"neighbouring squares' trails joined at the edge: {len(edge)} parts of {len(edge_trails)} trails "
        f"({sum(line_length_m(c) for _, c, _ in edge) / 1609.344:.0f} mi not already on our lines)")
    dropped = network.edge_lines(dropped_osm, [t["coords"] for t in trails] + [c for _, c in pieces] + links
                                 + [c for _, c, _ in edge])
    log(f"OSM lines replaced by another source's line, joined where no chosen line runs: {len(dropped)} parts "
        f"({sum(line_length_m(c) for _, c, _ in dropped) / 1609.344:.1f} mi): {sorted({n for n, _, _ in dropped})[:30]}")
    edge = edge + dropped
    n_own_pieces = len(pieces)
    pieces = pieces + [(n, c) for n, c, _ in edge]
    th_pts = [c for c, _ in od.trailheads] + list(od.parking) + [c for c, _ in od.public_parking]
    roads = [simplify_m(c, 2.0) for c in network.road_links([t["coords"] for t in trails] + [c for _, c in pieces] + links,
                                                              th_pts, getattr(od, "long_roads", []),
                                                              pair_points=[c for c, _ in od.trailheads])]
    n_plain = len(links)
    links = links + [simplify_m(c, 2.0) for _, c in pieces] + roads
    link_names = [""] * n_plain + [n for n, _ in pieces] + ["road"] * len(roads)
    link_eles = [[] for _ in range(n_plain)] + [[round(sampler.sample(x, y), 1) for x, y in c] for c in links[n_plain:]]
    log(f"trail pieces joined to the network: {len(pieces)} ({sum(line_length_m(c) for _, c in pieces) / 1609.344:.0f} mi); "
        f"road links: {len(roads)} ({sum(line_length_m(c) for c in roads):.0f} m)")
    link_scales = [1.0] * (n_plain + n_own_pieces) + [sc for _, _, sc in edge] + [1.0] * len(roads)
    net = network.build(trails, links, link_scales)
    log(f"network: {len(net['nodes'])} junctions, {len(net['edges'])} trail stretches")
    loops = combos.build(trails, net, sampler, parks, od.places, log=log,
                         trailheads=[c for c, _ in od.trailheads] + list(od.parking),
                         summits=[(c, n) for c, n, k in od.landmarks if n and k in ("peak", "viewpoint")],
                         named_starts=[(c, n) for c, n in od.trailheads if n] + [(c, n) for c, n in od.public_parking if n],
                         watch=region.get("watch_loops", []),
                         named_trailheads=[c for c, n in od.trailheads if n])
    junctions.add_junctions(trails)
    log("junctions:", sum(len(t["junctions"]) for t in trails), "on", sum(1 for t in trails if t["junctions"]), "trails")
    nt = len(trails)
    network_out = {"nodes": net["nodes"],
                   "connectors": [[[round(x, 6), round(y, 6)] for x, y in c] for c in links],
                   "connector_names": link_names,
                   "connector_eles": link_eles,
                   "edges": [[trails[ti]["id"] if ti < nt else f"c{ti - nt}", a0, a1, n0, n1, ln]
                             for ti, a0, a1, n0, n1, ln in net["edges"]]}
    for lp in loops:
        if any(w in lp["name"].lower() for w in ("soldier", "brins", "sugar")):
            log(f"loop: {lp['name']}: {lp['length_m'] / 1609.344:.2f} mi, gain {lp['gain_m'] * 3.28084:.0f} ft, "
                f"{lp['difficulty']}, stem {lp['combo']['stem_m']} m, cues {lp['junctions']}")
    for lp in loops:
        for a in lp.pop("_aliases", []):
            aliases.setdefault(a, lp["id"])   # a saved loop that was folded into this one still opens
        lp.pop("_steps", None)   # combo["edges"] stays: the app rebuilds the loop on the network from it
    starts = vias.candidate_starts(net, od.trailheads, od.public_parking, od.streets)
    # inferred starts for matching: public car parks by a trail and trail ends at a public road, on network nodes
    # (mapped trailheads are already in "trailheads"); the app ranks them below a mapped or named trailhead
    network_out["starts"] = [[n, k, nm] for n, (k, nm) in sorted(starts.items()) if k in ("parking", "road")]
    log("inferred starts:", sum(1 for s in network_out["starts"] if s[1] == "parking"), "parking,",
        sum(1 for s in network_out["starts"] if s[1] == "road"), "road ends")
    wet = vias.wet_edges(net, od.waterways, od.bridges, od.fords)
    found = vias.find(trails, net, od.landmarks, starts, extras.NEAR_BY_KIND, log=log, wet=wet)
    via_recs = combos.build_vias(found, trails, net, sampler, parks, od.places,
                                 named_starts=[(c, n) for c, n in od.trailheads if n] + [(c, n) for c, n in od.public_parking if n])
    # every suggested route and loop is checked the same way in every region; failures are dropped, not published
    park_pts_all = list(od.parking) + [c for c, _ in od.public_parking]
    park_tree = shapely.STRtree(shapely.points(np.array(park_pts_all))) if park_pts_all else None
    street_tree_all = shapely.STRtree([shapely.LineString(x) for x in od.streets if len(x) > 1]) if od.streets else None

    def drivable_at(c, park_m=300, street_m=50):
        p = shapely.Point(c)
        return bool((park_tree is not None and len(park_tree.query(p, predicate="dwithin", distance=park_m / 100_000.0)))
                    or (street_tree_all is not None and len(street_tree_all.query(p, predicate="dwithin", distance=street_m / 100_000.0))))

    # a start counts as reachable when a car park or street is close, or a mapped trailhead that is itself
    # by a car park or street is within 200 m (a trail's network start is often a short walk in from the road)
    good_th = [c for c, _ in od.trailheads if drivable_at(c)]
    th_tree = shapely.STRtree(shapely.points(np.array(good_th))) if good_th else None

    # walking distance on the trail network from the nearest road end, car park or trailhead by a road
    import heapq
    nodes_arr = np.array(net["nodes"], dtype=float)
    node_tree = shapely.STRtree(shapely.points(nodes_arr)) if len(nodes_arr) else None
    adj = {}
    for ti, a0, a1, n0, n1, ln in net["edges"]:
        adj.setdefault(n0, []).append((n1, ln)); adj.setdefault(n1, []).append((n0, ln))
    walk_in = {}
    heap = [(0.0, n) for n, (kind, _) in starts.items()
            if kind in ("parking", "road") or drivable_at(tuple(nodes_arr[n]))]
    heapq.heapify(heap)
    while heap:
        dist, n = heapq.heappop(heap)
        if n in walk_in or dist > WALK_IN_M:
            continue
        walk_in[n] = dist
        for m, ln in adj.get(n, ()):
            if m not in walk_in:
                heapq.heappush(heap, (dist + ln, m))

    def drivable(c):
        if drivable_at(c, 400, 100):
            return True
        if th_tree is not None and len(th_tree.query(shapely.Point(c), predicate="dwithin", distance=200 / 100_000.0)):
            return True
        if node_tree is None:
            return False
        i = node_tree.query_nearest(shapely.Point(c), max_distance=60 / 100_000.0)
        return len(i) > 0 and int(i[0]) in walk_in

    def street_gap(c):
        if street_tree_all is None:
            return float("inf")
        i = street_tree_all.nearest(shapely.Point(c))
        return round(shapely.Point(c).distance(street_tree_all.geometries[i]) * 100_000)

    node_deg = Counter()
    for ti, a0, a1, n0, n1, ln in net["edges"]:
        node_deg[n0] += 1; node_deg[n1] += 1

    def unnamed_end_m(steps):
        """Metres at the end of a route on unnamed paths (links that are not a mapped, named trail)."""
        m = 0.0
        for k, _ in reversed(steps):
            if net["edges"][k][0] < nt:
                break
            m += net["edges"][k][5]
        return m

    def dry_crossing_problem(steps):
        """A year-round creek crossed on an unnamed path with no bridge or ford mapped. A named trail that
        crosses the water itself is kept, with a label."""
        for k, _ in steps:
            if k in wet and net["edges"][k][0] >= nt and not wet[k][1]:
                return wet[k][0]
        return None

    def ends_at_trail_end(v):
        if v.get("_own_end"):
            return True
        if node_tree is None:
            return False
        i = node_tree.query_nearest(shapely.Point(tuple(v["coords"][-1])), max_distance=30 / 100_000.0)
        return len(i) > 0 and node_deg[int(i[0])] == 1

    removed = set(region.get("drop_routes", []))
    dropped = Counter()
    kept_vias, seen_steps = [], set()
    for v in via_recs:
        key = frozenset(k for k, _ in v["combo"]["edges"])
        reach = 800 if v.get("_own_end") else 400
        if v["name"] in removed:
            dropped["route: removed by hand"] += 1
        elif not drivable(v["start"]):
            dropped["route: no road or car park at the start"] += 1
        elif min(haversine_m(tuple(v["coords"][-1]), tuple(c)) for c in v.get("_to_coords", [v["coords"][-1]])) > reach:
            dropped["route: doesn't end at the place"] += 1
        elif unnamed_end_m(v["combo"]["edges"]) >= 1000:
            # the last kilometre or more on paths with no name: often a social trail (Humphreys Peak via Abineau)
            dropped["route: reaches the place on an unnamed path"] += 1
        elif dry_crossing_problem(v["combo"]["edges"]):
            dropped["route: crosses a year-round creek off the trails, no bridge"] += 1
        elif v.get("_to_kind") in ("peak", "volcano") and v.get("_to_coord") and \
                haversine_m(tuple(v["coords"][-1]), tuple(v["_to_coord"])) > 200 and \
                v["profile"][-1][1] < (top := float(sampler.profile([tuple(v["_to_coord"])])[0])) - 30 and \
                not ends_at_trail_end(v):
            # far from the summit point and more than 30 m (100 ft) below it, and not where a mapped trail ends
            dropped["route: ends below the summit"] += 1
        elif " via " in v["name"] and not any(network_short(p) in v["name"] for p in v["combo"]["parts"]):
            dropped["route: named for a trail it doesn't use"] += 1
        elif key in seen_steps:
            dropped["route: duplicate"] += 1
        else:
            seen_steps.add(key)
            if v.get("_to_kind") in ("peak", "volcano") and v.get("_to_coord") and \
                    haversine_m(tuple(v["coords"][-1]), tuple(v["_to_coord"])) > 200:
                below = float(sampler.profile([tuple(v["_to_coord"])])[0]) - v["profile"][-1][1]
                if below > 30:
                    v["end_note"] = (f"The mapped trail stops about {round(below * 3.28084, -1):.0f} ft below the top of "
                                     f"{v['via_to']}; this route ends there.")
            kept_vias.append(v)
    kept_loops = []
    for lp in loops:
        if not drivable(lp["start"]):
            dropped["loop: no road or car park at the start"] += 1
        elif dry_crossing_problem(lp["combo"]["edges"]):
            dropped["loop: crosses a year-round creek off the trails, no bridge"] += 1
        else:
            creek = next((wet[k] for k, _ in lp["combo"]["edges"] if k in wet), None)
            if creek:
                lp["wet_crossing"] = f"Crosses {creek[0]} at a ford" if creek[1] else f"Crosses {creek[0]}, no bridge mapped"
            kept_loops.append(lp)
    bad = [lp for lp in loops if lp not in kept_loops][:6]
    for lp in bad:
        log(f"check dropped loop: {lp['name']} ({lp.get('subtitle')}) start {lp['start']}, nearest street ~{street_gap(lp['start'])} m")
    for c, name in od.trailheads:
        if name and "soldier pass" in name.lower():
            log(f"start check at {name}: {'passes' if drivable(c) else 'fails'} "
                f"(street ~{street_gap(c)} m; walk-in limit {WALK_IN_M} m along trails)")
    total = len(via_recs) + len(loops)
    log(f"checks: kept {len(kept_vias)} of {len(via_recs)} suggested routes and {len(kept_loops)} of {len(loops)} loops; "
        f"dropped: {dict(dropped) or 'none'}")
    if total >= 20 and sum(dropped.values()) > region.get("max_drop_share", 0.4) * total and not os.environ.get("ALLOW_SHRINK"):
        log(f"STOP: the checks dropped {sum(dropped.values())} of {total} routes and loops, more than 40%. "
            "Something in this region's data is off; keeping the published data. Set ALLOW_SHRINK=1 to publish anyway.")
        sys.exit(3)
    via_recs, loops = kept_vias, kept_loops
    for v in via_recs:
        for k in ("_own_end", "_to_coords", "_to_kind", "_to_coord"):
            v.pop(k, None)
    vias.check(via_recs, region.get("via_checks", []), log=log)
    famous = ("cathedral", "devil", "bell rock", "soldier", "seven sacred", "birthing", "fay canyon", "vultee", "sugar loaf",
              "doe mountain", "bear mountain", "humphreys", "kachina", "subway", "boynton", "courthouse", "airport")
    for v in via_recs:
        if any(f in v["name"].lower() for f in famous):
            log(f"via: {v['name']}: {v['length_m'] / 1609.344:.2f} mi, gain {v['gain_m'] * 3.28084:.0f} ft, from {v['start']} "
                f"({v['subtitle']}), parts {v['combo']['parts']}, ends {v['coords'][-1]}{', ' + v['wet_crossing'] if v.get('wet_crossing') else ''}")
    loops = [t for t in loops if owned(t["start"])]
    via_recs = [t for t in via_recs if owned(t["start"])]
    trails = trails + loops + via_recs
    # loop and route ids are made from network positions, which repeat from one area square to the next
    pre = region.get("id_prefix")
    if pre:
        made = {t["id"]: pre + t["id"] for t in trails if t["source"] in ("combo", "via")}
        for t in trails:
            t["id"] = made.get(t["id"], t["id"])
            if t.get("combo", {}).get("spur_of"):
                t["combo"]["spur_of"] = made.get(t["combo"]["spur_of"], t["combo"]["spur_of"])
        renamed = {made.get(k, k): made.get(v, v) for k, v in aliases.items()}
        aliases.clear()
        aliases.update(renamed)
    # the same hike keeps its published id, so saved loops, reviews and hikes on the phone still find it
    try:
        prev_pub = keep_ids.published_bundle(region["id"], base=region.get("published_base"))
    except Exception as e:
        if not os.environ.get("ALLOW_ID_CHANGE"):
            log(f"STOP: the published data couldn't be read to keep ids the same ({e}); saved loops on the phone "
                "would lose their hikes. Set ALLOW_ID_CHANGE=1 to publish anyway.")
            sys.exit(3)
        prev_pub = None
    if prev_pub:
        keep_ids.apply(trails, prev_pub[0], aliases, network_out=network_out, old_aliases=prev_pub[1], log=log)
    extras.add_landmarks(trails, od.landmarks)
    extras.add_parking(trails, od.public_parking)
    extras.add_good_to_know(trails, od.way_info, od.facilities, log=log)
    extras.mark_side_trails(trails, od.landmarks, log=log)
    log(f"landmarks on side trails added to the trails they leave from: {extras.add_side_landmarks(trails, net, od.landmarks)}")
    t0 = time.time()
    grid = scenic.Grid(TerrainSampler, os.path.join(args.cache, "terrain12"), bbox)
    scenic.score_all(trails, grid, od.streets, log=log, streams=od.streams)
    trails = trim_loops(trails, log)
    log(f"scenic scoring took {time.time() - t0:.0f} s")
    ranked = sorted(trails, key=lambda t: -t["scenic"]["score"])
    def near(lon, lat, km):
        return lambda t: geo.haversine_m(t["start"], (lon, lat)) < km * 1000
    for label, test in (("Sedona", near(-111.7610, 34.8697, 15)), ("Flagstaff", near(-111.6513, 35.1983, 25))):
        top = [t for t in ranked if test(t) and t["source"] != "via"][:20]
        log(f"most scenic, {label}: " + " | ".join(f"{t['name']} ({t['length_m'] / 1609.344:.1f} mi, {t['scenic']['score']:.0f}: "
                                                   f"{'; '.join(t['scenic']['reasons'])})" for t in top))
    log(f"landmarks: {len(od.landmarks)} in OSM, {sum(len(t['landmarks']) for t in trails)} on "
        f"{sum(1 for t in trails if t['landmarks'])} trails; parking found for "
        f"{sum(1 for t in trails if t['parking'])} of {len(trails)} trails")

    by_park = {}
    for t in trails:
        if t["park_id"] and t["source"] != "via":   # suggested hikes to landmarks stay out of park lists
            by_park.setdefault(t["park_id"], []).append(t["id"])
    from . import parkinfo
    with_trails = [p for p in parks if p["id"] in by_park]
    log(f"park websites from Wikidata: {parkinfo.wikidata_websites(with_trails, log=log)}")
    park_recs = [park_record(p, by_park[p["id"]], km2(p["geom"])) for p in with_trails]
    # where a trail goes into a park from outside it ("check for a pass here")
    if with_trails:
        ptree = shapely.STRtree([p["geom"] for p in with_trails])
        n_cross = 0
        for t in trails:
            if t.get("source") in ("via", "combo") or len(t.get("coords", [])) < 2:
                continue
            hit = ptree.query(shapely.LineString(t["coords"]))
            cs = parkinfo.crossings(t, [with_trails[i] for i in hit])
            if cs:
                t["entries"] = cs
                n_cross += 1
        log(f"trails crossing into a park: {n_cross}")
    # who manages the land each trail starts on (USGS PAD-US, public domain)
    from . import padus
    land = padus.assign(trails, padus.load(region.get("state", ""), args.cache, grab, log=log))
    land_areas = padus.restricted(region.get("state", ""), args.cache, bbox, log=log, trails=trails)
    log(f"land managers at trail starts: {sorted(land.items(), key=lambda x: -x[1])[:15]}")
    # Forest Service fee, pass and permit notes at sites near our trails' starts
    fees = parkinfo.sites_near_trails(parkinfo.forest_sites(grab), trails)
    log(f"Forest Service sites with fee or pass notes near our trails: {len(fees)} "
        f"({sum(1 for f in fees if f.get('fee'))} say a fee is charged)")
    city_of = {t["id"]: t.get("city", "") for t in trails}
    for pr in park_recs:   # the town most of its trails are nearest to
        c = Counter(city_of.get(i, "") for i in pr["trail_ids"] if city_of.get(i))
        pr["city"] = c.most_common(1)[0][0] if c else ""
    park_recs.sort(key=lambda p: -len(p["trail_ids"]))
    log(f"parks with trails: {len(park_recs)}")

    trailheads = [{"name": n, "coord": [round(c[0], 6), round(c[1], 6)]} for c, n in od.trailheads
                  if bbox[0] <= c[0] <= bbox[2] and bbox[1] <= c[1] <= bbox[3]]
    # named places people walk to, for search and directions: [name, kind, lon, lat]
    inside = lambda c: bbox[0] <= c[0] <= bbox[2] and bbox[1] <= c[1] <= bbox[3]
    places_out = []
    # one hill mapped twice ("Sugarloaf" and "Sugar Loaf Summit" 200 m apart) is one place; same-name hills
    # far apart stay separate, and each carries its nearest town so they can be told apart
    def core_name(n):
        w = re.sub(r"[^a-z0-9 ]", " ", n.lower()).split()
        w = [x for x in w if x not in ("the", "summit", "mountain", "mount", "mt", "peak", "point", "butte", "hill")]
        return "".join(w)
    # campgrounds, mesas and named localities ("Havasupai Gardens", "Horseshoe Mesa") too: hikes turn around there
    extra_places = list(getattr(od, "named_areas", [])) + [(c, n, "locality") for c, n, k in od.places if k == "locality"]
    # hiking route relations as their own records, their from and to as places
    from . import relations
    route_recs = relations.records(getattr(od, "route_relations", []), inside)
    extra_places += relations.end_places(route_recs)
    log(f"route relations: {len(route_recs)} kept, {sum(1 for r in route_recs if 'line' in r)} with a line; "
        f"trail names from ways' other names: {relations.add_way_names(trails, getattr(od, 'way_aka', {}))}")
    # and USGS names (public domain) within 500 m of one of our trails, for what OpenStreetMap doesn't name
    # and USGS names (public domain) within ~500 m of one of our trails, for what OpenStreetMap doesn't name; a canyon
    # or creek is tested at its mouth and its head, and kept at whichever is nearer a trail
    from . import gnis
    gn = [g for g in gnis.load(region.get("state", "")) if inside((g[2], g[3])) or (g[5] and inside((g[5], g[6])))]
    gnis_near = []      # (coord, name, kind, gnis id)
    if gn and trails:
        line_tree = shapely.STRtree([shapely.LineString(t["coords"]) for t in trails if len(t.get("coords", [])) > 1])
        def hits(pts):
            h = line_tree.query(shapely.points(np.array(pts)), predicate="dwithin", distance=0.005)
            return set(h[0].tolist())
        near_main = hits([(g[2], g[3]) for g in gn])
        heads = [i for i, g in enumerate(gn) if g[1] in ("Valley", "Stream") and g[5]]
        near_head = {heads[j] for j in hits([(gn[i][5], gn[i][6]) for i in heads])} if heads else set()
        for i, g in enumerate(gn):
            if i in near_main:
                gnis_near.append(((g[2], g[3]), g[0], gnis.kind_for(g[1], g[0]), g[4]))
            elif i in near_head:
                gnis_near.append(((g[5], g[6]), g[0], gnis.kind_for(g[1], g[0]), g[4]))
        known = {re.sub(r"[^a-z0-9]", "", n.lower()) for _, n, _ in list(od.landmarks) + extra_places if n}
        added = [(c, n, k) for c, n, k, _ in gnis_near if re.sub(r"[^a-z0-9]", "", n.lower()) not in known]
        extra_places += added
        log(f"GNIS names near trails: {len(added)} new of {len(gnis_near)} near ({len(gn)} in the area); kinds "
            f"{Counter(k for _, _, k in added).most_common()}")
    if "npspoi" in extra_on and trails:
        try:
            pois = [x for x in sources.nps_pois(grab) if inside(x[0])]
            lt = shapely.STRtree([shapely.LineString(t["coords"]) for t in trails if len(t.get("coords", [])) > 1])
            near_poi = set(lt.query(shapely.points(np.array([x[0] for x in pois])), predicate="dwithin", distance=0.005)[0].tolist()) if pois else set()
            known = {re.sub(r"[^a-z0-9]", "", n.lower()) for _, n, _ in list(od.landmarks) + extra_places if n}
            add = [pois[i] for i in sorted(near_poi) if re.sub(r"[^a-z0-9]", "", pois[i][1].lower()) not in known]
            extra_places += add
            log(f"NPS points of interest: {len(add)} new of {len(near_poi)} near trails ({len(pois)} in the area); "
                f"kinds {Counter(k for _, _, k in add).most_common()}")
        except Exception as e:
            log(f"NPS points of interest failed: {e}")
    for c, n, kind in list(od.landmarks) + [(c, n, "trailhead") for c, n in od.trailheads] + extra_places:
        if not n or not inside(c):
            continue
        dup = next((p for p in places_out if p[1] == kind and core_name(p[0]) == core_name(n)
                    and haversine_m(c, (p[2], p[3])) < 1500), None)
        if dup is not None:
            if len(n) > len(dup[0]):   # keep the fuller name ("Sugar Loaf Summit" over "Sugarloaf")
                dup[0] = n
            continue
        places_out.append([n, kind, round(c[0], 6), round(c[1], 6), trails_mod.nearest_city(c, od.places)])
    # where to drive for each trailhead: its car park (300 m), or the trailhead itself on a road (50 m);
    # [] when neither, so the app never sends anyone to drive to a trailhead in the middle of the trails
    park_pts = [c for c in od.parking] + [c for c, _ in od.public_parking]
    street_tree = shapely.STRtree([shapely.LineString(x) for x in od.streets if len(x) > 1]) if od.streets else None
    undrivable = []
    for p in places_out:
        if p[1] != "trailhead":
            continue
        c = (p[2], p[3])
        near_p = min(park_pts, key=lambda q: haversine_m(q, c), default=None)
        if near_p is not None and haversine_m(near_p, c) <= 300:
            p.append([round(near_p[0], 6), round(near_p[1], 6)])
        elif street_tree is not None and len(street_tree.query(shapely.Point(c), predicate="dwithin", distance=50 / 100_000.0)):
            p.append([p[2], p[3]])
        else:
            p.append([])
            undrivable.append(p[0])
    log(f"trailheads with no road or car park near: {len(undrivable)}: {undrivable[:20]}")
    # each place USGS also names carries its GNIS id and USGS's variant names ("Indian Garden" for Havasupai
    # Gardens): [name, kind, lon, lat, near, drive, {"gnis": id, "aka": [...]}]
    if gnis_near:
        var = gnis.variants([g[3] for g in gnis_near])
        n_info = 0
        for c, n, k, gid in gnis_near:
            p = next((p for p in places_out if core_name(p[0]) == core_name(n) and haversine_m(c, (p[2], p[3])) < 1500), None)
            if p is None:
                continue
            while len(p) < 6:
                p.append("" if len(p) == 4 else [])
            info = {"gnis": gid}
            if var.get(gid):
                info["aka"] = [v for v in var[gid] if v != p[0]][:6]
            if len(p) == 6:
                p.append(info)
                n_info += 1
        log(f"places with a GNIS id: {n_info}; with variant names: "
            f"{sum(1 for p in places_out if len(p) > 6 and p[6].get('aka'))}")
    for p in places_out:
        if "sugar" in p[0].lower() or kind_watch(p):
            log("place:", p)
    log(f"places: {len(places_out)} named ({Counter(p[1] for p in places_out)})")

    named_dump = [r for r in od.debug_named if inside((r[2], r[3]))]
    os.makedirs(os.path.join(args.cache, "debug"), exist_ok=True)
    json.dump(named_dump, open(os.path.join(args.cache, "debug", f"{region['id']}-named-features.json"), "w"))
    log(f"named features dumped: {len(named_dump)}; landmark kinds: {Counter(k for _, _, k in od.landmarks)}")

    test_keys = {trails_mod.name_key(x["name"]) for x in region["test_trails"]}
    for t in trails:
        if t["key"] in test_keys:
            log("landmarks on", t["name"], t["landmarks"], "parking", t["parking"])
            log("junctions on", t["name"], f"({t['route_type']}, {t['one_way_m']:.0f} m one way):", t["junctions"])
    errors = validate(trails, region["test_trails"], min_trails=region.get("min_trails", 50))
    for t in region["test_trails"]:
        log("test trail:", t["name"], "->", next((f"{x['name']}: {x['length_m']/1609.344:.2f} mi ({x['length_m']:.0f} m), "
                                                   f"gain {x['gain_m']*3.28084:.0f} ft, {x['route_type']} [{x['route_kind']}], "
                                                   f"{x['difficulty']}, park {x['park_name']}, source {x['source']}"
                                                   for x in trails if x.get("_test") == t["name"]), "MISSING"),
            "| reference:", t.get("reference", "-"))
    log("parks:", sorted(p["name"] for p in parks)[:80])
    debug_names = {trails_mod.name_key(x["name"]) for x in region["test_trails"]} | {"little horse"}
    dbg = [{"name": t["name"], "id": t["id"], "route_type": t["route_type"], "coords": t["_raw"]}
           for t in trails if t["key"] in debug_names]
    os.makedirs(os.path.join(args.cache, "debug"), exist_ok=True)
    json.dump(dbg, open(os.path.join(args.cache, "debug", f"{region['id']}-test-trails.json"), "w"))
    for t in trails:
        t.pop("_test", None)
        t.pop("_raw", None)

    tile_meta = {}
    if not args.skip_tiles:
        tile_meta = build_tiles(args, region, sampler, trails, park_recs)

    padus.report(trails, places_out, land_areas, log=log)
    now = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    bundle = {
        "schema": 1,
        "region": {**{k: region[k] for k in ("id", "name", "bbox")}, "state": region.get("state", "")},
        "built_at": now,
        "sources": {
            "osm": "OpenStreetMap contributors, ODbL (Geofabrik extract)",
            "nps": f"NPS Public Trails ({len(nps)} segments)",
            "fees": "USDA Forest Service recreation sites (fees, passes, permits)",
            "websites": "Wikidata (CC0), where OpenStreetMap has no park website",
            "land": "USGS PAD-US 4.0 (public domain), land manager at each trail's start; tribal and closed land",
            "usfs": f"USDA Forest Service National Forest System Trails ({len(usfs)} segments)",
            "terrain": "USGS 3DEP via AWS Terrain Tiles",
            **extra_credits,
        },
        "trails": trails,
        "parks": park_recs,
        "trailheads": trailheads,
        "places": places_out,
        "aliases": aliases,
        "network": network_out,
        "routes": route_recs,
        "fees": fees,
        "land_areas": land_areas,
        "tiles": tile_meta,
    }
    raw = json.dumps(bundle, separators=(",", ":")).encode()
    rdir = os.path.join(data_dir, "regions")
    os.makedirs(rdir, exist_ok=True)
    with open(os.path.join(rdir, f"{region['id']}.json"), "wb") as f:
        f.write(raw)
    meta = {"id": region["id"], "name": region["name"], "bbox": region["bbox"], "built_at": now,
            "bundle": f"data/regions/{region['id']}.json", "bundle_bytes": len(raw),
            "bundle_sha1": hashlib.sha1(raw).hexdigest(), "trail_count": len(trails),
            "base_trail_count": sum(1 for t in trails if t.get("source") not in ("combo", "via")),
            "via_count": sum(1 for t in trails if t.get("source") == "via"),
            "park_count": len(park_recs)}
    json.dump(meta, open(os.path.join(rdir, f"{region['id']}.meta.json"), "w"), indent=1)
    log(f"bundle {len(raw)/1e6:.1f} MB for {len(trails)} trails ({len(raw)/max(1,len(trails))/1e3:.1f} KB per trail)")
    for p in park_recs[:30]:
        mb = f"{p['download_bytes']/1e6:.1f} MB" if p.get("download_bytes") else "too large for one download"
        log(f"park: {p['name']} | {p['designation']} | {len(p['trail_ids'])} trails | {p['area_km2']} km2 | {mb}")
    for t in trails:
        if t["key"] in {trails_mod.name_key(x["name"]) for x in region["test_trails"]} and t.get("download_bytes"):
            log(f"trail download: {t['name']} ({t['park_name']}) {t['download_bytes']/1e6:.2f} MB")
    if errors:
        for e in errors:
            log("VALIDATION FAILED:", e)
        sys.exit(1)
    log("validation passed")


def _sample_sizes(url_tmpl, bbox, zooms, per_zoom=6):
    from .elevation import _http_get
    out = {}
    for z in zooms:
        xs = list(tiles.tiles_for_bbox(bbox, z))
        sample = xs[:: max(1, len(xs) // per_zoom)][:per_zoom]
        n = []
        for x, y in sample:
            try:
                n.append(len(_http_get(url_tmpl.format(z=z, x=x, y=y))))
            except Exception as e:
                log("sample failed", z, x, y, e)
        if n:
            out[z] = sum(n) / len(n)
    return out


def build_tiles(args, region, sampler, trails, park_recs):
    from shapely.geometry import shape
    import requests
    out = args.out
    cont_dir = os.path.join(out, "tiles", "contours")
    log("contours")
    arr, x0, y0 = tiles.terrain_mosaic(sampler, region["bbox"], 13)
    lines = tiles.contour_lines(arr, x0, y0, 13, 40.0)
    csizes = tiles.write_contour_tiles(lines, 13, cont_dir, [11, 12, 13, 14], region["bbox"])
    log("contour tiles:", {z: len(v) for z, v in sorted(csizes.items())},
        f"{sum(sum(v) for v in csizes.values())/1e6:.1f} MB")
    from .elevation import TERRARIUM_URL
    tsz = _sample_sizes(TERRARIUM_URL, region["bbox"], range(8, 14))
    base = {}
    try:
        tj = requests.get("https://tiles.openfreemap.org/planet", timeout=30, headers=sources.UA).json()
        base = _sample_sizes(tj["tiles"][0], region["bbox"], range(8, 15))
    except Exception as e:
        log("OpenFreeMap sampling failed:", e)
    avg = {"base": base, "contours": {z: (sum(v) / len(v)) for z, v in csizes.items() if v}, "terrain": tsz}
    log("average tile bytes:", {k: {z: round(b) for z, b in v.items()} for k, v in avg.items()})
    dirs = {"contours": cont_dir}
    for t in trails:
        poly = LineString(t["coords"]).buffer(0.004)
        t["download_bytes"] = tiles.estimate_bytes(poly, dirs, range(11, 16), avg, 12)
    for p in park_recs:
        g = shape(p["outline"])
        n14 = sum(1 for _ in tiles.tiles_for_polygon(g, 14))
        if p["area_km2"] > 1500 or n14 > 2000:
            p["download_bytes"] = None  # too big for one download; use area downloads
            continue
        p["download_bytes"] = tiles.estimate_bytes(g.buffer(0.002), dirs, range(10, 16), avg, 12)
    return {"base_avg_bytes": {str(k): round(v) for k, v in avg["base"].items()},
            "contour_avg_bytes": {str(k): round(v) for k, v in avg["contours"].items()},
            "terrain_avg_bytes": {str(k): round(v) for k, v in avg["terrain"].items()}}


if __name__ == "__main__":
    main()
