"""Trailhead points from government data (0.7.5, test builds only until checked): Forest Service Recreation
Opportunities (public, no key) and Recreation.gov RIDB facilities (key in the RIDB_API_KEY secret, never printed).
A point is kept only when a trail of its name on our own map passes within 150 m of it AND a public car park or street
is near; the start written is then our own car park or street point, not the agency's (the Forest Service's own Baldwin
Trailhead point is 2.57 km off the trail)."""
from __future__ import annotations

import math
import os
import re
from collections import Counter
from typing import Dict, List, Sequence, Tuple

import requests

from .geo import Coord, haversine_m

FS_REC = "https://apps.fs.usda.gov/arcx/rest/services/EDW/EDW_RecreationOpportunities_01/MapServer/0/query"
RIDB = "https://ridb.recreation.gov/api/v1/facilities"
_TH = re.compile(r"(?i)\b(trail ?head|th|t\.h\.|parking( area| lot)?|access|staging area|day use( area)?)\b")
_GEN = {"trail", "trails", "the", "and", "of", "to", "a", "loop", "tr", "area", "site", "recreation", "rec"}


def _tokens(s: str) -> List[str]:
    s = re.sub(r"#\s*\d+|\bno\.?\s*\d+", " ", s.lower())
    return [w for w in re.findall(r"[a-z0-9]+", s.replace("'", "")) if w not in _GEN and not w.isdigit()]


def fs_points(bbox: Sequence[float], log=print) -> List[Tuple[Coord, str, str]]:
    from .sources import arcgis_query
    try:
        feats = arcgis_query(FS_REC, bbox, "*")
    except Exception as e:  # the build goes on without them
        log(f"Forest Service recreation points: not read ({type(e).__name__})")
        return []
    out = []
    for f in feats:
        p = f.get("properties") or {}
        g = f.get("geometry") or {}
        name = p.get("RECAREANAME") or p.get("recareaname") or next((v for k, v in p.items() if "NAME" in k.upper() and isinstance(v, str)), "")
        act = " ".join(str(v) for k, v in p.items() if "ACTIVITY" in k.upper() and v)
        if g.get("type") != "Point" or not name:
            continue
        if not (_TH.search(name) or "trailhead" in act.lower()):
            continue
        x, y = g["coordinates"][:2]
        out.append(((float(x), float(y)), name.strip(), "usfs"))
    log(f"Forest Service recreation points read: {len(feats)}, trailhead-like: {len(out)}")
    return out


def ridb_points(bbox: Sequence[float], log=print) -> List[Tuple[Coord, str, str]]:
    key = os.environ.get("RIDB_API_KEY", "")
    if not key:
        log("Recreation.gov: no key, skipped")
        return []
    lon, lat = (bbox[0] + bbox[2]) / 2, (bbox[1] + bbox[3]) / 2
    radius = haversine_m((bbox[0], bbox[1]), (bbox[2], bbox[3])) / 2 / 1609.344
    out, offset = [], 0
    try:
        while offset < 2000:
            r = requests.get(RIDB, params={"latitude": lat, "longitude": lon, "radius": round(min(radius, 250), 1),
                                           "query": "trailhead", "limit": 50, "offset": offset},
                             headers={"apikey": key, "accept": "application/json"}, timeout=60)
            if r.status_code != 200:
                log(f"Recreation.gov: HTTP {r.status_code}, skipped")
                return []
            rows = r.json().get("RECDATA") or []
            for f in rows:
                x, y = f.get("FacilityLongitude"), f.get("FacilityLatitude")
                name = (f.get("FacilityName") or "").strip()
                if not name or not x or not y or (abs(float(x)) < 0.01 and abs(float(y)) < 0.01):
                    continue
                if not (bbox[0] <= float(x) <= bbox[2] and bbox[1] <= float(y) <= bbox[3]):
                    continue
                if _TH.search(name) or "trailhead" in str(f.get("FacilityTypeDescription", "")).lower():
                    out.append(((float(x), float(y)), name, "ridb"))
            if len(rows) < 50:
                break
            offset += 50
    except Exception as e:
        log(f"Recreation.gov: not read ({type(e).__name__})")
        return []
    log(f"Recreation.gov trailhead facilities in the square: {len(out)}")
    return out


def check(points: Sequence[Tuple[Coord, str, str]], trails: Sequence[dict], have: Sequence[Coord],
          parking: Sequence[Coord], streets: Sequence[Sequence[Coord]], log=print) -> Tuple[List[Tuple[Coord, str, str, Coord]], Counter]:
    """Keep a point only by a trail of its name (150 m) and near a public car park (300 m) or street (100 m).
    Returns (our start point, name, source, agency point) and the reasons others were left out."""
    import shapely
    import numpy as np
    why: Counter = Counter()
    if not points:
        return [], why
    lat0 = points[0][0][1]
    kx, ky = 111_320.0 * math.cos(math.radians(lat0)), 111_320.0
    P = lambda c: (c[0] * kx, c[1] * ky)
    tl = [(t, shapely.LineString([P(c) for c in t["coords"]])) for t in trails
          if t.get("source") not in ("combo", "via") and len(t.get("coords") or []) > 1]
    ttree = shapely.STRtree([g for _, g in tl]) if tl else None
    park_g = [shapely.Point(P(c)) for c in parking]
    ptree = shapely.STRtree(park_g) if park_g else None
    st_g = [shapely.LineString([P(c) for c in s]) for s in streets if len(s) > 1]
    stree = shapely.STRtree(st_g) if st_g else None
    kept: List[Tuple[Coord, str, str, Coord]] = []
    for c, name, src in points:
        core = set(_tokens(_TH.sub(" ", name)))
        if not core:
            why["no name beyond 'trailhead'"] += 1
            continue
        if any(haversine_m(c, h) <= 150 for h in have) or any(haversine_m(c, k[3]) <= 150 for k in kept):
            why["already a trailhead of ours"] += 1
            continue
        pt = shapely.Point(P(c))
        near = [tl[int(i)][0] for i in (ttree.query(pt, predicate="dwithin", distance=150) if ttree is not None else [])]
        if not near:
            why["no trail of ours within 150 m"] += 1
            continue
        if not any(core <= set(_tokens(n)) for t in near for n in [t["name"]] + list(t.get("aka") or [])):
            why["trails near it carry another name"] += 1
            continue
        at = None
        if ptree is not None:
            i = ptree.query_nearest(pt, max_distance=300)
            if len(i):
                q = park_g[int(i[0])]
                at = (q.x / kx, q.y / ky)
        if at is None and stree is not None:
            i = stree.query_nearest(pt, max_distance=100)
            if len(i):
                q = shapely.ops.nearest_points(st_g[int(i[0])], pt)[0] if hasattr(shapely, "ops") else None
                if q is None:
                    from shapely.ops import nearest_points
                    q = nearest_points(st_g[int(i[0])], pt)[0]
                at = (q.x / kx, q.y / ky)
        if at is None:
            why["no car park or street near"] += 1
            continue
        kept.append((at, name, src, c))
    return kept, why
