"""Merge trails that are the same path listed twice, usually because one source spells the name
differently ("Solider Pass Trail" next to "Soldier Pass Trail", Dec 22 2026).

Two entries are the same trail when each line lies within NEAR_M of the other along at least
OVERLAP of its length and their lengths differ by under LEN_RATIO. Entries that only share part of
a path (a spur, a longer route that uses a trail) stay separate, so different trails with similar
names are kept. The kept entry takes the other names as `aka` (searchable), and the bundle maps the
dropped id to the kept one so anything saved under it still opens.
"""
from __future__ import annotations

import difflib
import math
import re
from typing import Dict, List, Tuple

import numpy as np
from shapely import STRtree
from shapely.geometry import LineString

NEAR_M = 25.0
OVERLAP = 0.95
LEN_RATIO = 0.10


def _norm(n: str) -> str:
    return re.sub(r"[^a-z0-9 ]", "", n.lower()).strip()


def _overlap(a: LineString, b: LineString, near: float = NEAR_M) -> float:
    n = max(2, int(a.length // 10))
    hits = sum(1 for i in range(n) if b.distance(a.interpolate(i / (n - 1), normalized=True)) <= near)
    return hits / n


def _score(t: dict, counts: Dict[str, int]) -> Tuple:
    """Which entry's name to keep: an official (Forest Service / Park Service) match first, then the
    spelling most other trails share (Soldier Pass Road, Soldier Pass Cave), then a name with a trail number."""
    off = t.get("official") or {}
    words = _norm(t["name"]).split()
    common = sum(counts.get(w, 0) for w in words) / max(1, len(words))
    return (1 if off.get("official_source") else 0, common, 1 if off.get("trail_no") else 0, -len(t["name"]))


def dedupe(trails: List[dict]) -> Tuple[List[dict], Dict[str, str], List[Tuple[str, str]]]:
    if not trails:
        return trails, {}, []
    lat0 = float(np.mean([t["start"][1] for t in trails]))
    kx, ky = 111_320.0 * math.cos(math.radians(lat0)), 110_540.0
    geoms = [LineString([(x * kx, y * ky) for x, y in t["coords"]]) for t in trails]
    counts: Dict[str, int] = {}
    for t in trails:
        for w in set(_norm(t["name"]).split()):
            counts[w] = counts.get(w, 0) + 1
    tree = STRtree(geoms)
    parent = list(range(len(trails)))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    for i, g in enumerate(geoms):
        for j in tree.query(g.buffer(NEAR_M)):
            j = int(j)
            if j <= i:
                continue
            h = geoms[j]
            if abs(g.length - h.length) > LEN_RATIO * max(g.length, h.length):
                continue
            if _overlap(g, h) >= OVERLAP and _overlap(h, g) >= OVERLAP:
                parent[find(j)] = find(i)
    groups: Dict[int, List[int]] = {}
    for i in range(len(trails)):
        groups.setdefault(find(i), []).append(i)
    keep, aliases, merged = [], {}, []
    for members in groups.values():
        if len(members) == 1:
            keep.append(trails[members[0]])
            continue
        best = max(members, key=lambda i: _score(trails[i], counts))
        kt = trails[best]
        aka = list(kt.get("aka") or [])
        for i in members:
            if i == best:
                continue
            o = trails[i]
            aliases[o["id"]] = kt["id"]
            if o["name"] != kt["name"] and o["name"] not in aka:
                aka.append(o["name"])
            merged.append((o["name"], kt["name"]))
        if aka:
            kt["aka"] = aka
        keep.append(kt)
    keep.sort(key=lambda t: t["name"])
    return keep, aliases, merged


def name_similarity(a: str, b: str) -> float:
    return difflib.SequenceMatcher(None, _norm(a), _norm(b)).ratio()
