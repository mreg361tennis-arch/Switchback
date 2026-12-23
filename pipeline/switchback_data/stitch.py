"""Join trail segments into continuous routes.

Segments that share a name are snapped into a graph. Each connected piece becomes
one trail. The route used for stats and navigation is:
- a loop, when every junction has an even number of trail ends (closed circuit);
- a lollipop loop, when the piece has a cycle and two odd junctions: the stem is
  walked twice (Chinese postman on two odd nodes);
- an out-and-back otherwise, along the longest path between trail ends.
"""
from __future__ import annotations

import heapq
import itertools
from collections import defaultdict
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Sequence, Tuple

from .geo import Coord, haversine_m, line_length_m

SNAP_M = 15.0
BRIDGE_M = 60.0


@dataclass
class Edge:
    id: int
    a: int
    b: int
    coords: List[Coord]
    length: float


@dataclass
class Piece:
    nodes: Dict[int, Coord]
    edges: List[Edge]

    @property
    def total_m(self) -> float:
        return sum(e.length for e in self.edges)


@dataclass
class Route:
    coords: List[Coord]          # the walked route, start to end
    closed: bool                 # ends where it starts
    kind: str                    # loop | lollipop | out_and_back | partial
    display: List[List[Coord]] = field(default_factory=list)  # all segments, for drawing


class _UF:
    def __init__(self):
        self.p: Dict[int, int] = {}

    def find(self, x):
        self.p.setdefault(x, x)
        while self.p[x] != x:
            self.p[x] = self.p[self.p[x]]
            x = self.p[x]
        return x

    def union(self, a, b):
        ra, rb = self.find(a), self.find(b)
        if ra != rb:
            self.p[rb] = ra


def _dedupe(seq: List[Coord]) -> List[Coord]:
    out: List[Coord] = []
    for c in seq:
        if not out or (abs(out[-1][0] - c[0]) > 1e-9 or abs(out[-1][1] - c[1]) > 1e-9):
            out.append(c)
    return out


def split_at_touches(segs: List[List[Coord]], snap_m: float = SNAP_M) -> List[List[Coord]]:
    """Split a segment where another segment's end (or its own) touches its middle,
    so T-junctions and lollipops (a way that ends on itself) become graph nodes."""
    cell = snap_m / 111_000.0 * 2
    for _ in range(5):
        grid: Dict[Tuple[int, int], List[Tuple[int, int]]] = defaultdict(list)
        for si, s in enumerate(segs):
            for vi in range(1, len(s) - 1):
                c = s[vi]
                grid[(int(c[0] / cell), int(c[1] / cell))].append((si, vi))
        cuts: Dict[int, set] = defaultdict(set)
        for s in segs:
            for c in (s[0], s[-1]):
                gx, gy = int(c[0] / cell), int(c[1] / cell)
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        for si, vi in grid.get((gx + dx, gy + dy), []):
                            if haversine_m(c, segs[si][vi]) <= 1.0:
                                cuts[si].add(vi)
        if not cuts:
            break
        out: List[List[Coord]] = []
        for si, s in enumerate(segs):
            if si not in cuts:
                out.append(s)
                continue
            prev = 0
            for vi in sorted(cuts[si]):
                out.append(s[prev:vi + 1])
                prev = vi
            out.append(s[prev:])
        segs = [x for x in out if len(x) >= 2]
    return segs


def build_pieces(segments: Sequence[Sequence[Coord]], snap_m: float = SNAP_M,
                 bridge_m: float = BRIDGE_M) -> List[Piece]:
    segs = [_dedupe(list(s)) for s in segments]
    segs = [s for s in segs if len(s) >= 2 and line_length_m(s) > 0.5]
    segs = split_at_touches(segs, snap_m)
    if not segs:
        return []
    # endpoints, snapped with union-find (grid bucket for speed)
    ends: List[Coord] = []
    for s in segs:
        ends.append(s[0])
        ends.append(s[-1])
    uf = _UF()
    cell = snap_m / 111_000.0 * 2
    grid: Dict[Tuple[int, int], List[int]] = defaultdict(list)
    for i, c in enumerate(ends):
        uf.find(i)
        gx, gy = int(c[0] / cell), int(c[1] / cell)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for j in grid.get((gx + dx, gy + dy), []):
                    if haversine_m(c, ends[j]) <= snap_m:
                        uf.union(i, j)
        grid[(gx, gy)].append(i)
    node_of = {i: uf.find(i) for i in range(len(ends))}
    nodes: Dict[int, Coord] = {}
    for i, c in enumerate(ends):
        nodes.setdefault(node_of[i], c)
    edges: List[Edge] = []
    for k, s in enumerate(segs):
        a, b = node_of[2 * k], node_of[2 * k + 1]
        coords = [nodes[a]] + s[1:-1] + [nodes[b]]
        if a == b and line_length_m(coords) < 2 * snap_m:
            continue
        edges.append(Edge(len(edges), a, b, coords, line_length_m(coords)))

    # components
    def components():
        uf2 = _UF()
        for e in edges:
            uf2.union(e.a, e.b)
        comp: Dict[int, List[Edge]] = defaultdict(list)
        for e in edges:
            comp[uf2.find(e.a)].append(e)
        return list(comp.values())

    comps = components()
    # bridge small gaps between components (road crossings, data gaps)
    changed = True
    while changed and len(comps) > 1:
        changed = False
        best = None
        for (i, ci), (j, cj) in itertools.combinations(enumerate(comps), 2):
            ni = {n for e in ci for n in (e.a, e.b)}
            nj = {n for e in cj for n in (e.a, e.b)}
            for a in ni:
                for b in nj:
                    d = haversine_m(nodes[a], nodes[b])
                    if d <= bridge_m and (best is None or d < best[0]):
                        best = (d, a, b)
        if best:
            d, a, b = best
            edges.append(Edge(len(edges), a, b, [nodes[a], nodes[b]], d))
            comps = components()
            changed = True
    pieces = []
    for comp in comps:
        ids = {n for e in comp for n in (e.a, e.b)}
        pieces.append(Piece({n: nodes[n] for n in ids}, comp))
    return pieces


def _adj(edges: Sequence[Edge]):
    adj: Dict[int, List[Edge]] = defaultdict(list)
    for e in edges:
        adj[e.a].append(e)
        if e.b != e.a:
            adj[e.b].append(e)
    return adj


def _degree(edges: Sequence[Edge]) -> Dict[int, int]:
    deg: Dict[int, int] = defaultdict(int)
    for e in edges:
        deg[e.a] += 1
        deg[e.b] += 1
    return deg


def _dijkstra(edges: Sequence[Edge], src: int):
    adj = _adj(edges)
    dist = {src: 0.0}
    prev: Dict[int, Tuple[int, Edge]] = {}
    pq = [(0.0, src)]
    while pq:
        d, u = heapq.heappop(pq)
        if d > dist.get(u, float("inf")):
            continue
        for e in adj[u]:
            v = e.b if e.a == u else e.a
            nd = d + e.length
            if nd < dist.get(v, float("inf")):
                dist[v] = nd
                prev[v] = (u, e)
                heapq.heappush(pq, (nd, v))
    return dist, prev


def _path_edges(prev, src, dst) -> List[Edge]:
    out = []
    cur = dst
    while cur != src:
        u, e = prev[cur]
        out.append(e)
        cur = u
    out.reverse()
    return out


def _orient(e: Edge, frm: int) -> List[Coord]:
    return list(e.coords) if e.a == frm else list(reversed(e.coords))


def _walk(edge_seq: List[Tuple[Edge, int]]) -> List[Coord]:
    coords: List[Coord] = []
    for e, frm in edge_seq:
        c = _orient(e, frm)
        coords.extend(c if not coords else c[1:])
    return coords


def _euler(edges: List[Edge], start: int) -> List[Tuple[Edge, int]]:
    """Hierholzer; edges may repeat (duplicated copies have distinct ids)."""
    adj = _adj(edges)
    used = set()
    stack: List[Tuple[int, Optional[Tuple[Edge, int]]]] = [(start, None)]
    out: List[Tuple[Edge, int]] = []
    ptr: Dict[int, int] = defaultdict(int)
    while stack:
        v, via = stack[-1]
        lst = adj[v]
        while ptr[v] < len(lst) and lst[ptr[v]].id in used:
            ptr[v] += 1
        if ptr[v] < len(lst):
            e = lst[ptr[v]]
            used.add(e.id)
            w = e.b if e.a == v else e.a
            stack.append((w, (e, v)))
        else:
            stack.pop()
            if via:
                out.append(via)
    out.reverse()
    return out


def route_for_piece(piece: Piece, start_hints: Sequence[Coord] = ()) -> Route:
    edges = piece.edges
    display = [e.coords for e in edges]
    deg = _degree(edges)
    odd = [n for n, d in deg.items() if d % 2 == 1]
    leaves = [n for n, d in deg.items() if d == 1]

    def nearest(cands: Sequence[int]) -> int:
        if not start_hints:
            return cands[0]
        return min(cands, key=lambda n: min(haversine_m(piece.nodes[n], h) for h in start_hints))

    n_nodes = len(piece.nodes)
    has_cycle = len(edges) >= n_nodes

    if not odd:
        start = nearest(sorted(piece.nodes))
        seq = _euler(list(edges), start)
        return Route(_walk(seq), True, "loop", display)

    if len(odd) == 2 and has_cycle:
        a, b = odd
        start = nearest([a, b])
        other = b if start == a else a
        dist, prev = _dijkstra(edges, start)
        dup = []
        next_id = max(e.id for e in edges) + 1
        for e in _path_edges(prev, start, other):
            dup.append(Edge(next_id, e.a, e.b, e.coords, e.length))
            next_id += 1
        seq = _euler(list(edges) + dup, start)
        return Route(_walk(seq), True, "lollipop", display)

    if len(odd) == 2:
        a, b = odd
        start = nearest([a, b])
        seq = _euler(list(edges), start)
        coords = _walk(seq)
        closed = haversine_m(coords[0], coords[-1]) <= SNAP_M * 2
        return Route(coords, closed, "loop" if closed else "out_and_back", display)

    # a loop with side spurs ("several spurs", as park maps put it): walk the loop, plus the stem from the
    # trailhead when it starts on a spur. Only when the loop is most of the trail.
    if has_cycle:
        r = _loop_with_spurs(piece, nearest)
        if r is not None:
            return r

    # branching network: longest of the shortest paths between ends
    ends = leaves or odd
    best = None
    for s in ends:
        dist, prev = _dijkstra(edges, s)
        for t in ends:
            if t != s and t in dist and (best is None or dist[t] > best[0]):
                best = (dist[t], s, t, prev)
    if best is None:
        e = edges[0]
        return Route(list(e.coords), False, "partial", display)
    _, s, t, prev = best
    # orient so the route starts near a trailhead
    if start_hints and nearest([s, t]) == t:
        s, t = t, s
        _, prev = _dijkstra(edges, s)
    path = _path_edges(prev, s, t)
    seq = []
    cur = s
    for e in path:
        seq.append((e, cur))
        cur = e.b if e.a == cur else e.a
    return Route(_walk(seq), False, "out_and_back", display)


def _loop_with_spurs(piece: Piece, nearest) -> Optional[Route]:
    edges = list(piece.edges)
    display = [e.coords for e in edges]
    core = list(edges)
    while True:   # trim spurs: drop edges with a dead end until none is left
        deg = _degree(core)
        trimmed = [e for e in core if deg[e.a] > 1 and deg[e.b] > 1]
        if len(trimmed) == len(core):
            break
        core = trimmed
    if not core:
        return None
    deg = _degree(core)
    if any(d % 2 for d in deg.values()):
        return None   # more than one loop, or a figure eight: leave it to the general rule
    total = sum(e.length for e in edges)
    if sum(e.length for e in core) < 0.5 * total:
        return None
    core_nodes = set(deg)
    start = nearest(sorted(piece.nodes))
    if start in core_nodes:
        return Route(_walk(_euler(core, start)), True, "loop", display)
    dist, prev = _dijkstra(edges, start)
    join = min((n for n in core_nodes if n in dist), key=lambda n: dist[n], default=None)
    if join is None:
        return None
    stem = _path_edges(prev, start, join)
    seq = []
    cur = start
    for e in stem:
        seq.append((e, cur))
        cur = e.b if e.a == cur else e.a
    seq += _euler(core, join)
    for e in reversed(stem):
        seq.append((e, cur))
        cur = e.b if e.a == cur else e.a
    return Route(_walk(seq), True, "lollipop", display)
