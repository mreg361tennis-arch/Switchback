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


def estimated_minutes(length_m: float, gain_m: float) -> int:
    """Naismith-style: 3 mph on the flat plus 30 minutes per 1,000 ft of climbing."""
    miles = length_m / M_PER_MI
    hours = miles / 3.0 + (gain_m * FT_PER_M) / 1000.0 * 0.5
    return int(round(hours * 60))


def route_type(start_end_gap_m: float, length_m: float) -> str:
    if start_end_gap_m <= max(60.0, 0.02 * length_m):
        return "loop"
    return "out_and_back"


def summarize(one_way_m: float, gain_m: float, loss_m: float, rtype: str) -> Dict:
    """For out-and-back trails the hike is there and back, like AllTrails lists it."""
    if rtype == "out_and_back":
        hike_m = one_way_m * 2
        hike_gain = gain_m + loss_m
    else:
        hike_m = one_way_m
        hike_gain = gain_m
    return {
        "length_m": round(hike_m, 1),
        "one_way_m": round(one_way_m, 1),
        "gain_m": round(hike_gain, 1),
        "difficulty": difficulty(hike_gain, hike_m),
        "minutes": estimated_minutes(hike_m, hike_gain),
        "route_type": rtype,
    }
