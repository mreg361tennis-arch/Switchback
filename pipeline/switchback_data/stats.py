"""Trail statistics: route type, difficulty, time."""
from __future__ import annotations

import math
from typing import Dict

M_PER_MI = 1609.344
FT_PER_M = 3.28084


def shenandoah_rating(gain_ft: float, miles: float) -> float:
    """NPS Shenandoah method: sqrt(elevation gain ft x 2 x distance mi)."""
    return math.sqrt(max(0.0, gain_ft) * 2 * max(0.0, miles))


def difficulty(gain_m: float, length_m: float) -> str:
    """Easy below 50, Moderate 50-100, Hard above 100 (Shenandoah bands, merged)."""
    r = shenandoah_rating(gain_m * FT_PER_M, length_m / M_PER_MI)
    if r < 50:
        return "easy"
    if r <= 100:
        return "moderate"
    return "hard"


HIKING_MPH = 2.0


def estimated_minutes(length_m: float, gain_m: float) -> int:
    """Naismith's rule at a hiking pace: 2 mph plus 30 minutes per 1,000 ft of climbing.
    (3 mph and Tobler's 6 km/h are walking speeds on easy ground, too fast for trails with stops.)"""
    miles = length_m / M_PER_MI
    hours = miles / HIKING_MPH + (gain_m * FT_PER_M) / 1000.0 * 0.5
    return int(round(hours * 60))


def tobler_minutes(dists, eles, reverse=False) -> float:
    """Walking time from Tobler's hiking function, 6 km/h x exp(-3.5 |slope + 0.05|),
    applied to each step of the elevation profile, so steep stairs count as slow."""
    pts = list(zip(dists, eles))
    if reverse:
        total = dists[-1]
        pts = [(total - d, e) for d, e in reversed(pts)]
    t = 0.0
    for (d0, e0), (d1, e1) in zip(pts, pts[1:]):
        dx = abs(d1 - d0)
        if dx <= 0:
            continue
        slope = (e1 - e0) / dx
        kmh = 6.0 * math.exp(-3.5 * abs(slope + 0.05))
        t += dx / 1000.0 / kmh * 60
    return t


def max_sustained_grade(dists, eles, window_m: float = 150.0) -> float:
    """Steepest average grade over any stretch of window_m (up or down)."""
    best, j = 0.0, 0
    for i in range(len(dists)):
        while j < len(dists) - 1 and dists[j] - dists[i] < window_m:
            j += 1
        span = dists[j] - dists[i]
        if span >= window_m * 0.9:
            best = max(best, abs(eles[j] - eles[i]) / span)
    return best


def route_type(start_end_gap_m: float, length_m: float) -> str:
    if start_end_gap_m <= max(60.0, 0.02 * length_m):
        return "loop"
    return "out_and_back"


LEVELS = ["easy", "moderate", "hard"]
STEEP_GRADE = 0.15       # easy -> moderate
VERY_STEEP_GRADE = 0.25  # moderate -> hard


def slope_factor(dists, eles) -> float:
    """Length along the slope over flat length, from the 10 m profile (smoothed elevations, so model noise adds nothing):
    about 1.005 at a steady 10% grade, 1.011 at 15%. A hike's distance is walked on the slope, not on the map."""
    if not dists or len(dists) < 2 or not eles or len(eles) != len(dists):
        return 1.0
    flat = dists[-1] - dists[0]
    if flat <= 0:
        return 1.0
    walk = sum(math.hypot(d1 - d0, e1 - e0) for d0, d1, e0, e1 in zip(dists, dists[1:], eles, eles[1:]))
    return max(1.0, walk / flat)


def summarize(one_way_m: float, gain_m: float, loss_m: float, rtype: str, dists=None, eles=None) -> Dict:
    """For out-and-back trails the hike is there and back, like AllTrails lists it.
    Difficulty: Shenandoah rating; easy becomes moderate when any 150 m stretch averages 15% or steeper,
    moderate becomes hard at 25%.
    Time: Naismith at a hiking pace, 2 mph plus 30 minutes per 1,000 ft of climbing."""
    if rtype == "out_and_back":
        hike_m = one_way_m * 2
        hike_gain = gain_m + loss_m
    else:
        hike_m = one_way_m
        hike_gain = gain_m
    level = difficulty(hike_gain, hike_m)
    steep = 0.0
    if dists and eles and len(dists) > 2:
        steep = max_sustained_grade(dists, eles)
        if steep >= STEEP_GRADE and level == "easy":
            level = "moderate"
        elif steep >= VERY_STEEP_GRADE and level == "moderate":
            level = "hard"
    minutes = estimated_minutes(hike_m, hike_gain)
    return {
        "length_m": round(hike_m, 1),
        "one_way_m": round(one_way_m, 1),
        "gain_m": round(hike_gain, 1),
        "difficulty": level,
        "minutes": minutes,
        "route_type": rtype,
        "max_grade": round(steep, 3),
    }
