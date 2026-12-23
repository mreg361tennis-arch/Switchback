"""Suggested out-and-back hikes to landmarks from different sides ("Cathedral Rock via Baldwin").

Worked out from the trail network for every named landmark worth walking to (summits, viewpoints, arches,
waterfalls, caves, pools, rock formations), the same way everywhere, with no hand-added starts:

starts    Named trailheads first; then unnamed trailheads, public car parks within 150 m of a trail, and
          trail ends within 30 m of a public road (many trailheads are never mapped as such: Baldwin Trail's
          start at the end of Verde Valley School Road is only the place the trail meets the road).
choice    From the landmark's nearest junction (within its "near" distance), the shortest walk to every start
          within 7 km. Each start is scored by walking distance, more for an unnamed start and for road
          walking. Routes are then taken best first, but only if they are different: less than 30% of their
          distance shared with a route already taken, leaving out the last 600 m (the final climb is often the
          same), and a start at least 400 m from the starts already taken. At most 3 per landmark.
skipped   A walk under 400 m one way, and one that is just an existing trail from its own start (that trail
          already lists it).
name      "<landmark> via <the named trail that carries most of the walk>", without "Trail"; the
          landmark's own trail is passed over when another carries at least a quarter of the walk.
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
         near_by_kind: Dict[str, float], log=print) -> List[dict]:
    """[{"to": name, "kind", "to_coord", "start_kind", "start_name", "steps": [(edge, fwd)], "one_way": m, "name"}]"""
    if not starts or not net["edges"]:
        return []
    adj = network._adjacency(net)
    nodes = np.array(net["nodes"], dtype=float)
    ntree = STRtree(shapely.points(nodes))
    edges = net["edges"]
    names = [network.line_name(trails, net, e[0]) for e in edges]
    cost = [1.6 if network.is_road(nm) else 1.0 for nm in names]
    trail_start = {}
    for t in trails:
        trail_start.setdefault(t["name"], []).append(t["start"])
    out = []
    seen = set()
    for c, name, kind in landmarks:
        if not name or kind not in VIA_KINDS or (name, kind) in seen:
            continue
        seen.add((name, kind))
        reach = near_by_kind.get(kind, 150)
        i = ntree.query_nearest(shapely.Point(c), max_distance=reach / 100_000.0)
        if len(i) == 0:
            continue
        dest = int(i[0])
        if haversine_m(c, tuple(nodes[dest])) > reach:
            continue
        tree = _dijkstra(adj, dest, MAX_ONE_WAY_M, cost)
        cands = []
        for n, (d, _, _) in tree.items():
            if n == dest or n not in starts:
                continue
            skind, sname = starts[n]
            # path from the start to the landmark, in walking order
            path, m = [], n
            while tree[m][1] is not None:
                path.append(tree[m][2]); m = tree[m][1]
            one_way = sum(edges[k][5] for k in path)
            if one_way < MIN_ONE_WAY_M:
                continue
            cands.append((d * START_FACTOR[skind], n, skind, sname, path, one_way))
        cands.sort(key=lambda x: x[0])
        taken = []
        for score, n, skind, sname, path, one_way in cands:
            if len(taken) >= MAX_PER_LANDMARK:
                break
            # what this walk shares with ones already taken, leaving out the final stretch to the landmark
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
            # just an existing trail from its own start: that trail already lists it
            if share[top] >= 0.75 * one_way and any(haversine_m(tuple(s), tuple(nodes[n])) < 100 for s in trail_start.get(top, [])):
                continue
            # name it after the approach, not the landmark's own trail, when another carries a real share
            ordered = sorted(share, key=share.get, reverse=True)
            via = ordered[0]
            own = bool(_core(name)) and _core(name) in via.lower()
            if own and sname:
                pass      # mostly the landmark's own trail: named after where it starts
            elif own and len(ordered) > 1 and share[ordered[1]] >= 0.25 * one_way:
                via = ordered[1]
                own = False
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
            taken.append((score, n, skind, sname, path, one_way, early))
            if own and sname:
                title = f"{name} from {sname}"
            else:
                title = f"{name} via {_short(via)}"
            if any(v["name"] == title for v in out if v["to"] == name):
                title += f" from {sname}" if sname else " (longer)"
            out.append({"to": name, "kind": kind, "to_coord": c, "start_kind": skind, "start_name": sname,
                        "steps": steps, "one_way": one_way, "parts": parts, "name": title})
    log(f"suggested hikes to landmarks: {len(out)} to {len({v['to'] for v in out})} landmarks "
        f"from {len(starts)} possible starts ({sum(1 for s in starts.values() if s[0] == 'road')} where a trail meets a road)")
    return out
