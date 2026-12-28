"""The trail network: where trails meet, as a graph the app can route on, and the loops built from it.

Nodes are places where trails touch (crossings, T-junctions, shared ends, a trail's own start and end).
Each edge is a stretch of one trail between two nodes: [trail index, from along, to along, from node,
to node, length m]. "along" is metres from the start of that trail's line, measured the way the app
measures it, so the app can cut the line itself.

Loops ("combos") are found here too: from each trail's start, out along a short stem to a cycle of
two or more named trails and back. Stats are computed from the stitched line in walking direction
(never by adding up the trails' own numbers), and each loop is given the direction that climbs the
steeper side and descends the gentler one.
"""
from __future__ import annotations

import heapq
import math
import re
from collections import Counter, defaultdict
from typing import Dict, List, Optional, Sequence, Tuple

import numpy as np
from shapely import STRtree
from shapely.geometry import LineString, MultiLineString, MultiPoint, Point, GeometryCollection
from shapely.ops import linemerge, unary_union

from .geo import line_length_m

from .geo import haversine_m

Coord = Tuple[float, float]

TOUCH_M = 8.0        # trails this close meet
NODE_MERGE_M = 12.0  # contact points this close are one junction
END_SNAP_M = 15.0    # a trail ending this close to another joins it


class _Proj:
    def __init__(self, lat0: float):
        self.kx = 111_320.0 * math.cos(math.radians(lat0))
        self.ky = 110_540.0

    def fwd(self, coords):
        return [(x * self.kx, y * self.ky) for x, y in coords]

    def inv(self, p):
        return (p[0] / self.kx, p[1] / self.ky)


def _cum(coords: Sequence[Coord]) -> List[float]:
    out = [0.0]
    for a, b in zip(coords, coords[1:]):
        out.append(out[-1] + haversine_m(a, b))
    return out


class _Line:
    """A trail line in projected metres, with conversion from projected length to haversine along."""

    def __init__(self, coords, proj: _Proj):
        self.coords = [tuple(c) for c in coords]
        self.xy = proj.fwd(self.coords)
        self.geom = LineString(self.xy)
        self.cum = _cum(self.coords)
        seg = [math.dist(a, b) for a, b in zip(self.xy, self.xy[1:])]
        self.pcum = [0.0]
        for s in seg:
            self.pcum.append(self.pcum[-1] + s)
        self.length = self.cum[-1]

    def along(self, p: Point) -> float:
        d = self.geom.project(p)
        i = max(0, min(len(self.pcum) - 2, int(np.searchsorted(self.pcum, d, side="right") - 1)))
        seg = self.pcum[i + 1] - self.pcum[i]
        t = 0.0 if seg <= 0 else (d - self.pcum[i]) / seg
        return self.cum[i] + t * (self.cum[i + 1] - self.cum[i])

    def point(self, along: float) -> Coord:
        a = max(0.0, min(self.length, along))
        i = max(0, min(len(self.cum) - 2, int(np.searchsorted(self.cum, a, side="right") - 1)))
        seg = self.cum[i + 1] - self.cum[i]
        t = 0.0 if seg <= 0 else (a - self.cum[i]) / seg
        (x0, y0), (x1, y1) = self.coords[i], self.coords[i + 1]
        return (x0 + (x1 - x0) * t, y0 + (y1 - y0) * t)

    def slice(self, a0: float, a1: float) -> List[Coord]:
        rev = a1 < a0
        lo, hi = (a1, a0) if rev else (a0, a1)
        pts = [self.point(lo)] + [c for c, d in zip(self.coords, self.cum) if lo < d < hi] + [self.point(hi)]
        return pts[::-1] if rev else pts


def _contacts(g: LineString, h: LineString) -> List[Point]:
    out: List[Point] = []
    inter = g.intersection(h)
    def collect(x):
        if x.is_empty:
            return
        if isinstance(x, Point):
            out.append(x)
        elif isinstance(x, (MultiPoint, GeometryCollection, MultiLineString)):
            for y in x.geoms:
                collect(y)
        elif isinstance(x, LineString):   # a shared stretch: both its ends are junctions
            out.append(Point(x.coords[0])); out.append(Point(x.coords[-1]))
    collect(inter)
    # ends that stop just short of the other trail
    for e in (Point(g.coords[0]), Point(g.coords[-1])):
        if h.distance(e) <= END_SNAP_M:
            out.append(h.interpolate(h.project(e)))
    for e in (Point(h.coords[0]), Point(h.coords[-1])):
        if g.distance(e) <= END_SNAP_M:
            out.append(e)
    return out


def useful_connectors(trails: List[dict], connectors: List[List[Coord]]) -> List[List[Coord]]:
    """Unnamed paths that touch a listed trail, plus unnamed paths touching those (two steps out),
    so short links like a trailhead lot path join trails into loops."""
    if not trails or not connectors:
        return []
    proj = _Proj(float(np.mean([t["start"][1] for t in trails])))
    named = [LineString(proj.fwd(t["coords"])) for t in trails]
    tree = STRtree(named)
    cgeo = [LineString(proj.fwd(c)) for c in connectors if len(c) > 1]
    cons = [c for c in connectors if len(c) > 1]
    keep = {i for i, g in enumerate(cgeo) if len(tree.query(g, predicate="dwithin", distance=TOUCH_M))}
    ctree = STRtree(cgeo)
    for _ in range(2):
        frontier = set()
        for i in keep:
            for j in ctree.query(cgeo[i], predicate="dwithin", distance=TOUCH_M):
                if int(j) not in keep:
                    frontier.add(int(j))
        keep |= frontier
    return [cons[i] for i in sorted(keep)]


def build(trails: List[dict], connectors: Optional[List[List[Coord]]] = None,
          connector_scales: Optional[List[float]] = None) -> dict:
    """Returns {"nodes": [[lon, lat]], "edges": [[line_index, a0, a1, n0, n1, length]], "connectors": [...]}.
    Line indexes below len(trails) are trails; the rest are unnamed connectors, in order."""
    if not trails:
        return {"nodes": [], "edges": [], "connectors": []}
    proj = _Proj(float(np.mean([t["start"][1] for t in trails])))
    connectors = connectors or []
    lines = [_Line(t["coords"], proj) for t in trails] + [_Line(c, proj) for c in connectors]
    tree = STRtree([l.geom for l in lines])
    cuts: Dict[int, List[Tuple[float, Tuple[float, float]]]] = defaultdict(list)   # trail -> (along, xy)
    for i, li in enumerate(lines):
        cuts[i].append((0.0, li.xy[0]))
        cuts[i].append((li.length, li.xy[-1]))
        if li.length > 4 * NODE_MERGE_M and math.dist(li.xy[0], li.xy[-1]) <= NODE_MERGE_M:
            # a loop whose ends meet: a node half way round, so the loop keeps its edges when no other
            # line touches it away from its start (otherwise both ends are one node and it drops out)
            half = li.pcum[-1] / 2
            mp = li.geom.interpolate(half)
            cuts[i].append((float(np.interp(half, li.pcum, li.cum)), (mp.x, mp.y)))
        for j in tree.query(li.geom.buffer(END_SNAP_M)):
            j = int(j)
            if j <= i:
                continue
            lj = lines[j]
            for p in _contacts(li.geom, lj.geom):
                # place the contact on both lines
                pi = li.geom.interpolate(li.geom.project(p))
                pj = lj.geom.interpolate(lj.geom.project(p))
                if pi.distance(pj) > END_SNAP_M:
                    continue
                cuts[i].append((li.along(pi), (pi.x, pi.y)))
                cuts[j].append((lj.along(pj), (pj.x, pj.y)))
    # cluster contact points into nodes
    all_pts = [xy for i in cuts for _, xy in cuts[i]]
    node_xy: List[Tuple[float, float]] = []
    grid: Dict[Tuple[int, int], List[int]] = defaultdict(list)
    def node_for(xy):
        gx, gy = int(xy[0] // NODE_MERGE_M), int(xy[1] // NODE_MERGE_M)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for n in grid[(gx + dx, gy + dy)]:
                    if math.dist(node_xy[n], xy) <= NODE_MERGE_M:
                        return n
        node_xy.append(xy)
        grid[(gx, gy)].append(len(node_xy) - 1)
        return len(node_xy) - 1
    for xy in all_pts:
        node_for(xy)
    edges = []
    for i, li in enumerate(lines):
        pts = sorted(cuts[i])
        merged: List[Tuple[float, int]] = []
        for a, xy in pts:
            n = node_for(xy)
            if merged and (merged[-1][1] == n or a - merged[-1][0] < 1.0):
                continue
            merged.append((a, n))
        for (a0, n0), (a1, n1) in zip(merged, merged[1:]):
            if a1 - a0 >= 1.0 and n0 != n1:
                # length on the full line and the slope (the trail's len_scale); a0/a1 stay metres along the drawn line
                sc = (float(trails[i].get("len_scale") or 1.0) if i < len(trails)
                      else float(connector_scales[i - len(trails)]) if connector_scales and i - len(trails) < len(connector_scales)
                      else 1.0)
                edges.append([i, round(a0, 1), round(a1, 1), n0, n1, round((a1 - a0) * sc, 1)])
    nodes = [[round(c, 6) for c in proj.inv(xy)] for xy in node_xy]
    return {"nodes": nodes, "edges": edges, "_lines": lines, "connectors": connectors, "n_trails": len(trails)}


# MARK: loops

MIN_LOOP_M = 1609.0        # 1 mile
MAX_LOOP_M = 15 * 1609.344
MAX_GAIN_M = 3500 / 3.28084
MAX_STEM_M = 1500.0
MAX_EDGES = 10


def line_name(trails: List[dict], net: dict, ti: int) -> str:
    return trails[ti]["name"] if ti < net.get("n_trails", len(trails)) else ""


def _adjacency(net: dict):
    adj = defaultdict(list)
    for k, (ti, a0, a1, n0, n1, ln) in enumerate(net["edges"]):
        adj[n0].append((n1, k, ln))
        adj[n1].append((n0, k, ln))
    return adj


def _cycles_through(v: int, adj, budget: float, limit: int = 4000):
    """Simple cycles through node v (as edge lists), each at most `budget` metres and MAX_EDGES edges."""
    out = []
    count = 0
    stack = [(v, [], {v}, 0.0)]
    while stack and count < limit:
        node, path, seen, dist = stack.pop()
        count += 1
        for nxt, k, ln in adj[node]:
            if path and k == path[-1]:
                continue
            nd = dist + ln
            if nd > budget:
                continue
            if nxt == v and len(path) >= 1:
                if k not in path:
                    out.append(path + [k])
                continue
            if nxt in seen or len(path) + 1 >= MAX_EDGES:
                continue
            stack.append((nxt, path + [k], seen | {nxt}, nd))
    return out


def _stems(start: int, adj, max_m: float = MAX_STEM_M):
    """Shortest paths from a trailhead node to nearby nodes: node -> (dist, edge list)."""
    best = {start: (0.0, [])}
    pq = [(0.0, start, [])]
    while pq:
        d, n, path = heapq.heappop(pq)
        if d > best[n][0]:
            continue
        for nxt, k, ln in adj[n]:
            nd = d + ln
            if nd <= max_m and nd < best.get(nxt, (math.inf,))[0]:
                best[nxt] = (nd, path + [k])
                heapq.heappush(pq, (nd, nxt, path + [k]))
    return best


def _walk(net: dict, start: int, edge_list: List[int]):
    """Edge list from a node -> [(edge index, forward?)] in walking order."""
    out, at = [], start
    for k in edge_list:
        ti, a0, a1, n0, n1, ln = net["edges"][k]
        if n0 == at:
            out.append((k, True)); at = n1
        elif n1 == at:
            out.append((k, False)); at = n0
        else:
            return None
    return out


def stitched(net: dict, steps) -> List[Coord]:
    lines = net["_lines"]
    pts: List[Coord] = []
    for k, fwd in steps:
        ti, a0, a1, *_ = net["edges"][k]
        seg = lines[ti].slice(a0, a1) if fwd else lines[ti].slice(a1, a0)
        pts += seg if not pts else seg[1:]
    return pts


CONNECTOR = re.compile(r"\b(access|connector|parking|link|spur|cut-?off|tie)\b", re.I)


def loop_name(trails: List[dict], net: dict, steps) -> Tuple[str, List[str]]:
    """'Soldier Pass to Brins Mesa Loop': the named trails in walking order that carry at least 10%
    of the distance, at most three, with 'Trail' dropped."""
    share: Dict[str, float] = defaultdict(float)
    order: List[str] = []
    total = 0.0
    # name the loop itself, not the stem walked out and back to it ("Parking Access" to Baldwin)
    once = Counter(k for k, _ in steps)
    cycle = [st for st in steps if once[st[0]] == 1]
    for k, _ in (cycle or steps):
        ti, a0, a1, n0, n1, ln = net["edges"][k]
        nm = line_name(trails, net, ti)
        share[nm] += ln; total += ln
        if nm and nm not in order:
            order.append(nm)
    keep = [n for n in order if share[n] >= 0.1 * total]
    # short links (Parking Access, Baldwin Access, a connector) don't name a loop when a real trail is in it
    real = [n for n in keep if not (CONNECTOR.search(n) and share[n] < 0.25 * total and share[n] < 1000)]
    keep = (real if real else keep)[:3]
    short = [n.replace(" Trail", "").replace(" trail", "").strip() for n in keep]
    joined = " to ".join(short)
    # "Tea Cup to Sugar Loaf Loop", not "... Loop Loop"
    return (joined if joined.lower().endswith(" loop") else joined + " Loop"), keep


ROAD = re.compile(r"^(fr|fs|nfr|co|forest (service )?road|forest road|county)\b|\broad\b|\brd\b|\bstreet\b|\bdrive\b|^[a-z]{1,3} ?\d", re.I)


def is_road(name: str) -> bool:
    return bool(ROAD.search(name or ""))


def _tree(start: int, adj, max_m: float, cost=None):
    """Shortest-path tree from a trailhead: node -> (dist, parent node, parent edge). `cost` can make
    some edges (roads) count for more than their length, so trails are preferred."""
    best = {start: (0.0, None, None)}
    pq = [(0.0, start)]
    while pq:
        d, n = heapq.heappop(pq)
        if d > best[n][0]:
            continue
        for nxt, k, ln in adj[n]:
            nd = d + (ln * cost[k] if cost else ln)
            if nd <= max_m and nd < best.get(nxt, (math.inf,))[0]:
                best[nxt] = (nd, n, k)
                heapq.heappush(pq, (nd, nxt))
    return best


def _path(tree, n):
    edges = []
    while tree[n][1] is not None:
        edges.append(tree[n][2])
        n = tree[n][1]
    return list(reversed(edges))


PER_START_CANDIDATES = 8  # the data build keeps the 5 most scenic of these per start (build.trim_loops)
LOOPS_PER_TRAIL = 1.6   # the loop budget grows with the trails in the region (worldwide data later), not a flat cap
MIN_LOOP_BUDGET = 300


def find_loops(trails: List[dict], net: dict, max_loops: Optional[int] = None, trailheads: Sequence[Coord] = (),
               summits: Sequence[Tuple[Coord, str]] = (), watch: Sequence[Sequence[str]] = (), log=print,
               named_trailheads: Sequence[Coord] = ()) -> List[dict]:
    """Loops from each trailhead: for every stretch of trail that isn't on the shortest-path tree from
    the trailhead, go out the shortest way to one end of it, along it, and back the shortest way from the
    other end. The part both ways share is the stem, walked out and back. Best first."""
    adj = _adjacency(net)
    E = net["edges"]
    if max_loops is None:
        listed = sum(1 for t in trails[:net.get("n_trails", len(trails))] if not is_road(t["name"]))
        max_loops = max(MIN_LOOP_BUDGET, int(LOOPS_PER_TRAIL * listed))
    tname = lambda k: line_name(trails, net, E[k][0])
    def watched(parts):
        return [w for w in watch if all(any(x.lower() in p.lower() for p in parts) for x in w)]
    start_nodes = {}
    for k, (ti, a0, a1, n0, n1, ln) in enumerate(E):
        if a0 == 0.0 and ti < net["n_trails"] and not is_road(trails[ti]["name"]):
            start_nodes.setdefault(n0, ti)
    # a loop found from several trail starts is walked from a mapped trailhead or car park if one is a
    # start, then from the start whose own trail carries most of the loop
    at_th = lambda n: False
    if trailheads:
        proj = _Proj(float(np.mean([t["start"][1] for t in trails])))
        th = STRtree([Point(proj.fwd([c])[0]) for c in trailheads])
        def at_th(n):
            p = Point(proj.fwd([tuple(net["nodes"][n])])[0])
            return len(th.query(p, predicate="dwithin", distance=200.0)) > 0
    at_named = lambda n: False
    if named_trailheads:
        proj2 = _Proj(float(np.mean([t["start"][1] for t in trails])))
        nth = STRtree([Point(proj2.fwd([c])[0]) for c in named_trailheads])
        def at_named(n):
            p = Point(proj2.fwd([tuple(net["nodes"][n])])[0])
            return len(nth.query(p, predicate="dwithin", distance=100.0)) > 0
    road_cost = [2.0 if is_road(tname(k)) else 1.0 for k in range(len(E))]
    best: Dict[frozenset, tuple] = {}
    for s in start_nodes:
        tree = _tree(s, adj, MAX_LOOP_M, road_cost)
        s_trail = trails[start_nodes[s]]["name"]
        s_th = at_th(s)
        for k, (ti, a0, a1, n0, n1, ln) in enumerate(E):
            if n0 not in tree or n1 not in tree:
                continue
            if tree[n1][2] == k or tree[n0][2] == k:
                continue   # on the tree itself
            p0, p1 = _path(tree, n0), _path(tree, n1)
            common = 0
            while common < min(len(p0), len(p1)) and p0[common] == p1[common]:
                common += 1
            stem = p0[:common]
            stem_m = sum(E[x][5] for x in stem)
            if stem_m > MAX_STEM_M:
                continue
            cyc = p0[common:] + [k] + list(reversed(p1[common:]))
            if len(cyc) < 2:
                continue
            key = frozenset(cyc)
            fwd = _walk(net, s, p0 + [k] + list(reversed(p1)))
            if fwd is None:
                continue
            length = sum(E[x][5] for x, _ in fwd)
            if not (MIN_LOOP_M <= length <= MAX_LOOP_M):
                continue
            share = defaultdict(float)
            for x in cyc:
                share[tname(x)] += E[x][5]
            cyc_len = sum(share.values())
            trail_share = sum(v for n, v in share.items() if n and not is_road(n)) + 0.5 * share.get("", 0.0)
            if trail_share < 0.6 * cyc_len:
                continue   # mostly roads
            mi = length / 1609.344
            distinct = len([n for n in share if n])
            start_share = sum(E[x][5] for x, _ in fwd if tname(x) == s_trail) / length
            pref = (0 if s_th else 1, -round(start_share, 2), stem_m)
            if key in best and best[key][0] <= pref:
                continue
            name, parts = loop_name(trails, net, [st for st in fwd if tname(st[0]) and not is_road(tname(st[0]))])
            if len(parts) < 2:
                continue
            score = (abs(len(parts) - 2.5) * 1.5 + (0 if 2.5 <= mi <= 10 else 2 if mi < 2.5 else 1)
                     + stem_m / 800 + (1 - trail_share / cyc_len) * 3 + max(0, distinct - 3) * 0.7)
            best[key] = (pref, score, {"steps": fwd, "start_node": s, "name": name, "parts": parts,
                                       "length": length, "stem": stem_m, "start_share": start_share,
                                       "start_rank": 0 if at_named(s) else (1 if s_th else 2)})
    # one loop per name: the one from a trailhead, then the best-scored
    by_name: Dict[str, tuple] = {}
    for pref, score, f in best.values():
        cur = by_name.get(f["name"])
        if cur is None or (pref[0], score) < (cur[0][0], cur[1]):
            by_name[f["name"]] = (pref, score, f)
    # loops that start at a trailhead or car park first: those are the ones people walk
    ranked = sorted(by_name.values(), key=lambda x: (x[0][0], x[1]))
    for w in watch:   # why a loop someone expects is or isn't there (build log only)
        cands = [f for _, _, f in best.values() if watched(f["parts"]) and w in watched(f["parts"])]
        log(f"watch {w}: {len(cands)} candidate loops; "
            + "; ".join(f"{f['name']} {f['length'] / 1609.344:.2f} mi stem {f['stem']:.0f} m" for f in sorted(cands, key=lambda f: f['length'])[:6]))
    # near-duplicates: two loops sharing 70% or more of their length (Dice on the stretches walked) are one
    # loop seen from two starts ("Soldier to Bridge" and "Bridge to Soldier"). Keep the one that starts at a
    # named trailhead, then at a car park, then the one whose first trail carries most of it.
    def edge_set(f):
        # the loop itself, without the stem walked out and back: the same loop from a farther lot is a twin
        c = Counter(k for k, _ in f["steps"])
        return {k for k, n in c.items() if n == 1}
    # a named start first, then the shortest walk in from it (to the nearest 400 m), then the start's own trail
    order = sorted(ranked, key=lambda x: (x[2]["start_rank"], round(x[2]["stem"] / 400), -x[2]["start_share"], x[1]))
    keep_ids, by_edge, kept_len = set(), defaultdict(list), {}
    n_dupes = 0
    for _, _, f in order:
        es = edge_set(f)
        tot = sum(E[k][5] for k in es)
        shared = defaultdict(float)
        for k in es:
            for j in by_edge[k]:
                shared[j] += E[k][5]
        twin = next((j for j, sh in shared.items() if 2 * sh / (tot + kept_len[j][0]) >= DUPLICATE_SHARE), None)
        if twin is not None:
            kept_len[twin][1].setdefault("dupes", []).append(f)
            n_dupes += 1
            for w in watched(f["parts"]):
                log(f"watch {w}: {f['name']} ({f['length'] / 1609.344:.2f} mi) is the same loop as "
                    f"{kept_len[twin][1]['name']} ({kept_len[twin][1]['length'] / 1609.344:.2f} mi)")
            continue
        keep_ids.add(id(f))
        kept_len[id(f)] = (tot, f)
        for k in es:
            by_edge[k].append(id(f))
    log(f"near-duplicate loops folded into another: {n_dupes} of {len(ranked)}")
    ranked = [x for x in ranked if id(x[2]) in keep_ids]
    out, per_start = [], defaultdict(int)
    dropped = {"per_start": 0, "budget": 0}
    for _, _, f in ranked:
        if per_start[f["start_node"]] >= PER_START_CANDIDATES:
            dropped["per_start"] += 1
            for w in watched(f["parts"]):
                log(f"watch {w}: dropped {f['name']} (start already has 5 loops)")
            continue
        if len(out) >= max_loops:
            dropped["budget"] += 1
            for w in watched(f["parts"]):
                log(f"watch {w}: dropped {f['name']} (loop budget {max_loops} reached)")
            continue
        per_start[f["start_node"]] += 1
        out.append(f)
    log(f"loop budget {max_loops}: kept {len(out)} of {len(ranked)} named loops; "
        f"dropped {dropped['per_start']} (5 per start), {dropped['budget']} (budget)")
    return out + add_summit_spurs(out, trails, net, summits)


DUPLICATE_SHARE = 0.70   # loops sharing this much of their combined length are the same loop
SPUR_MAX_M = 1300.0   # a side path up to a summit or viewpoint, walked out and back
SPUR_MIN_M = 150.0    # shorter is a step off the trail, not a side trip
SUMMIT_NEAR_M = 150.0


def add_summit_spurs(loops: List[dict], trails: List[dict], net: dict, summits: Sequence[Tuple[Coord, str]]) -> List[dict]:
    """For a loop with a dead-end side path that ends at a named peak or viewpoint (Sugar Loaf Loop and the
    path up Sugar Loaf), a second version that goes up and back at that junction: 'X Loop with Y'."""
    if not summits:
        return []
    adj = _adjacency(net)
    E = net["edges"]
    proj = _Proj(float(np.mean([t["start"][1] for t in trails])))
    tree = STRtree([Point(proj.fwd([c])[0]) for c, _ in summits])
    out = []
    for f in loops:
        steps = f["steps"]
        on_loop = {k for k, _ in steps}
        at = f["start_node"]
        nodes = [at]
        for k, fwd in steps:
            nodes.append(E[k][4] if fwd else E[k][3])
        best = None
        for i, n in enumerate(nodes[:-1]):
            for nxt, k, ln in adj[n]:
                if k in on_loop:
                    continue
                path, cur, dist, prev = [k], nxt, ln, k
                while len(adj[cur]) == 2 and dist < SPUR_MAX_M:
                    nn, kk, l2 = next(x for x in adj[cur] if x[1] != prev)
                    path.append(kk); cur, prev, dist = nn, kk, dist + l2
                if len(adj[cur]) != 1 or dist > SPUR_MAX_M or dist < SPUR_MIN_M or set(path) & on_loop:
                    continue
                p = Point(proj.fwd([tuple(net["nodes"][cur])])[0])
                hits = tree.query(p, predicate="dwithin", distance=SUMMIT_NEAR_M)
                if len(hits) == 0:
                    continue
                name = summits[int(min(hits, key=lambda h: tree.geometries[h].distance(p)))][1]
                if best is None or dist < best[2]:
                    best = (i, path, dist, name, n)
        if best is None:
            continue
        i, path, dist, name, n = best
        go = _walk(net, n, path)
        if go is None or f["length"] + 2 * dist > MAX_LOOP_M:
            continue
        back = [(k, not fw) for k, fw in reversed(go)]
        new_steps = steps[:i] + go + back + steps[i:]
        base = f["name"][:-5] if f["name"].endswith(" Loop") else f["name"]
        out.append({**f, "steps": new_steps, "name": f"{base} Loop with {name}", "length": f["length"] + 2 * dist,
                    "spur": {"name": name, "m": round(dist)}, "_base": f})
    return out


def max_downhill_grade(dists, eles, window: float = 150.0) -> float:
    """Steepest descent over any `window` metres (positive number)."""
    worst = 0.0
    j = 0
    for i in range(len(dists)):
        while j < len(dists) and dists[j] - dists[i] < window:
            j += 1
        if j >= len(dists):
            break
        worst = max(worst, (eles[i] - eles[j]) / max(1.0, dists[j] - dists[i]))
    return worst


# MARK: pieces and road links for the walking network

PIECE_MIN_M = 25.0
ROAD_LINK_M = 400.0     # trailhead to trail along a road
ROAD_NEAR_M = 40.0      # a trailhead this close to a road uses it
ROAD_TOUCH_M = 25.0     # a road this close to a trail meets it
ROAD_PAIR_M = 600.0     # trailhead to trailhead along a road


EDGE_OVERLAP_M = 10.0   # a neighbouring square's trail this close to a line of ours is that line, not a second one


def edge_lines(edge_trails: List[dict], ours: List[List[Coord]]) -> List[Tuple[str, List[Coord], float]]:
    """The parts of trails that start in a neighbouring square (within the read margin) that no line of this square
    already covers: (name, coords, len_scale). Shorter trails go first, so a long-distance route laid over local
    trails (Arizona Trail, Hayduke) adds only what the local ones leave out, and every stretch is in the network once.
    A part's ends stay within END_SNAP_M of the line it leaves, so it joins there."""
    if not edge_trails:
        return []
    proj = _Proj(float(np.mean([t["start"][1] for t in edge_trails])))
    taken = [LineString(proj.fwd(c)).buffer(EDGE_OVERLAP_M) for c in ours if len(c) > 1]
    tree_geoms = list(taken)
    out: List[Tuple[str, List[Coord], float]] = []
    for t in sorted(edge_trails, key=lambda t: (line_length_m(t["coords"]), t["name"])):
        g = LineString(proj.fwd(t["coords"]))
        near = [h for h in STRtree(tree_geoms).query(g)] if tree_geoms else []
        left = g.difference(unary_union([tree_geoms[int(i)] for i in near])) if len(near) else g
        if left.is_empty:
            continue
        if left.geom_type == "MultiLineString":
            left = linemerge(left)
        for part in getattr(left, "geoms", [left]):
            if part.geom_type != "LineString" or part.length < PIECE_MIN_M:
                continue
            out.append((t["name"], [proj.inv(c) for c in part.coords], float(t.get("len_scale") or 1.0)))
            tree_geoms.append(part.buffer(EDGE_OVERLAP_M))
    return out


def trail_pieces(trails: List[dict]) -> List[Tuple[str, List[Coord]]]:
    """Drawn pieces of each trail that its walking line (`coords`) leaves out: branches and parts past a gap.
    They join the walking network as named links, so a hike can use every piece of a trail."""
    out: List[Tuple[str, List[Coord]]] = []
    for t in trails:
        if t.get("source") in ("combo", "via") or len(t.get("coords") or []) < 2:
            continue
        ds = [d for d in (t.get("display") or []) if len(d) > 1]
        if not ds:
            continue
        proj = _Proj(t["start"][1])
        main = LineString(proj.fwd(t["coords"])).buffer(6)
        left = [g for g in (LineString(proj.fwd(d)).difference(main) for d in ds) if not g.is_empty]
        if not left:
            continue
        u = unary_union(left)
        if u.geom_type == "MultiLineString":
            u = linemerge(u)
        for g in getattr(u, "geoms", [u]):
            if g.geom_type != "LineString" or g.length < PIECE_MIN_M:
                continue
            out.append((t["name"], [proj.inv(c) for c in g.coords]))
    return out


def road_links(lines: List[List[Coord]], points: List[Coord], roads: List[List[Coord]],
               pair_points: Optional[List[Coord]] = None) -> List[List[Coord]]:
    """Short cuts of roads from a trailhead or car park that no path reaches (nothing within 30 m) to the nearest
    place along that road where it meets a trail, at most ROAD_LINK_M away. Marked as road on the card."""
    if not lines or not points or not roads:
        return []
    proj = _Proj(float(np.mean([p[1] for p in points])))
    lgeo = [LineString(proj.fwd(c)) for c in lines if len(c) > 1]
    ltree = STRtree(lgeo)
    rgeo = [LineString(proj.fwd(c)) for c in roads if len(c) > 1]
    rtree = STRtree(rgeo)
    out: List[List[Coord]] = []
    seen = set()
    for p in points:
        pt = Point(proj.fwd([p])[0])
        if len(ltree.query(pt, predicate="dwithin", distance=30)):
            continue
        best = None
        for j in rtree.query(pt, predicate="dwithin", distance=ROAD_NEAR_M):
            r = rgeo[int(j)]
            a0 = r.project(pt)
            lo, hi = max(0.0, a0 - ROAD_LINK_M), min(r.length, a0 + ROAD_LINK_M)
            n = max(2, int((hi - lo) / 10) + 1)
            for k in range(n):
                a = lo + (hi - lo) * k / (n - 1)
                q = r.interpolate(a)
                if len(ltree.query(q, predicate="dwithin", distance=ROAD_TOUCH_M)):
                    d = abs(a - a0)
                    if best is None or d < best[0]:
                        best = (d, int(j), a0, a)
        if best is None or best[0] < 5:
            continue
        _, j, a0, a = best
        key = (j, round(min(a0, a) / 20), round(max(a0, a) / 20))
        if key in seen:
            continue
        seen.add(key)
        r = rgeo[j]
        lo, hi = min(a0, a), max(a0, a)
        cut = [r.interpolate(lo)] + [Point(c) for c in r.coords if lo < r.project(Point(c)) < hi] + [r.interpolate(hi)]
        xy = [(c.x, c.y) for c in cut]
        if a < a0:
            xy = xy[::-1]   # from the trailhead
        # end exactly on the trail: the road only comes within ROAD_TOUCH_M of it, more than the 15 m at which lines
        # are joined (the Spur Cross lot's road stopped 20 m short of Spur Cross Trail, so it joined nothing)
        tip = Point(xy[-1])
        near = [lgeo[int(i)] for i in ltree.query(tip, predicate="dwithin", distance=ROAD_TOUCH_M + 1)]
        if near:
            g = min(near, key=lambda h: h.distance(tip))
            q = g.interpolate(g.project(tip))
            if q.distance(tip) > 0.5:
                xy.append((q.x, q.y))
        out.append([proj.inv(c) for c in xy])
    # trailhead to trailhead along one road, up to ROAD_PAIR_M (the Spur Cross lot to the Dragon Fly trailhead);
    # trailheads only, not every car park (a town's lots would join each other by the hundred)
    pts = [Point(q) for q in proj.fwd(points if pair_points is None else pair_points)]
    for i, pa in enumerate(pts):
        for j in range(i + 1, len(pts)):
            pb = pts[j]
            if not (30 < pa.distance(pb) <= ROAD_PAIR_M):
                continue
            for k in rtree.query(pa, predicate="dwithin", distance=ROAD_NEAR_M):
                r = rgeo[int(k)]
                if r.distance(pb) > ROAD_NEAR_M:
                    continue
                a0, a1 = sorted((r.project(pa), r.project(pb)))
                if a1 - a0 > 1.4 * ROAD_PAIR_M or a1 - a0 < 30:
                    continue
                key = (int(k), round(a0 / 20), round(a1 / 20))
                if key in seen:
                    continue
                seen.add(key)
                cut = [r.interpolate(a0)] + [Point(c) for c in r.coords if a0 < r.project(Point(c)) < a1] + [r.interpolate(a1)]
                out.append([proj.inv((c.x, c.y)) for c in cut])
                break
    return out
