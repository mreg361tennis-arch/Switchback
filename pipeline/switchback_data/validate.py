"""Checks the build must pass: test trails exist with stats and continuous lines."""
from __future__ import annotations

from typing import List

from .geo import haversine_m
from .trails import name_key

MAX_GAP_M = 75.0  # straight runs longer than this are legitimate only after simplify; checked pre-simplify


def continuity_gaps(coords) -> List[float]:
    return [haversine_m(coords[i], coords[i + 1]) for i in range(len(coords) - 1)
            if haversine_m(coords[i], coords[i + 1]) > MAX_GAP_M]


def validate(trails, tests, min_trails: int = 50) -> List[str]:
    errors = []
    if len(trails) < min_trails:
        errors.append(f"only {len(trails)} trails built")
    for t in tests:
        k = name_key(t["name"])
        near = [x for x in trails if x["key"] == k and
                min(haversine_m(tuple(t["near"]), tuple(c)) for c in x["coords"]) <= t["within_m"]]
        if not near:
            errors.append(f"test trail missing: {t['name']}")
            continue
        x = min(near, key=lambda x: min(haversine_m(tuple(t["near"]), tuple(c)) for c in x["coords"]))
        x["_test"] = t["name"]
        if not (x["length_m"] > 100 and x["gain_m"] >= 0 and len(x["profile"]) >= 5):
            errors.append(f"{t['name']}: missing stats or profile")
        dropped = (x.get("official") or {}).get("dropped_m", 0) or 0
        if dropped > 0.2 * x["one_way_m"]:
            errors.append(f"{t['name']}: broken into pieces ({dropped:.0f} m of same-name trail left out)")
    for x in trails:
        if not x["coords"] or len(x["coords"]) < 2:
            errors.append(f"{x['name']}: empty line")
    return errors
