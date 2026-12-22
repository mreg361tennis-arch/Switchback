"""Elevation from AWS Terrain Tiles (terrarium PNG), built from USGS 3DEP in the U.S.

Attribution: 3DEP, SRTM and GMTED2010 terrain data courtesy of the U.S. Geological Survey.
"""
from __future__ import annotations

import io
import math
import os
import time
from typing import Callable, Dict, List, Optional, Sequence, Tuple

import numpy as np

from .geo import Coord, tile_xy

TERRARIUM_URL = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"


def decode_terrarium(rgb: np.ndarray) -> np.ndarray:
    rgb = rgb.astype(np.float64)
    return rgb[..., 0] * 256.0 + rgb[..., 1] + rgb[..., 2] / 256.0 - 32768.0


class TerrainSampler:
    """Bilinear elevation sampling from terrarium tiles at a fixed zoom."""

    def __init__(self, cache_dir: str, zoom: int = 14, fetch: Optional[Callable[[str], bytes]] = None):
        self.cache_dir = cache_dir
        self.zoom = zoom
        self._tiles: Dict[Tuple[int, int], np.ndarray] = {}
        self._fetch = fetch or _http_get
        os.makedirs(cache_dir, exist_ok=True)

    def _tile(self, x: int, y: int) -> np.ndarray:
        key = (x, y)
        if key in self._tiles:
            return self._tiles[key]
        path = os.path.join(self.cache_dir, f"{self.zoom}_{x}_{y}.png")
        if os.path.exists(path):
            with open(path, "rb") as f:
                data = f.read()
        else:
            data = self._fetch(TERRARIUM_URL.format(z=self.zoom, x=x, y=y))
            with open(path, "wb") as f:
                f.write(data)
        from PIL import Image

        img = np.asarray(Image.open(io.BytesIO(data)).convert("RGB"))
        arr = decode_terrarium(img)
        if len(self._tiles) > 4000:
            self._tiles.clear()
        self._tiles[key] = arr
        return arr

    def _pixel(self, gx: int, gy: int) -> float:
        tx, px = divmod(gx, 256)
        ty, py = divmod(gy, 256)
        return float(self._tile(tx, ty)[py, px])

    def sample(self, lon: float, lat: float) -> float:
        fx, fy = tile_xy(lon, lat, self.zoom)
        gx = fx * 256 - 0.5
        gy = fy * 256 - 0.5
        x0, y0 = int(math.floor(gx)), int(math.floor(gy))
        tx, ty = gx - x0, gy - y0
        e00 = self._pixel(x0, y0)
        e10 = self._pixel(x0 + 1, y0)
        e01 = self._pixel(x0, y0 + 1)
        e11 = self._pixel(x0 + 1, y0 + 1)
        top = e00 * (1 - tx) + e10 * tx
        bot = e01 * (1 - tx) + e11 * tx
        return top * (1 - ty) + bot * ty

    def profile(self, coords: Sequence[Coord]) -> List[float]:
        return [self.sample(lon, lat) for lon, lat in coords]


def _http_get(url: str, tries: int = 4) -> bytes:
    import requests

    last = None
    for i in range(tries):
        try:
            r = requests.get(url, timeout=30, headers={"User-Agent": "switchback-trail-build"})
            if r.status_code == 200:
                return r.content
            last = RuntimeError(f"HTTP {r.status_code} for {url}")
        except Exception as e:  # network hiccup
            last = e
        time.sleep(1.5 * (i + 1))
    raise RuntimeError(f"failed to fetch {url}: {last}")


def median_filter(values: Sequence[float], window: int = 7) -> List[float]:
    """Removes single spikes, e.g. where a trail on a cliff ledge samples the cliff."""
    if window <= 1 or len(values) < 3:
        return list(values)
    half = window // 2
    out = []
    for i in range(len(values)):
        lo, hi = max(0, i - half), min(len(values), i + half + 1)
        w = sorted(values[lo:hi])
        out.append(w[len(w) // 2])
    return out


def smooth(values: Sequence[float], window: int = 5) -> List[float]:
    if window <= 1 or len(values) < 3:
        return list(values)
    half = window // 2
    out = []
    for i in range(len(values)):
        lo, hi = max(0, i - half), min(len(values), i + half + 1)
        out.append(sum(values[lo:hi]) / (hi - lo))
    return out


def gain_loss(values: Sequence[float], threshold_m: float = 2.0) -> Tuple[float, float]:
    """Total ascent and descent with a hysteresis threshold to ignore DEM noise."""
    if not values:
        return 0.0, 0.0
    gain = loss = 0.0
    ref = values[0]
    for v in values[1:]:
        d = v - ref
        if d >= threshold_m:
            gain += d
            ref = v
        elif d <= -threshold_m:
            loss += -d
            ref = v
    return gain, loss
