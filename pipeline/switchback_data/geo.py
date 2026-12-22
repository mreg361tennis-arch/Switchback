"""Small geodesy helpers. Coordinates are (lon, lat) in degrees."""
from __future__ import annotations

import math
from typing import Iterable, List, Sequence, Tuple

EARTH_RADIUS_M = 6_371_008.8
Coord = Tuple[float, float]


def haversine_m(a: Coord, b: Coord) -> float:
    lon1, lat1 = map(math.radians, a)
    lon2, lat2 = map(math.radians, b)
    dlat = lat2 - lat1
    dlon = lon2 - lon1
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * EARTH_RADIUS_M * math.asin(min(1.0, math.sqrt(h)))


def line_length_m(coords: Sequence[Coord]) -> float:
    return sum(haversine_m(coords[i], coords[i + 1]) for i in range(len(coords) - 1))


def cumulative_m(coords: Sequence[Coord]) -> List[float]:
    out = [0.0]
    for i in range(len(coords) - 1):
        out.append(out[-1] + haversine_m(coords[i], coords[i + 1]))
    return out


def interpolate(a: Coord, b: Coord, t: float) -> Coord:
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)


def resample(coords: Sequence[Coord], step_m: float) -> Tuple[List[Coord], List[float]]:
    """Points every step_m along the line, always including both ends.
    Returns (points, distances_from_start)."""
    if len(coords) < 2:
        return list(coords), [0.0] * len(coords)
    cum = cumulative_m(coords)
    total = cum[-1]
    if total == 0:
        return [coords[0]], [0.0]
    n = max(1, int(math.ceil(total / step_m)))
    targets = [total * i / n for i in range(n + 1)]
    pts: List[Coord] = []
    j = 0
    for d in targets:
        while j < len(cum) - 2 and cum[j + 1] < d:
            j += 1
        seg = cum[j + 1] - cum[j]
        t = 0.0 if seg == 0 else (d - cum[j]) / seg
        pts.append(interpolate(coords[j], coords[j + 1], min(1.0, max(0.0, t))))
    return pts, targets


def bbox(coords: Iterable[Coord]) -> Tuple[float, float, float, float]:
    xs, ys = zip(*coords)
    return (min(xs), min(ys), max(xs), max(ys))


def simplify_m(coords: Sequence[Coord], tolerance_m: float) -> List[Coord]:
    """Douglas-Peucker in a local equirectangular frame."""
    if len(coords) <= 2:
        return list(coords)
    lat0 = math.radians(sum(c[1] for c in coords) / len(coords))
    kx = math.cos(lat0) * math.pi / 180 * EARTH_RADIUS_M
    ky = math.pi / 180 * EARTH_RADIUS_M
    pts = [(c[0] * kx, c[1] * ky) for c in coords]
    keep = [False] * len(pts)
    keep[0] = keep[-1] = True
    stack = [(0, len(pts) - 1)]
    while stack:
        i, j = stack.pop()
        ax, ay = pts[i]
        bx, by = pts[j]
        dx, dy = bx - ax, by - ay
        L2 = dx * dx + dy * dy
        best, idx = -1.0, -1
        for k in range(i + 1, j):
            px, py = pts[k]
            if L2 == 0:
                d = math.hypot(px - ax, py - ay)
            else:
                t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / L2))
                d = math.hypot(px - (ax + t * dx), py - (ay + t * dy))
            if d > best:
                best, idx = d, k
        if best > tolerance_m and idx > 0:
            keep[idx] = True
            stack.append((i, idx))
            stack.append((idx, j))
    return [c for c, k in zip(coords, keep) if k]


def point_line_distance_m(p: Coord, coords: Sequence[Coord]) -> float:
    """Shortest distance from p to a polyline, local planar approximation."""
    lat0 = math.radians(p[1])
    kx = math.cos(lat0) * math.pi / 180 * EARTH_RADIUS_M
    ky = math.pi / 180 * EARTH_RADIUS_M
    px, py = p[0] * kx, p[1] * ky
    best = float("inf")
    for i in range(len(coords) - 1):
        ax, ay = coords[i][0] * kx, coords[i][1] * ky
        bx, by = coords[i + 1][0] * kx, coords[i + 1][1] * ky
        dx, dy = bx - ax, by - ay
        L2 = dx * dx + dy * dy
        t = 0.0 if L2 == 0 else max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / L2))
        d = math.hypot(px - (ax + t * dx), py - (ay + t * dy))
        best = min(best, d)
    if len(coords) == 1:
        best = haversine_m(p, coords[0])
    return best


def tile_xy(lon: float, lat: float, z: int) -> Tuple[float, float]:
    n = 2 ** z
    x = (lon + 180.0) / 360.0 * n
    lat_r = math.radians(lat)
    y = (1.0 - math.asinh(math.tan(lat_r)) / math.pi) / 2.0 * n
    return x, y


def tile_bounds(x: int, y: int, z: int) -> Tuple[float, float, float, float]:
    n = 2 ** z
    lon1 = x / n * 360.0 - 180.0
    lon2 = (x + 1) / n * 360.0 - 180.0
    lat1 = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (y + 1) / n))))
    lat2 = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * y / n))))
    return lon1, lat1, lon2, lat2


def tiles_for_bbox(b: Tuple[float, float, float, float], z: int):
    x0, y0 = tile_xy(b[0], b[3], z)
    x1, y1 = tile_xy(b[2], b[1], z)
    for x in range(int(x0), int(x1) + 1):
        for y in range(int(y0), int(y1) + 1):
            yield x, y
