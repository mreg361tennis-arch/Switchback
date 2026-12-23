"""Keep listing ids the same from one data run to the next.

A saved loop, a review, a recorded hike and the AllTrails figures on the phone all point at a trail by its id.
Loop and suggested-route ids are made from positions in the trail network, so any change to OpenStreetMap
can rename them. Before publishing, each new listing is matched to the published one with the same shape
(start, length and path) and takes its id. A listing with no match keeps its own id, renamed if that id was
used by a different listing before, so an old saved id never opens the wrong hike.
"""
import json
import math
import os
import urllib.error
import urllib.request
from typing import Dict, List, Optional

START_M = 300        # starts this close
LENGTH_SHARE = 0.12  # lengths this close
PATH_M = 40          # mean distance between the two paths, both ways
SAMPLES = 24


def kind(t: dict) -> str:
    return t.get("source") if t.get("source") in ("combo", "via") else "trail"


def _xy(c, lat0):
    k = math.cos(math.radians(lat0))
    return (c[0] * 111_320.0 * k, c[1] * 110_540.0)


def _resample(coords, lat0, n=SAMPLES):
    pts = [_xy(c, lat0) for c in coords]
    if len(pts) < 2:
        return pts * n
    seg = [math.dist(a, b) for a, b in zip(pts, pts[1:])]
    total = sum(seg) or 1.0
    out, i, acc = [], 0, 0.0
    for j in range(n):
        target = total * j / (n - 1)
        while i < len(seg) - 1 and acc + seg[i] < target:
            acc += seg[i]
            i += 1
        f = 0.0 if seg[i] == 0 else min(1.0, max(0.0, (target - acc) / seg[i]))
        a, b = pts[i], pts[i + 1]
        out.append((a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f))
    return out


def _seg_dist(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    L = dx * dx + dy * dy
    f = 0.0 if L == 0 else max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / L))
    return math.dist(p, (a[0] + dx * f, a[1] + dy * f))


def _to_line(p, line):
    return min(_seg_dist(p, a, b) for a, b in zip(line, line[1:]))


def _mean_gap(a, b):
    """Mean distance from a's samples to b's path, and back; the larger of the two (a and b are
    (samples, dense path) pairs)."""
    one = lambda p, q: sum(_to_line(x, q[1]) for x in p[0]) / len(p[0])
    return max(one(a, b), one(b, a))


def _same_way(a, b):
    """True when the two paths run the same way round (a loop walked the other way is another listing)."""
    fwd = sum(math.dist(x, y) for x, y in zip(a[0], b[0]))
    back = sum(math.dist(x, y) for x, y in zip(a[0], reversed(b[0])))
    return not back < 0.6 * fwd   # clearly closer reversed; a lollipop is about the same both ways


def _coords(t):
    return t.get("coords") or t.get("_raw") or []


def match(new: List[dict], old: List[dict], log=print) -> Dict[str, str]:
    """{new id: old id} for listings of the same kind with the same shape, one to one."""
    lat0 = next((c[1] for t in new + old for c in _coords(t)[:1]), 35.0)
    grid: Dict[tuple, List[int]] = {}
    for i, o in enumerate(old):
        s = o.get("start") or (_coords(o)[0] if _coords(o) else None)
        if s:
            x, y = _xy(s, lat0)
            grid.setdefault((int(x // 1000), int(y // 1000)), []).append(i)
    shape_old: Dict[int, list] = {}
    pairs = []
    for ni, t in enumerate(new):
        s = t.get("start") or (_coords(t)[0] if _coords(t) else None)
        if not s or len(_coords(t)) < 2:
            continue
        x, y = _xy(s, lat0)
        gx, gy = int(x // 1000), int(y // 1000)
        mine = None
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for oi in grid.get((gx + dx, gy + dy), []):
                    o = old[oi]
                    if kind(o) != kind(t) or len(_coords(o)) < 2:
                        continue
                    if math.dist((x, y), _xy(o.get("start") or _coords(o)[0], lat0)) > START_M:
                        continue
                    lo, ln = float(o.get("length_m") or 0), float(t.get("length_m") or 0)
                    if not lo or not ln or abs(lo - ln) > LENGTH_SHARE * max(lo, ln):
                        continue
                    if kind(t) == "trail" and o.get("key") != t.get("key"):
                        continue   # a trail keeps its id only under the same name
                    if mine is None:
                        mine = (_resample(_coords(t), lat0), _resample(_coords(t), lat0, 160))
                    if oi not in shape_old:
                        shape_old[oi] = (_resample(_coords(o), lat0), _resample(_coords(o), lat0, 160))
                    gap = _mean_gap(mine, shape_old[oi])
                    if gap <= PATH_M and (kind(t) == "trail" or _same_way(mine, shape_old[oi])):
                        pairs.append((gap + abs(lo - ln) / 100.0, ni, oi))
    pairs.sort()
    used_new, used_old, out = set(), set(), {}
    for _, ni, oi in pairs:
        if ni in used_new or oi in used_old:
            continue
        used_new.add(ni)
        used_old.add(oi)
        out[new[ni]["id"]] = old[oi]["id"]
    return out


def apply(trails: List[dict], old: Optional[List[dict]], aliases: Dict[str, str], network_out: Optional[dict] = None,
          old_aliases: Optional[Dict[str, str]] = None, log=print) -> Dict[str, str]:
    """Gives each listing the published id of the same hike. Returns {id before: id after} for what changed."""
    if not old:
        return {}
    m = match(trails, old, log=log)
    taken_by_old = {o["id"] for o in old}
    old_trail_keys = {o["id"]: o.get("key") for o in old if kind(o) == "trail"}
    final_ids = set(m.values())
    rename = {}
    for t in trails:
        tid = t["id"]
        if tid in m:
            new_id = m[tid]
        elif kind(t) == "trail" and tid in old_trail_keys and old_trail_keys[tid] == t.get("key") and tid not in final_ids:
            new_id = tid   # a trail's id comes from its name and start: same name and start, same trail
        elif tid in taken_by_old or tid in final_ids:
            # this id meant a different hike before: a fresh one, so an old saved id doesn't open the wrong hike
            n = 2
            while f"{tid}-{n}" in taken_by_old or f"{tid}-{n}" in final_ids:
                n += 1
            new_id = f"{tid}-{n}"
        else:
            new_id = tid
        final_ids.add(new_id)
        if new_id != tid:
            rename[tid] = new_id
    if rename:
        for t in trails:
            t["id"] = rename.get(t["id"], t["id"])
            c = t.get("combo")
            if c and c.get("spur_of"):
                c["spur_of"] = rename.get(c["spur_of"], c["spur_of"])
        for k in list(aliases):
            aliases[k] = rename.get(aliases[k], aliases[k])
        if network_out:
            for e in network_out.get("edges", []):
                e[0] = rename.get(e[0], e[0])
    # an id that opened something before still does, when that listing is still here under another id
    live = {t["id"] for t in trails}
    for a, target in (old_aliases or {}).items():
        target = rename.get(target, target)
        if a not in live and target in live:
            aliases.setdefault(a, target)
    for k in [k for k, v in aliases.items() if k == v or k in live]:
        aliases.pop(k)
    by_kind = {}
    for t in trails:
        if t["id"] in set(m.values()):
            by_kind[kind(t)] = by_kind.get(kind(t), 0) + 1
    log(f"ids kept from the published data: {by_kind}; renamed {len(rename)}; "
        f"published listings with no match now: {len(old) - len(m)}")
    return rename


def published_bundle(region_id: str, site: Optional[str] = None, base: Optional[str] = None):
    """(listings, aliases) of the data now live; None when there is none; raises when it can't be read.
    `base` is a release download address for area squares (files <id>.meta.json and <id>.json.deflate)."""
    import zlib
    site = site or os.environ.get("SITE_URL", "https://mreg361tennis-arch.github.io/Switchback")
    meta_url = f"{base}/{region_id}.meta.json" if base else f"{site}/data/regions/{region_id}.meta.json"
    try:
        with urllib.request.urlopen(urllib.request.Request(meta_url, headers={"User-Agent": "Switchback-data"}), timeout=30) as r:
            json.load(r)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None   # not published yet
        raise
    url = f"{base}/{region_id}.json.deflate" if base else f"{site}/data/regions/{region_id}.json"
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Switchback-data"}), timeout=120) as r:
        raw = r.read()
    b = json.loads(zlib.decompress(raw, -15) if base else raw)
    return b.get("trails", []), b.get("aliases") or {}
