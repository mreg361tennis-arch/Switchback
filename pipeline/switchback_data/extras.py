"""Landmarks along each trail and the public parking that serves its trailhead.

Landmarks are OSM viewpoints, named peaks, springs, waterfalls and arches within NEAR_M of the
route. Each is stored as [along_m, kind, name or "", lon, lat] in walking order, so the trail
page can list them and the map can pin them offline. Parking is the nearest public car park
within PARK_M of the trail's start: {"name", "coord", "dist_m"}; the app's Drive to trailhead
button sends this point to Apple or Google Maps.
"""
from __future__ import annotations

from typing import List, Optional, Sequence, Tuple

import numpy as np
import shapely
from shapely import STRtree

from .junctions import Projector

Coord = Tuple[float, float]

NEAR_M = 150.0       # landmark this close to the route counts as on the trail
PEAK_NEAR_M = 300.0  # a summit trail often stops short of the mapped peak point
# big or off-path features: a cave or pool sits up a short side path, a named rock is seen from the trail
NEAR_BY_KIND = {"peak": PEAK_NEAR_M, "rock": 400.0, "cave": 300.0, "pool": 300.0, "sinkhole": 250.0,
                "historic": 250.0, "attraction": 250.0, "saddle": 200.0}
PARK_M = 500.0       # parking this close to the start serves the trailhead
MAX_LANDMARKS = 15


def _project_along(line_xy: np.ndarray, p: np.ndarray) -> Tuple[float, float]:
    """(distance from the line, distance along it) for point p, in metres."""
    a, b = line_xy[:-1], line_xy[1:]
    ab = b - a
    seg = np.hypot(ab[:, 0], ab[:, 1])
    seg[seg == 0] = 1e-9
    t = np.clip(((p - a) * ab).sum(1) / seg ** 2, 0, 1)
    proj = a + ab * t[:, None]
    d = np.hypot(*(proj - p).T)
    i = int(np.argmin(d))
    cum = np.concatenate([[0.0], np.cumsum(seg)])
    return float(d[i]), float(cum[i] + t[i] * seg[i])


def landmarks_for(route: Sequence[Coord], cands: Sequence[Tuple[Coord, Optional[str], str]],
                  proj: Projector) -> List[list]:
    if len(route) < 2:
        return []
    xy = proj(route)
    out = []
    for c, name, kind in cands:
        d, along = _project_along(xy, proj([c])[0])
        if d <= NEAR_BY_KIND.get(kind, NEAR_M):
            out.append([round(along, 1), kind, name or "", round(c[0], 6), round(c[1], 6), d])
    # nameless duplicates of the same kind within 40 m (two viewpoint nodes on one ledge)
    out.sort(key=lambda r: (r[0], r[5]))
    kept: List[list] = []
    for r in out:
        if any(k[1] == r[1] and abs(k[0] - r[0]) < 40 and (not r[2] or k[2] == r[2]) for k in kept):
            continue
        kept.append(r)
    # keep named ones first if there are too many
    if len(kept) > MAX_LANDMARKS:
        ranked = sorted(kept, key=lambda r: (r[2] == "", r[5]))[:MAX_LANDMARKS]
        kept = sorted(ranked, key=lambda r: r[0])
    return [r[:5] for r in kept]


def add_landmarks(trails: List[dict], landmarks: Sequence[Tuple[Coord, Optional[str], str]]) -> None:
    if not trails:
        return
    lat0 = float(np.mean([t["start"][1] for t in trails]))
    proj = Projector(lat0)
    pts = [shapely.Point(c) for c, _, _ in landmarks]
    tree = STRtree(pts) if pts else None
    pad = max(NEAR_BY_KIND.values()) / 90_000.0
    for t in trails:
        route = t.get("_raw") or t["coords"]
        if tree is None:
            t["landmarks"] = []
            continue
        x0, y0, x1, y1 = shapely.LineString(route).bounds
        idx = tree.query(shapely.box(x0 - pad, y0 - pad, x1 + pad, y1 + pad))
        t["landmarks"] = landmarks_for(route, [landmarks[i] for i in idx], proj)


def add_parking(trails: List[dict], parking: Sequence[Tuple[Coord, Optional[str]]]) -> None:
    if not trails:
        return
    lat0 = float(np.mean([t["start"][1] for t in trails]))
    proj = Projector(lat0)
    if not parking:
        for t in trails:
            t["parking"] = None
        return
    pxy = proj([c for c, _ in parking])
    for t in trails:
        s = proj([t["start"]])[0]
        d = np.hypot(*(pxy - s).T)
        i = int(np.argmin(d))
        if d[i] <= PARK_M:
            c, name = parking[i]
            t["parking"] = {"name": name or "", "coord": [round(c[0], 6), round(c[1], 6)],
                            "dist_m": round(float(d[i]))}
        else:
            t["parking"] = None


SIDE_NEAR_M = 60.0     # the landmark is on the side trail
SIDE_MAX_M = 900.0     # and this close along it to where the side trail leaves
SIDE_KINDS = {"cave", "pool", "sinkhole", "historic", "attraction", "viewpoint", "peak", "arch", "waterfall", "spring", "rock"}


def add_side_landmarks(trails: List[dict], net: dict, landmarks: Sequence[Tuple[Coord, Optional[str], str]]) -> int:
    """A named landmark on a short side trail (Soldier Pass Cave, on the Soldier Pass Cave Trail) also shows on
    the trail the side trail leaves from, at the junction, as [along, kind, name, lon, lat, "via <side trail>"].
    Distance is walked along the side trail, not measured in a straight line. Returns how many were added."""
    nt = net.get("n_trails", len(trails))
    if not landmarks or not nt:
        return 0
    lat0 = float(np.mean([t["start"][1] for t in trails[:nt]]))
    proj = Projector(lat0)
    lines = [shapely.LineString(t["coords"]) for t in trails[:nt]]
    tree = STRtree(lines)
    at_node = {}   # node -> [(trail index, along)]
    for ti, a0, a1, n0, n1, ln in net["edges"]:
        if ti < nt:
            at_node.setdefault(n0, []).append((ti, a0))
            at_node.setdefault(n1, []).append((ti, a1))
    nodes_on = {}
    for n, lst in at_node.items():
        for ti, a in lst:
            nodes_on.setdefault(ti, []).append((a, n))
    added = 0
    pad = SIDE_NEAR_M / 90_000.0
    for c, name, kind in landmarks:
        if not name or kind not in SIDE_KINDS:
            continue
        for si in tree.query(shapely.box(c[0] - pad, c[1] - pad, c[0] + pad, c[1] + pad)):
            si = int(si)
            d, along = _project_along(proj(trails[si]["coords"]), proj([c])[0])
            if d > SIDE_NEAR_M:
                continue
            for a, n in nodes_on.get(si, []):
                if abs(a - along) > SIDE_MAX_M:
                    continue
                for ti, ta in at_node.get(n, []):
                    if ti == si or trails[ti]["name"] == trails[si]["name"]:
                        continue
                    marks = trails[ti].setdefault("landmarks", [])
                    if any(m[2] == name for m in marks) or len(marks) >= MAX_LANDMARKS:
                        continue
                    marks.append([round(ta, 1), kind, name, round(c[0], 6), round(c[1], 6), f"via {trails[si]['name']}"])
                    marks.sort(key=lambda m: m[0])
                    added += 1
    return added


SURFACE_WORDS = {"ground": "dirt", "dirt": "dirt", "earth": "dirt", "compacted": "packed gravel", "fine_gravel": "fine gravel",
                 "gravel": "gravel", "rock": "rock", "pebblestone": "gravel", "sand": "sand", "paved": "paved",
                 "asphalt": "paved", "concrete": "paved", "wood": "boardwalk", "unpaved": "unpaved", "grass": "grass"}
DOG_WORDS = {"yes": "Allowed", "leashed": "On a leash", "no": "Not allowed", "unleashed": "Allowed off leash"}


def add_good_to_know(trails, way_info, facilities, log=print) -> None:
    """t["info"]: what OpenStreetMap records about a trail, only what is tagged (a missing tag is never read
    as "no"). From the trail's own ways: surface (when one kind covers 60% of the length), dogs, wheelchair
    and a fee; from points within 200 m of the start: toilets, drinking water and a fee or pass."""
    from collections import Counter, defaultdict
    from .geo import haversine_m
    counts = Counter()
    grid = defaultdict(list)
    for c, k, v in facilities:
        grid[(int(c[0] * 200), int(c[1] * 200))].append((c, k, v))
    for t in trails:
        info = {}
        if t.get("source") not in ("combo", "via"):
            ways = way_info.get(t["name"], [])
            total = sum(L for _, L in ways) or 1.0
            surf = Counter()
            for tags, L in ways:
                if tags.get("surface"):
                    surf[SURFACE_WORDS.get(tags["surface"], tags["surface"].replace("_", " "))] += L
            if surf:
                top, L = surf.most_common(1)[0]
                if L >= 0.6 * total:
                    info["surface"] = top
            for key, out, words in (("dog", "dogs", DOG_WORDS), ("wheelchair", "wheelchair", {"yes": "Yes", "limited": "Limited", "no": "No"})):
                vals = Counter()
                for tags, L in ways:
                    if tags.get(key) in words:
                        vals[words[tags[key]]] += L
                if vals:
                    info[out] = vals.most_common(1)[0][0]
            if any(tags.get("fee") == "yes" for tags, _ in ways):
                info["fee"] = "yes"
        sx, sy = t["start"]
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for c, k, v in grid.get((int(sx * 200) + dx, int(sy * 200) + dy), []):
                    if haversine_m(c, (sx, sy)) <= 200:
                        if k == "fee" and v in ("yes", "no"):
                            info.setdefault("fee", v)
                        elif k in ("toilets", "water") and v in ("yes", "no"):
                            info.setdefault(k, v)
        if info:
            t["info"] = info
            counts.update(info.keys())
    plain = [t for t in trails if t.get("source") not in ("combo", "via")]
    log(f"good to know, of {len(plain)} trails: " + ", ".join(
        f"{k} {sum(1 for t in plain if k in t.get('info', {}))}" for k in ("surface", "dogs", "wheelchair", "fee", "toilets", "water")))


def mark_side_trails(trails, landmarks, log=print) -> int:
    """t["side_to"]: a short trail named for a landmark that ends at it ("Soldier Pass Cave Trail" ends at
    Soldier Pass Cave), so the app can say it is a side trail to that place, not the place itself."""
    from .geo import haversine_m
    from .vias import _core
    by_core = {}
    for c, n, k in landmarks:
        if n and _core(n):
            by_core.setdefault(_core(n), []).append((c, n))
    count = 0
    for t in trails:
        # a short trail off another one: at most 700 m each way (the cave spur, the arch spur), not the main trail
        if t.get("source") in ("combo", "via") or t.get("one_way_m", t.get("length_m", 1e9)) > 700:
            continue
        marks = by_core.get(_core(t["name"]))
        if not marks:
            continue
        ends = [tuple(t["coords"][0]), tuple(t["coords"][-1])]
        hit = next((n for c, n in marks for e in ends if haversine_m(c, e) <= 200 and n.lower() != t["name"].lower()), None)
        if hit:
            t["side_to"] = hit
            count += 1
    log(f"trails named for the place they lead to: {count}")
    return count
