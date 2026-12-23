"""How worth doing and how scenic a trail or loop is, from data we already have. No hand-picked boosts.

Three parts, each 0..1, computed the same way for every trail and loop:

views     What you see along the way. Every ~200 m along the route, 16 sight lines run out 5 km over a coarse
          elevation grid (USGS 3DEP via AWS terrain tiles, zoom 12, ~30 m pixels). A cell counts as seen when
          nothing nearer rises above the line of sight. Seen terrain is weighted by distance zone, near more than
          far (0-1.5 km 0.64, 1.5-5 km 0.36; after Schirpke et al., Ecological Indicators 2016, who found the near
          zone carried most of the weight in hikers' ratings of views), then by how varied it is (relief of what
          is seen), so a canyon rim beats a flat plain with the same open horizon. Bare-ground elevation ignores
          trees, so a forest walk can score higher than it looks; that is a known limit.
landmarks Named sights on or just off the route, weighted by kind (arch, waterfall, cave, pool high, one arch or waterfall about fills it; spring,
          saddle low), each extra one worth less (x0.7), and divided by length so a 13-mile loop doesn't win by
          collecting.
built     Share of the route within 120 m of a street or road: subtracted, so city loops drop.

canyon    Walls rising on both sides within 600 m (the lower of each opposite pair of sight lines, best pair):
          a canyon floor sees little far terrain but is scenery in itself, so views = max(open views, 0.9 x canyon).
water     Share of the route within 60 m of a named, year-round creek or river: adds to landmarks ("Along Oak Creek").
length    A stub is part of a hike, not one: x (0.6 + 0.4 x min(1, miles / 2)).
score = 100 x (0.6 views + 0.4 landmarks) x (1 - 0.6 built) x length. Only the reasons are shown in the app
("Wide views · Passes Seven Sacred Pools"), never the number: it is a ranking aid, not a rating.
"""
from __future__ import annotations

import math
from typing import Dict, List, Sequence, Tuple

import numpy as np
import shapely
from shapely import STRtree

from .geo import Coord, line_length_m, resample, tile_xy

ZOOM = 12
STEP_M = 200.0
AZIMUTHS = 16
RAY_M = 5000.0
RAY_STEP_M = 60.0
EYE_M = 1.7
NEAR_M = 1500.0

KIND_WEIGHT = {"arch": 3.0, "waterfall": 3.0, "cave": 2.5, "pool": 2.5, "viewpoint": 2.0, "peak": 2.0,
               "attraction": 1.5, "sinkhole": 1.5, "rock": 1.5, "historic": 1.0, "spring": 0.7, "saddle": 0.5}
KIND_WORD = {"arch": "an arch", "waterfall": "a waterfall", "cave": "a cave", "pool": "pools", "viewpoint": "a viewpoint",
             "peak": "a summit", "attraction": "a sight", "sinkhole": "a sinkhole", "rock": "rock formations",
             "historic": "ruins", "spring": "a spring", "saddle": "a pass"}


class Grid:
    """A mosaic of terrarium tiles covering the region at ZOOM, sampled by nearest pixel."""

    def __init__(self, sampler_cls, cache_dir: str, bbox: Sequence[float], pad_m: float = RAY_M + 500):
        s = sampler_cls(cache_dir, zoom=ZOOM)
        lat0 = (bbox[1] + bbox[3]) / 2
        dlon = pad_m / (111_320 * math.cos(math.radians(lat0)))
        dlat = pad_m / 110_540
        x0, y1 = tile_xy(bbox[0] - dlon, bbox[1] - dlat, ZOOM)
        x1, y0 = tile_xy(bbox[2] + dlon, bbox[3] + dlat, ZOOM)
        self.tx0, self.ty0 = int(x0), int(y0)
        tx1, ty1 = int(x1), int(y1)
        rows = []
        for ty in range(self.ty0, ty1 + 1):
            rows.append(np.concatenate([s._tile(tx, ty) for tx in range(self.tx0, tx1 + 1)], axis=1))
        self.z = np.vstack(rows).astype(np.float32)
        self.tiles = (tx1 - self.tx0 + 1) * (ty1 - self.ty0 + 1)

    def at(self, lon: np.ndarray, lat: np.ndarray) -> np.ndarray:
        n = 2 ** ZOOM
        gx = (lon + 180.0) / 360.0 * n
        lat_r = np.radians(lat)
        gy = (1.0 - np.arcsinh(np.tan(lat_r)) / math.pi) / 2.0 * n
        px = np.clip(((gx - self.tx0) * 256).astype(np.int64), 0, self.z.shape[1] - 1)
        py = np.clip(((gy - self.ty0) * 256).astype(np.int64), 0, self.z.shape[0] - 1)
        return self.z[py, px]


WALL_M = 600.0
WALL_FULL_M = 150.0


def view_scores(grid: Grid, pts: np.ndarray):
    """(0..1 view score, 0..1 canyon score) for each [lon, lat] point."""
    if len(pts) == 0:
        return np.zeros(0), np.zeros(0)
    lat0 = float(np.mean(pts[:, 1]))
    kx, ky = 111_320 * math.cos(math.radians(lat0)), 110_540.0
    dists = np.arange(RAY_STEP_M, RAY_M + 1, RAY_STEP_M)                       # (D,)
    az = np.radians(np.arange(AZIMUTHS) * 360.0 / AZIMUTHS)                    # (A,)
    dx = np.sin(az)[:, None] * dists[None, :] / kx                             # (A, D) degrees
    dy = np.cos(az)[:, None] * dists[None, :] / ky
    out = np.zeros(len(pts))
    canyon = np.zeros(len(pts))
    wall_d = dists <= WALL_M
    half = AZIMUTHS // 2
    zone_w = np.where(dists <= NEAR_M, 0.64 / (dists <= NEAR_M).sum(), 0.36 / (dists > NEAR_M).sum())
    for i0 in range(0, len(pts), 2000):
        P = pts[i0:i0 + 2000]
        z0 = grid.at(P[:, 0], P[:, 1]) + EYE_M                                  # (N,)
        lon = P[:, 0][:, None, None] + dx[None]
        lat = P[:, 1][:, None, None] + dy[None]
        z = grid.at(lon, lat)                                                   # (N, A, D)
        ang = (z - z0[:, None, None]) / dists[None, None, :]                   # tangent of the sight angle
        horizon = np.maximum.accumulate(ang, axis=2)
        seen = ang >= horizon - 1e-6                                            # nothing nearer rises above it
        frac = (seen * zone_w[None, None, :]).sum(axis=2).mean(axis=1)          # weighted share seen, 0..1
        zs = np.where(seen, z, np.nan)
        relief = np.nanstd(zs.reshape(len(P), -1), axis=1)                      # variety of what is seen, m
        out[i0:i0 + len(P)] = np.clip(0.55 * np.clip(frac / 0.35, 0, 1) + 0.45 * np.clip(relief / 180.0, 0, 1), 0, 1)
        rise = (z[:, :, wall_d].max(axis=2) - z0[:, None])                      # (N, A) highest wall each way
        pair = np.minimum(rise[:, :half], rise[:, half:])                       # both sides of a line
        canyon[i0:i0 + len(P)] = np.clip(pair.max(axis=1) / WALL_FULL_M, 0, 1)
    return out, canyon


def landmark_score(marks: Sequence[list], length_m: float) -> float:
    ws = sorted((KIND_WEIGHT.get(m[1], 0.5) * (1.0 if m[2] else 0.4) for m in marks), reverse=True)
    total = sum(w * 0.7 ** i for i, w in enumerate(ws))
    miles = max(0.5, length_m / 1609.344)
    return min(1.0, total / (3.0 * (1 + 0.12 * miles)))


def score_all(trails: List[dict], grid: Grid, streets: Sequence[List[Coord]], log=print,
              streams: Sequence[Tuple[str, List[Coord]]] = ()) -> None:
    """Adds t["scenic"] = {"score": 0..100, "reasons": [...]} to every trail and loop."""
    if not trails:
        return   # an area square with no trails
    # sample points, shared through a 100 m cache key so loops reuse their trails' points
    keys: Dict[Tuple[int, int], int] = {}
    pts: List[Coord] = []
    per_trail: List[List[int]] = []
    for t in trails:
        line = t.get("_raw") or t["coords"]
        if len(line) < 2:
            per_trail.append([]); continue
        rs, _ = resample(line, STEP_M)
        idx = []
        for lon, lat in rs:
            k = (int(lon * 1100), int(lat * 1100))
            if k not in keys:
                keys[k] = len(pts); pts.append((lon, lat))
            idx.append(keys[k])
        per_trail.append(idx)
    views, canyon = view_scores(grid, np.array(pts, dtype=np.float64))
    # named creeks: which points are within 60 m of one, and its name
    stream_name = [None] * len(pts)
    sl = [(n, shapely.LineString(c)) for n, c in streams if len(c) > 1]
    if sl:
        stree = STRtree([g for _, g in sl])
        hit = stree.query(shapely.points(np.array(pts)), predicate="dwithin", distance=60.0 / 100_000.0)
        for pi, gi in zip(hit[0], hit[1]):
            stream_name[pi] = sl[gi][0]
    # roads and houses: share of each route's points within 120 m of a street
    near_street = np.zeros(len(pts), dtype=bool)
    if streets:
        geoms = [shapely.LineString(s) for s in streets if len(s) > 1]
        tree = STRtree(geoms)
        P = shapely.points(np.array(pts))
        hit = tree.query(P, predicate="dwithin", distance=120.0 / 100_000.0)
        near_street[np.unique(hit[0])] = True
    vals = []
    for t, idx in zip(trails, per_trail):
        if not idx:
            t["scenic"] = {"score": 0, "reasons": []}; continue
        v_open = float(np.mean(views[idx]))
        cy = float(np.mean(canyon[idx]))
        v = max(v_open, 0.9 * cy)
        length_m = t.get("length_m", line_length_m(t["coords"]))
        lm = landmark_score(t.get("landmarks") or [], length_m)
        names = [stream_name[i] for i in idx if stream_name[i]]
        water = len(names) / len(idx)
        if water >= 0.25:
            lm = min(1.0, lm + 0.35 * min(1.0, water / 0.5))
        built = float(np.mean(near_street[idx]))
        miles = length_m / 1609.344
        sc = 100.0 * (0.6 * v + 0.4 * lm) * (1 - 0.6 * built) * (0.6 + 0.4 * min(1.0, miles / 2.0))
        creek = max(set(names), key=names.count) if water >= 0.25 else None
        t["scenic"] = {"score": round(sc, 1), "_v": v_open, "_cy": cy, "_lm": lm, "_built": built, "_creek": creek}
        vals.append(v_open)
    hi = float(np.percentile(vals, 75)) if vals else 1.0
    mid = float(np.percentile(vals, 45)) if vals else 1.0
    for t in trails:
        s = t["scenic"]
        if "_v" not in s:
            continue
        reasons = []
        if s["_v"] >= hi:
            reasons.append("Wide views")
        elif s["_cy"] >= 0.6:
            reasons.append("Canyon walls")
        elif s["_v"] >= mid:
            reasons.append("Some views")
        if s["_creek"]:
            reasons.append("Along " + s["_creek"])
        named = sorted((m for m in (t.get("landmarks") or []) if m[2]),
                       key=lambda m: -KIND_WEIGHT.get(m[1], 0.5))
        if named:
            reasons.append("Passes " + " and ".join(m[2] for m in named[:2]))
        elif t.get("landmarks"):
            reasons.append("Passes " + KIND_WORD.get(t["landmarks"][0][1], "a landmark"))
        if s["_built"] >= 0.5:
            reasons.append("Mostly near streets")
        t["scenic"] = {"score": s["score"], "reasons": reasons}
    log(f"scenic: {len(pts)} view points over {grid.tiles} terrain tiles; views 75th percentile {hi:.2f}")
