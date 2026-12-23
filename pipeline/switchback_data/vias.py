"""Suggested out-and-back hikes to landmarks from different sides ("Cathedral Rock via Baldwin").

Worked out from the trail network for every named landmark worth walking to (summits, viewpoints, arches,
waterfalls, caves, pools, rock formations), the same way everywhere, with no hand-added starts:

starts    Named trailheads first; then unnamed trailheads, public car parks within 150 m of a trail, and
          trail ends within 30 m of a public road (many trailheads are never mapped as such: Baldwin Trail's
          start at the end of Verde Valley School Road is only the place the trail meets the road).
end       Where people go: when a trail is named for the landmark (Cathedral Rock Trail), the end of that trail
          nearest the landmark; otherwise the junction nearest the landmark. A peak and a viewpoint of the same
          name ("Cathedral Rock", "Cathedral Rock Viewpoint") are one destination with one set of routes.
water     A stretch that crosses a year-round creek or river with no bridge mapped there counts four times its
          length, so a dry way in wins; a route that still crosses says so ("crosses Oak Creek, no bridge mapped").
choice    From that end, the shortest walk to every start
          within 7 km. Each start is scored by walking distance, more for an unnamed start and for road
          walking. Routes are then taken best first, but only if they are different: less than 30% of their
          distance shared with a route already taken, leaving out the last 600 m (the final climb is often the
          same), and a start at least 400 m from the starts already taken. At most 3 per landmark.
skipped   A walk under 400 m one way, and one that is just an existing trail from its own start (that trail
          already lists it).
name      "<landmark> via <the first named trail from the start that carries a real share of the walk>"
          (at least 300 m and 15%), as hikers tell approaches apart; the landmark's own trail and roads are passed
          over. A walk that is mostly the landmark's own trail is named for its start.
"""
from __future__ import annotations

import heapq
import math
import re
from collections import defaultdict
from typing import Dict, List, Sequence, Tuple

import numpy as np
import shapely
from shapely import STRtree

from . import network
from .geo import Coord, haversine_m

VIA_KINDS = {"peak", "viewpoint", "arch", "waterfall", "cave", "pool", "rock"}
MAX_ONE_WAY_M = 7000.0
MIN_ONE_WAY_M = 400.0
MAX_PER_LANDMARK = 3
SHARE_LIMIT = 0.30
FINAL_M = 600.0
START_SPACING_M = 400.0
ROAD_END_M = 30.0
PARKING_M = 150.0
START_FACTOR = {"trailhead": 1.0, "trailhead?": 1.1, "parking": 1.1, "road": 1.25}


def _core(name: str) -> str:
    return re.sub(r"\b(trail|trailhead|loop|summit|peak|mountain|viewpoint|vista|overlook)\b", "", name.lower()).strip()


def _short(name: str) -> str:
    return re.sub(r"\s+trail$", "", name, flags=re.I).strip()


def candidate_starts(net: dict, trailheads: Sequence[Tuple[Coord, str]], public_parking: Sequence[Tuple[Coord, str]],
                     streets: Sequence[List[Coord]]) -> Dict[int, Tuple[str, str]]:
    """node -> (kind, name) for every place a walk can start."""
    nodes = np.array(net["nodes"], dtype=float)
    if len(nodes) == 0:
        return {}
    ntree = STRtree(shapely.points(nodes))
    deg = defaultdict(int)
    for ti, a0, a1, n0, n1, ln in net["edges"]:
        deg[n0] += 1; deg[n1] += 1
    out: Dict[int, Tuple[str, str]] = {}
    rank = {"trailhead": 0, "trailhead?": 1, "parking": 2, "road": 3}

    def put(n, kind, name):
        old = out.get(n)
        if old is None or rank[kind] < rank[old[0]] or (rank[kind] == rank[old[0]] and name and not old[1]):
            out[n] = (kind, name or "")

    def nearest(c, m):
        i = ntree.query_nearest(shapely.Point(c), max_distance=m / 100_000.0)
        if len(i) == 0:
            return None
        i = int(i[0])
        return i if haversine_m(c, tuple(nodes[i])) <= m else None

    for c, name in trailheads:
        n = nearest(c, 150)
        if n is not None:
            put(n, "trailhead" if name else "trailhead?", name)
    for c, name in public_parking:
        n = nearest(c, PARKING_M)
        if n is not None:
            put(n, "parking", name)
    if streets:
        stree = STRtree([shapely.LineString(s) for s in streets if len(s) > 1])
        ends = [n for n, d in deg.items() if d == 1]
        if ends:
            hit = stree.query(shapely.points(nodes[ends]), predicate="dwithin", distance=ROAD_END_M / 100_000.0)
            for i in set(int(x) for x in hit[0]):
                put(ends[i], "road", "")
    return out


WET_FACTOR = 4.0


def wet_edges(net: dict, waterways: Sequence[Tuple[str, List[Coord]]], bridges: Sequence[List[Coord]],
              fords: Sequence[Coord]) -> Dict[int, Tuple[str, bool]]:
    """edge -> (creek name, mapped as a ford) for each stretch that crosses year-round water away from any
    mapped bridge (15 m)."""
    if not waterways or not net["edges"]:
        return {}
    wl = [(n, shapely.LineString(c)) for n, c in waterways if len(c) > 1]
    wtree = STRtree([g for _, g in wl])
    btree = STRtree([shapely.LineString(c) for c in bridges if len(c) > 1]) if bridges else None
    ftree = STRtree(shapely.points(np.array(fords))) if fords else None
    out = {}
    lines = net["_lines"]
    for k, (ti, a0, a1, n0, n1, ln) in enumerate(net["edges"]):
        g = shapely.LineString(lines[ti].slice(a0, a1))
        for wi in wtree.query(g, predicate="intersects"):
            name, w = wl[int(wi)]
            x = g.intersection(w)
            pts = [x] if x.geom_type == "Point" else list(getattr(x, "geoms", []))
            for p in pts:
                if p.geom_type != "Point":
                    continue
                if btree is not None and len(btree.query(p, predicate="dwithin", distance=15 / 100_000.0)):
                    continue
                ford = ftree is not None and len(ftree.query(p, predicate="dwithin", distance=20 / 100_000.0)) > 0
                out[k] = (name or "a creek", ford)
                break
            if k in out:
                break
    return out


def _dijkstra(adj, src: int, max_m: float, cost):
    best = {src: (0.0, None, None)}
    pq = [(0.0, src)]
    while pq:
        d, n = heapq.heappop(pq)
        if d > best[n][0]:
            continue
        for nxt, k, ln in adj[n]:
            nd = d + ln * cost[k]
            if nd <= max_m and nd < best.get(nxt, (math.inf,))[0]:
                best[nxt] = (nd, n, k)
                heapq.heappush(pq, (nd, nxt))
    return best


def find(trails: List[dict], net: dict, landmarks: Sequence[Tuple[Coord, str, str]], starts: Dict[int, Tuple[str, str]],
         near_by_kind: Dict[str, float], log=print, wet: Dict[int, Tuple[str, bool]] = None) -> List[dict]:
    """[{"to": name, "kind", "to_coord", "start_kind", "start_name", "steps": [(edge, fwd)], "one_way": m, "name",
    "parts", "wet"}]"""
    if not starts or not net["edges"]:
        return []
    wet = wet or {}
    adj = network._adjacency(net)
    nodes = np.array(net["nodes"], dtype=float)
    ntree = STRtree(shapely.points(nodes))
    edges = net["edges"]
    names = [network.line_name(trails, net, e[0]) for e in edges]
    cost = [(1.6 if network.is_road(nm) else 1.0) * (WET_FACTOR if k in wet else 1.0) for k, nm in enumerate(names)]
    trail_start = {}
    own_trail = {}
    for t in trails:
        trail_start.setdefault(t["name"], []).append(t["start"])
        if t.get("source") not in ("combo", "via") and _core(t["name"]):
            own_trail.setdefault(_core(t["name"]), []).append(t)

    def nearest_node(c, m):
        i = ntree.query_nearest(shapely.Point(c), max_distance=m / 100_000.0)
        if len(i) == 0:
            return None
        i = int(i[0])
        return i if haversine_m(c, tuple(nodes[i])) <= m else None

    # one destination per name: "Cathedral Rock" and "Cathedral Rock Viewpoint" are the same place
    groups: Dict[str, List[Tuple[Coord, str, str]]] = {}
    for c, name, kind in landmarks:
        if name and kind in VIA_KINDS:
            key = _core(name) or name.lower()
            groups.setdefault(key, []).append((c, name, kind))
    rank = {"peak": 0, "arch": 0, "waterfall": 0, "cave": 0, "pool": 0, "rock": 1, "viewpoint": 2}
    out = []
    for key, marks in groups.items():
        marks.sort(key=lambda m: rank.get(m[2], 3))
        c, name, kind = marks[0]
        dest = None
        # the trail named for it, to its end nearest the landmark
        # (an out-and-back one: a loop named for it ends where it starts); the end nearest the landmark wins
        best_end = None
        for t in own_trail.get(key, []):
            if t.get("route_type") == "loop" or tuple(t["coords"][0]) == tuple(t["coords"][-1]):
                continue
            for e in (tuple(t["coords"][0]), tuple(t["coords"][-1])):
                d = min(haversine_m(e, m[0]) for m in marks)
                if d <= 800 and (best_end is None or d < best_end[0]):
                    best_end = (d, e)
        if best_end is not None:
            dest = nearest_node(best_end[1], 60)
        if dest is None:
            for mc, _, mk in marks:
                dest = nearest_node(mc, near_by_kind.get(mk, 150))
                if dest is not None:
                    break
        if dest is None:
            continue
        tree = _dijkstra(adj, dest, MAX_ONE_WAY_M * 1.5, cost)
        cands = []
        for n, (d, _, _) in tree.items():
            if n == dest or n not in starts:
                continue
            skind, sname = starts[n]
            path, m = [], n
            while tree[m][1] is not None:
                path.append(tree[m][2]); m = tree[m][1]
            one_way = sum(edges[k][5] for k in path)
            if not (MIN_ONE_WAY_M <= one_way <= MAX_ONE_WAY_M):
                continue
            cands.append((d * START_FACTOR[skind], n, skind, sname, path, one_way))
        cands.sort(key=lambda x: x[0])
        taken = []
        for score, n, skind, sname, path, one_way in cands:
            if len(taken) >= MAX_PER_LANDMARK:
                break
            acc, early = 0.0, set()
            for k in path:
                if one_way - acc > FINAL_M:
                    early.add(k)
                acc += edges[k][5]
            if any(haversine_m(tuple(nodes[n]), tuple(nodes[t[1]])) < START_SPACING_M for t in taken):
                continue
            if any(sum(edges[k][5] for k in early & t[6]) > SHARE_LIMIT * max(1.0, sum(edges[k][5] for k in early))
                   for t in taken):
                continue
            share = defaultdict(float)
            for k in path:
                share[names[k]] += edges[k][5]
            share.pop("", None)
            if not share:
                continue
            top = max(share, key=share.get)
            if share[top] >= 0.75 * one_way and any(haversine_m(tuple(s), tuple(nodes[n])) < 100 for s in trail_start.get(top, [])):
                continue
            # walking order from the start
            steps, at = [], n
            for k in path:
                ti, a0, a1, n0, n1, ln = edges[k]
                fwd = n0 == at
                steps.append((k, fwd)); at = n1 if fwd else n0
            parts = []
            for k, _ in steps:
                if names[k] and names[k] not in parts:
                    parts.append(names[k])
            # the first named trail from the start with a real share, not the landmark's own trail or a road
            via = next((p for p in parts if share[p] >= max(300.0, 0.15 * one_way)
                        and _core(p) != key and not network.is_road(p)), None)
            if via is None:
                others = [p for p in share if _core(p) != key and not network.is_road(p)]
                via = max(others, key=share.get) if others and share[max(others, key=share.get)] >= 0.25 * one_way else None
            if via is None:
                title = f"{name} from {sname}" if sname else f"{name} via {_short(top)}"
            else:
                title = f"{name} via {_short(via)}"
            if any(v["name"] == title for v in out if v["to"] == name):
                title += f" from {sname}" if sname else " (longer)"
            crossing = next((wet[k] for k in path if k in wet), None)
            taken.append((score, n, skind, sname, path, one_way, early))
            out.append({"to": name, "kind": kind, "to_coord": c, "start_kind": skind, "start_name": sname,
                        "steps": steps, "one_way": one_way, "parts": parts, "name": title,
                        "own_end": best_end is not None, "to_coords": [m[0] for m in marks],
                        "wet": (f"Crosses {crossing[0]} at a ford" if crossing[1] else f"Crosses {crossing[0]}, no bridge mapped")
                               if crossing else None})
    log(f"suggested hikes to landmarks: {len(out)} to {len({v['to'] for v in out})} places "
        f"from {len(starts)} possible starts ({sum(1 for s in starts.values() if s[0] == 'road')} where a trail meets a road); "
        f"{len(wet)} trail stretches cross water with no bridge mapped, {sum(1 for v in out if v['wet'])} suggested routes do")
    return out


def check(records: List[dict], checks: Sequence[dict], log=print) -> int:
    """Region test cases: a route to `to` that starts within 100 m of `start`, uses `part`, and is between
    min_mi and max_mi there and back. Returns how many failed."""
    failed = 0
    for c in checks:
        ok = [r for r in records if r["via_to"] == c["to"] and haversine_m(tuple(r["start"]), tuple(c["start"])) <= 100
              and c.get("part", "") in r["combo"]["parts"] and c["min_mi"] <= r["length_m"] / 1609.344 <= c["max_mi"]]
        if ok:
            r = ok[0]
            log(f"CHECK ok: {r['name']}: {r['length_m'] / 1609.344:.2f} mi, {r['gain_m'] * 3.28084:.0f} ft, parts {r['combo']['parts']}")
        else:
            failed += 1
            near = [r for r in records if r["via_to"] == c["to"]]
            log(f"CHECK FAILED: no route to {c['to']} from {c['start']} using {c.get('part')} of {c['min_mi']}-{c['max_mi']} mi; "
                f"have: " + "; ".join(f"{r['name']} {r['length_m'] / 1609.344:.2f} mi from {r['start']}" for r in near))
    return failed
