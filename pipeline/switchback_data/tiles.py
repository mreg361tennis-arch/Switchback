"""Map tiles for GitHub Pages: base map (Protomaps), contours (from terrain), size estimates."""
from __future__ import annotations

import gzip
import json
import math
import os
import subprocess
from collections import defaultdict
from typing import Dict, Iterable, List, Sequence, Tuple

import numpy as np

from .geo import tile_bounds, tile_xy, tiles_for_bbox

PROTOMAPS_BUILDS = "https://build.protomaps.com"
FT = 0.3048


def protomaps_extract(build_url: str, out: str, bbox: Sequence[float], minzoom: int, maxzoom: int,
                      pmtiles_bin: str = "pmtiles") -> str:
    b = ",".join(str(v) for v in bbox)
    subprocess.run([pmtiles_bin, "extract", build_url, out, f"--bbox={b}",
                    f"--minzoom={minzoom}", f"--maxzoom={maxzoom}"], check=True)
    return out


def pmtiles_to_dir(pm_path: str, out_dir: str, ext: str = "mvt") -> Dict[int, List[int]]:
    """Write z/x/y files, uncompressed. Returns sizes per zoom."""
    from pmtiles.reader import MmapSource, Reader, all_tiles

    sizes: Dict[int, List[int]] = defaultdict(list)
    with open(pm_path, "rb") as f:
        src = MmapSource(f)
        for (z, x, y), data in all_tiles(src):
            if data[:2] == b"\x1f\x8b":
                data = gzip.decompress(data)
            d = os.path.join(out_dir, str(z), str(x))
            os.makedirs(d, exist_ok=True)
            p = os.path.join(d, f"{y}.{ext}")
            if os.path.exists(p):  # keep the first (higher-detail extract runs first)
                continue
            with open(p, "wb") as w:
                w.write(data)
            sizes[z].append(len(data))
    return sizes


# ---------- contours ----------

def terrain_mosaic(sampler, bbox: Sequence[float], z: int) -> Tuple[np.ndarray, int, int]:
    xs, ys = [], []
    for x, y in tiles_for_bbox(bbox, z):
        xs.append(x)
        ys.append(y)
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    arr = np.zeros(((y1 - y0 + 1) * 256, (x1 - x0 + 1) * 256), dtype=np.float32)
    old = sampler.zoom
    sampler.zoom = z
    sampler._tiles.clear()
    for x in range(x0, x1 + 1):
        for y in range(y0, y1 + 1):
            arr[(y - y0) * 256:(y - y0 + 1) * 256, (x - x0) * 256:(x - x0 + 1) * 256] = sampler._tile(x, y)
    sampler.zoom = old
    sampler._tiles.clear()
    return arr, x0, y0


def contour_lines(arr: np.ndarray, x0: int, y0: int, z: int, interval_ft: float = 40.0):
    """Yield (elev_ft, [(gx, gy) in global pixel coords at zoom z])."""
    from scipy.ndimage import gaussian_filter
    from skimage.measure import find_contours

    a = gaussian_filter(arr, 1.0) / FT  # feet
    lo = math.ceil(float(a.min()) / interval_ft) * interval_ft
    hi = math.floor(float(a.max()) / interval_ft) * interval_ft
    level = lo
    while level <= hi:
        for c in find_contours(a, level):
            if len(c) < 8:
                continue
            pts = [(x0 * 256 + p[1] + 0.5, y0 * 256 + p[0] + 0.5) for p in c]
            yield level, pts
        level += interval_ft


def _gp_to_lonlat(gx: float, gy: float, z: int) -> Tuple[float, float]:
    n = 256 * 2 ** z
    lon = gx / n * 360.0 - 180.0
    lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * gy / n))))
    return lon, lat


def write_contour_tiles(lines, src_z: int, out_dir: str, zooms: Sequence[int], bbox) -> Dict[int, List[int]]:
    import mapbox_vector_tile
    from shapely.geometry import LineString, box
    from shapely.strtree import STRtree

    geoms, elevs = [], []
    for elev, pts in lines:
        ls = LineString(pts).simplify(0.6)  # global pixels at src_z
        if ls.length > 4:
            geoms.append(ls)
            elevs.append(int(round(elev)))
    tree = STRtree(geoms)
    sizes: Dict[int, List[int]] = defaultdict(list)
    for z in zooms:
        scale = 2 ** (z - src_z)
        min_step = {11: 200, 12: 80, 13: 40, 14: 40}.get(z, 40)
        for x, y in tiles_for_bbox(bbox, z):
            # tile box in src_z global pixels
            tb = box(x * 256 / scale, y * 256 / scale, (x + 1) * 256 / scale, (y + 1) * 256 / scale)
            feats = []
            for i in tree.query(tb):
                e = elevs[i]
                if e % min_step:
                    continue
                clipped = geoms[i].intersection(tb.buffer(4 / scale))
                if clipped.is_empty:
                    continue
                parts = [clipped] if clipped.geom_type == "LineString" else [
                    g for g in getattr(clipped, "geoms", []) if g.geom_type == "LineString"]
                for part in parts:
                    coords = [((px * scale - x * 256) * 16, (py * scale - y * 256) * 16) for px, py in part.coords]
                    feats.append({"geometry": LineString(coords).wkt,
                                  "properties": {"ele_ft": e, "index": 1 if e % 200 == 0 else 0}})
            if not feats:
                continue
            data = mapbox_vector_tile.encode([{"name": "contours", "features": feats}],
                                             default_options={"extents": 4096, "y_coord_down": True,
                                                              "quantize_bounds": None})
            d = os.path.join(out_dir, str(z), str(x))
            os.makedirs(d, exist_ok=True)
            with open(os.path.join(d, f"{y}.mvt"), "wb") as f:
                f.write(data)
            sizes[z].append(len(data))
    return sizes


# ---------- size estimates ----------

def tiles_for_polygon(poly, z: int) -> Iterable[Tuple[int, int]]:
    from shapely.geometry import box
    for x, y in tiles_for_bbox(poly.bounds, z):
        if poly.intersects(box(*tile_bounds(x, y, z))):
            yield x, y


def estimate_bytes(poly, tile_dirs: Dict[str, str], zooms: Sequence[int], avg: Dict[str, Dict[int, float]],
                   terrain_maxzoom: int) -> int:
    total = 0
    for z in zooms:
        for x, y in tiles_for_polygon(poly, z):
            for name, d in tile_dirs.items():
                p = os.path.join(d, str(z), str(x), f"{y}.mvt")
                if os.path.exists(p):
                    total += os.path.getsize(p)
            if z <= terrain_maxzoom:
                total += int(avg["terrain"].get(z, 60000))
    return total
