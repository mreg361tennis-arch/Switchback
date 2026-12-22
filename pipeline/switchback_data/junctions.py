"""Junctions along each trail's route, for turn-by-turn cues.

A junction is a place where another named trail (or another part of the same route, as on a
lollipop) meets the route. For each one we store how far along the route it is, the turn the
route takes there (degrees, + is right), and the names of the other trails. The app turns these
into cues in walking order, mirroring them for the way back on out-and-back hikes.
"""
from __future__ import annotations

import math
from typing import Dict, List, Sequence, Tuple

import numpy as np
import shapely
from shapely import STRtree

from .geo import resample

Coord = Tuple[float, float]

STEP_M = 5.0
NEAR_M = 8.0          # another trail this close to the route touches it
SHORT_RUN_M = 30.0    # contact shorter than this is a crossing; longer is a shared section
MERGE_M = 25.0        # junction events closer than this are one junction
END_GAP_M = 30.0      # no cues right at the trailhead or the end
SELF_GAP_M = 60.0     # parts of the route this far apart along it can meet (lollipops)


class Projector:
    """Equirectangular metres around a reference latitude; fine for one region."""

    def __init__(self, lat0: float):
        self.kx = 111_320.0 * math.cos(math.radians(lat0))
        self.ky = 110_540.0

    def __call__(self, coords: Sequence[Coord]) -> np.ndarray:
        a = np.asarray(coords, dtype=float)
        return np.column_stack([a[:, 0] * self.kx, a[:, 1] * self.ky])


def bearing(p: np.ndarray, q: np.ndarray) -> float:
    """Degrees clockwise from north, from p to q (projected metres)."""
    return math.degrees(math.atan2(q[0] - p[0], q[1] - p[1])) % 360


def turn_angle(xy: np.ndarray, i: int, back: int = 7, ahead: int = 7) -> float:
    """Route's turn at sample i: + right, - left, using about 35 m before and after."""
    n = len(xy)
    a, b = xy[max(0, i - back)], xy[max(0, i - 1)]
    c, d = xy[min(n - 1, i + 1)], xy[min(n - 1, i + ahead)]
    if np.hypot(*(b - a)) < 1 or np.hypot(*(d - c)) < 1:
        return 0.0
    t = bearing(c, d) - bearing(a, b)
    return (t + 180) % 360 - 180


def _runs(flags: np.ndarray) -> List[Tuple[int, int]]:
    out, start = [], None
    for i, f in enumerate(flags):
        if f and start is None:
            start = i
        elif not f and start is not None:
            out.append((start, i - 1)); start = None
    if start is not None:
        out.append((start, len(flags) - 1))
    return out


def junctions_for(route: Sequence[Coord], others: Sequence[Tuple[str, np.ndarray]],
                  proj: Projector) -> List[list]:
    """`others`: (name, projected line) of every other trail that comes near this route."""
    pts, dists = resample(route, STEP_M)
    if len(pts) < 4:
        return []
    xy = proj(pts)
    along = np.asarray(dists)
    total = along[-1]
    events: List[Tuple[float, str]] = []

    def add_runs(name: str, flags: np.ndarray):
        for s, e in _runs(flags):
            if along[e] - along[s] < SHORT_RUN_M:
                events.append(((along[s] + along[e]) / 2, name))
            else:
                events.append((along[s], name))
                events.append((along[e], name))

    pt_geoms = shapely.points(xy)
    for name, line in others:
        d = shapely.distance(pt_geoms, shapely.linestrings(line))
        add_runs(name, d <= NEAR_M)

    # the route meeting itself (the stem of a lollipop joining its loop)
    if len(xy) > 2 * SELF_GAP_M / STEP_M:
        tree = STRtree(pt_geoms)
        left, right = tree.query(pt_geoms, predicate="dwithin", distance=NEAR_M)
        far = np.abs(along[left] - along[right]) > SELF_GAP_M
        flags = np.zeros(len(xy), dtype=bool)
        flags[left[far]] = True
        add_runs("", flags)

    events = [(a, n) for a, n in events if END_GAP_M <= a <= total - END_GAP_M]
    events.sort()
    merged: List[Tuple[float, set]] = []
    for a, n in events:
        if merged and a - merged[-1][0] <= MERGE_M:
            merged[-1][1].add(n)
        else:
            merged.append((a, {n}))

    out = []
    for a, names in merged:
        i = int(round(a / STEP_M))
        i = max(0, min(len(xy) - 1, i))
        named = sorted(x for x in names if x)
        out.append([round(float(along[i]), 1), int(round(turn_angle(xy, i))), ", ".join(named)])
    return out


def add_junctions(trails: List[dict]) -> None:
    """Adds `junctions` to every trail, from the other trails' full geometry."""
    if not trails:
        return
    lat0 = float(np.mean([t["start"][1] for t in trails]))
    proj = Projector(lat0)
    lines = [proj(t["_raw"]) for t in trails]
    geoms = [shapely.linestrings(l) for l in lines]
    tree = STRtree(geoms)
    for i, t in enumerate(trails):
        near = tree.query(geoms[i], predicate="dwithin", distance=NEAR_M)
        others = []
        for j in near:
            j = int(j)
            if j == i or trails[j]["name"] == t["name"] and trails[j]["key"] == t["key"]:
                continue
            others.append((trails[j]["name"], lines[j]))
        t["junctions"] = junctions_for(t["_raw"], others, proj)
