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
