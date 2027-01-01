"""Assemble named trails from OSM, NPS and USFS segments, with stats."""
from __future__ import annotations

import hashlib
import math
import re
from collections import defaultdict
from dataclasses import dataclass
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

from shapely.geometry import LineString, MultiLineString, Point, shape
from shapely.ops import unary_union

from .elevation import TerrainSampler, gain_loss, median_filter, smooth
from .geo import Coord, haversine_m, line_length_m, resample, simplify_m
from .stats import slope_factor, summarize
from .stitch import Piece, build_pieces, route_for_piece

STOP_WORDS = {"trail", "tr", "trl", "no", "number", "the"}
MIN_ONE_WAY_M = 150.0


def name_key(name: str) -> str:
    s = name.lower().replace("&", " and ")
    s = re.sub(r"#\s*\d+[a-z]?", " ", s)
    s = re.sub(r"\b(no\.?|number)\s*\d+[a-z]?\b", " ", s)
    s = re.sub(r"\(\s*\d+[a-z]?\s*\)", " ", s)
    s = s.replace("'", "").replace("\u2019", "")
    s = re.sub(r"[^a-z0-9]+", " ", s)
    words = [w for w in s.split() if w not in STOP_WORDS]
    return " ".join(words)


_SMALL = {"a", "an", "and", "of", "the", "to", "on", "in", "at"}


def display_name(name: str) -> str:
    """Tidy official all-caps names: 'DEVILS BRIDGE' -> 'Devils Bridge Trail'."""
    n = name.strip()
    if n.isupper():
        words = n.lower().split()
        n = " ".join(w if (i and w in _SMALL) else w[:1].upper() + w[1:] for i, w in enumerate(words))
    n = re.sub(r"\s*#\s*\d+[A-Za-z]?\s*$", "", n)
    if not re.search(r"\b(trails?|loop|path|route|way|walk|connector|tr|spur|access|cutoff|overlook)\b", n, re.I):
        n = n + " Trail"
    return n


@dataclass
class Candidate:
    key: str
    name: str
    source: str            # osm | nps | usfs
    piece: Piece
    meta: dict

    @property
    def length(self) -> float:
        return self.piece.total_m

    def geom(self):
        return MultiLineString([e.coords for e in self.piece.edges])


def _pieces(key: str, name: str, source: str, segs, meta) -> List[Candidate]:
    return [Candidate(key, name, source, p, meta) for p in build_pieces(segs)]


# what an official line is, by its own fields and name: only hiking trails are listed (her rules: no roads listed as
# trails, no non-hiking trails; fix the rule, not single trails)
_WATER = re.compile(r"\bwater ?trail\b|\bpaddl|\bcanoe|\bkayak", re.I)
# a name that says the line is a motor route; "jeep" only with the line's own fields opening it to motor vehicles
_MOTOR = re.compile(r"\b(ohv|atv|utv|4x4|4wd|motori[sz]ed|motorcycles?|snowmobiles?)\b", re.I)
_JEEP = re.compile(r"\bjeep\b", re.I)
_DATE = re.compile(r"\d\d/\d\d")
_ROADNAME = re.compile(r"\b(road|rd|highway|hwy|street)\b", re.I)
_NOTHIKE = re.compile(r"\b(sidewalks?|docks?|marina|parking|walkways?|boat|ramp|plaza|concrete|paved|amphitheat\w*|trailer village|"
                      r"swim beach|beach access)\b|\bcampground( trails)?\s*$", re.I)


NOT_HIKES: List[Tuple[str, str, str, float]] = []   # (source, name, why, metres), for the build log


def _feat_m(f) -> float:
    from .sources import lines_from_feature
    t = 0.0
    for l in lines_from_feature(f):
        for (x0, y0), (x1, y1) in zip(l, l[1:]):
            t += math.hypot((x1 - x0) * _deg_m(y0), (y1 - y0) * 110_540.0)
    return t


def on_vehicle_roads(trails: List[dict], roads: Sequence[Sequence[Coord]], sources: Iterable[str],
                     within_m: float = 12.0, share: float = 0.6, step_m: float = 20.0) -> Tuple[List[dict], List[Tuple[str, str, float]]]:
    """An official line (NPS, Forest Service, USGS and other layers) that mostly lies on a road or track open to vehicles
    is that road, whatever its name: it is not listed. Lines whose own fields say hikers use it are kept."""
    import shapely
    from shapely.geometry import LineString, Point
    sources = set(sources)
    rl = [LineString(r) for r in roads if len(r) > 1]
    if not rl:
        return trails, []
    tree = shapely.STRtree(rl)
    keep, out = [], []
    for t in trails:
        cs = t.get("coords") or []
        if t.get("source") not in sources or len(cs) < 2 or (t.get("official") or {}).get("hiker"):
            keep.append(t); continue
        pts, acc = [cs[0]], 0.0
        for a, b in zip(cs, cs[1:]):
            d = math.hypot((b[0] - a[0]) * _deg_m(a[1]), (b[1] - a[1]) * 110_540.0)
            acc += d
            if acc >= step_m:
                pts.append(b); acc = 0.0
        lat = cs[0][1]; deg = within_m / _deg_m(lat)
        on = sum(1 for x, y in pts if len(tree.query(Point(x, y).buffer(deg), predicate="intersects")))
        if on / len(pts) >= share:
            out.append((t.get("source"), t.get("name"), round(t.get("length_m") or 0)))
        else:
            keep.append(t)
    return keep, out


def hiker_use(p: dict, accepted: bool = True) -> bool:
    """The line's own fields say hikers use it: NPS TRLUSE Hiker/Pedestrian, USGS hikerpedestrian Yes, or a Forest
    Service hiker season (01/01-12/31): managed, or with `accepted` also merely accepted. Only a managed season
    exempts a line from the rule on lines lying on roads open to vehicles (Jan 1 2027 test: an accepted season
    brought back Terry Flat Trail, a road, and the Great Western Trail, a motor route)."""
    use = str(p.get("TRLUSE") or "").lower()
    keys = ("hiker_pedestrian_managed", "hiker_pedestrian_accpt", "hiker_pedestrian_accpt_disc") if accepted else ("hiker_pedestrian_managed",)
    return ("hiker" in use or "pedestrian" in use or str(p.get("hikerpedestrian") or "").lower() in ("yes", "y")
            or str(p.get("Foot") or p.get("foot") or "").lower() in ("yes", "y")
            or any(_DATE.match(str(p.get(k) or "")) for k in keys))


def motor_use(p: dict) -> bool:
    """The line's own fields open it to motor vehicles: the Forest Service's terra_motorized Y or a motorcycle, ATV
    or 4WD season (managed or accepted), USGS motorcycle or OHV Yes, a state layer's Motorized yes."""
    if str(p.get("terra_motorized") or "").upper() == "Y":
        return True
    if any(_DATE.match(str(p.get(f"{v}_{k}") or "")) for v in ("motorcycle", "atv", "fourwd")
           for k in ("managed", "accpt", "accpt_disc")):
        return True
    return any(str(p.get(k) or "").lower() in ("yes", "y") for k in ("motorcycle", "ohvover50inches", "ohvisorunder50inches",
                                                                      "Motorized", "motorized"))


def hiking_verdict(src: str, p: dict, name: str) -> Optional[str]:
    """Why an official line (NPS service, USGS's copy, Forest Service, extra layer) is not a hiking trail, or None.
    Uses the source's own fields: NPS TRLUSE (who may use it), USGS trailtype and hikerpedestrian, Forest Service
    trail_type; then the name: water routes, motorized routes, walkways and docks, and roads (a road name with no
    field that says hikers use it)."""
    n = name or ""
    use = str(p.get("TRLUSE") or "")
    hiker_yes = hiker_use(p)
    ttype = str(p.get("trailtype") or p.get("trail_type") or "").lower()
    if "water" in ttype or "snow" in ttype or _WATER.search(n):
        return "water or snow route"
    if use and use.lower() not in ("unknown", "") and not hiker_yes:
        return f"use: {use}"
    if _MOTOR.search(n):
        return "motorized route"
    motor = motor_use(p)
    if _JEEP.search(n) and motor:
        return "jeep road open to motor vehicles"
    if _NOTHIKE.search(n):
        return "walkway, dock or campground paths"
    # a road name alone never removes a line (Jan 1 2027: HIGH ROAD and CROSS ROAD are Forest Service trails closed to
    # motor vehicles); the line's own fields must open it to them
    if _ROADNAME.search(n) and motor:
        return "road open to motor vehicles"
    return None


def collect_candidates(osm_named: Dict[str, List], osm_routes: Dict[str, List],
                       nps: Sequence[dict], usfs: Sequence[dict], extra: Optional[Dict[str, Sequence[dict]]] = None) -> List[Candidate]:
    from .sources import lines_from_feature

    NOT_HIKES.clear()
    out: List[Candidate] = []
    by_key: Dict[str, Tuple[str, List]] = {}
    for name, segs in list(osm_named.items()) + list(osm_routes.items()):
        k = name_key(name)
        if not k:
            continue
        if k in by_key:
            by_key[k][1].extend(segs)
        else:
            by_key[k] = (name, list(segs))
    for k, (name, segs) in by_key.items():
        # drop exact duplicate ways (a way can be both named and in a route)
        seen, uniq = set(), []
        for s in segs:
            t = tuple(s)
            if t not in seen:
                seen.add(t)
                uniq.append(s)
        out += _pieces(k, name, "osm", uniq, {})

    groups: Dict[tuple, List] = defaultdict(list)
    names: Dict[tuple, str] = {}
    metas: Dict[tuple, dict] = {}
    for f in nps:
        p = f.get("properties", {})
        if str(p.get("PUBLICDISPLAY", "")).lower().startswith("no"):
            continue
        status = str(p.get("TRLSTATUS", "")).lower()
        if any(w in status for w in ("decommission", "closed", "abandon", "proposed")):
            continue
        nm = p.get("TRLNAME") or p.get("MAPLABEL")
        if not nm:
            continue
        why = hiking_verdict("nps", p, nm)
        if why:
            NOT_HIKES.append(("nps", nm, why, _feat_m(f)))
            continue
        k = name_key(nm)
        g = ("nps", k, str(p.get("UNITCODE") or ""))
        groups[g] += lines_from_feature(f)
        names[g] = nm
        metas[g] = {"unit": p.get("UNITCODE"), "unit_name": p.get("UNITNAME"), "hiker": hiker_use(p, accepted=False) or metas.get(g, {}).get("hiker", False)}
    for f in usfs:
        p = f.get("properties", {})
        nm = p.get("trail_name")
        if not nm:
            continue
        ttype = str(p.get("trail_type") or "").upper()
        if ttype and ttype not in ("TERRA", "TERRA TRAIL"):
            continue
        why = hiking_verdict("usfs", p, nm)
        if why:
            NOT_HIKES.append(("usfs", nm, why, _feat_m(f)))
            continue
        k = name_key(nm)
        g = ("usfs", k, str(p.get("trail_no") or ""))
        groups[g] += lines_from_feature(f)
        names[g] = nm
        metas[g] = {"trail_no": p.get("trail_no"), "admin_org": p.get("admin_org"), "hiker": hiker_use(p, accepted=False) or metas.get(g, {}).get("hiker", False)}
    for src, feats in (extra or {}).items():
        for f in feats:
            nm = (f.get("properties") or {}).get("name")
            k = name_key(nm) if nm else None
            if not k:
                continue
            why = hiking_verdict(src, f.get("properties") or {}, nm)
            if why:
                NOT_HIKES.append((src, nm, why, _feat_m(f)))
                continue
            g = (src, k, "")
            groups[g] += lines_from_feature(f)
            names[g] = nm
            metas[g] = {"org": (f.get("properties") or {}).get("org"),
                        "hiker": hiker_use(f.get("properties") or {}, accepted=False) or metas.get(g, {}).get("hiker", False)}
    for g, segs in groups.items():
        src, k = g[0], g[1]
        if k:
            out += _pieces(k, display_name(names[g]), src, segs, metas[g])
    return out


def _deg_m(lat: float) -> float:
    return 111_320.0 * max(0.2, math.cos(math.radians(lat)))


def choose(cands: Sequence[Candidate], near_m: float = 150.0) -> List[Candidate]:
    """One candidate per trail: same name and within near_m of each other.
    OSM geometry wins when it covers at least 70% of the official length."""
    by_key: Dict[str, List[Candidate]] = defaultdict(list)
    for c in cands:
        by_key[c.key].append(c)
    chosen: List[Candidate] = []
    shadows: List[Candidate] = []
    for key, cs in by_key.items():
        cs = sorted(cs, key=lambda c: -c.length)
        geoms = [c.geom() for c in cs]
        clusters: List[List[int]] = []
        for i, g in enumerate(geoms):
            lat = g.centroid.y
            placed = False
            for cl in clusters:
                if any(geoms[j].distance(g) * _deg_m(lat) <= near_m for j in cl):
                    cl.append(i)
                    placed = True
                    break
            if not placed:
                clusters.append([i])
        for cl in clusters:
            members = [cs[i] for i in cl]
            osm = [m for m in members if m.source == "osm"]
            off = [m for m in members if m.source != "osm"]
            best_osm = max(osm, key=lambda m: m.length) if osm else None
            best_off = max(off, key=lambda m: m.length) if off else None
            # An extra layer (USGS, state lines) only fills gaps or adds a name: it never replaces our own line of the
            # same name unless ours is under half its length (Dec 27 2026: USGS's 7.3 mi Grotpeter line, spurs
            # included, replaced our 4.7 mi lollipop under the 70% rule meant for NPS and Forest Service lines).
            share = 0.5 if best_off and best_off.source not in OFFICIAL_SOURCES else 0.7
            if best_osm and (not best_off or best_osm.length >= share * best_off.length):
                pick = best_osm
                pick.meta = dict(pick.meta)
                pick.meta["dropped_m"] = round(sum(m.length for m in osm if m is not best_osm), 1)
                if best_off:
                    pick.meta.update({**best_off.meta, "official_source": best_off.source})
                    if best_off.source not in OFFICIAL_SOURCES:
                        # the extra layer's own line still goes to the fold, only to give its name to a longer line of
                        # ours it lies on (Mina Sauk Falls Trail on "Ozark Trail - Taum Sauk Section and Mina Sauk Falls
                        # Trail"); it is never listed itself
                        shadow = Candidate(best_off.key, best_off.name, best_off.source, best_off.piece,
                                           {**best_off.meta, "fold_only": True})
                        shadows.append(shadow)
            else:
                pick = best_off
                pick.meta = dict(pick.meta)
                pick.meta["dropped_m"] = round(sum(m.length for m in off if m is not best_off), 1)
                for m in osm:          # OSM's own lines of this trail, kept aside for their junctions (build.py)
                    m.meta = {**m.meta, "replaced_by": best_off.source}
                if best_osm:
                    pick.name = best_osm.name  # OSM names are usually the signed names
            chosen.append(pick)
    return chosen + shadows


OFFICIAL_SOURCES = {"nps", "usfs"}


def _end_nodes(piece) -> List[Coord]:
    deg: Dict[int, int] = defaultdict(int)
    for e in piece.edges:
        deg[e.a] += 1
        deg[e.b] += 1
    return [piece.nodes[n] for n, d in sorted(deg.items()) if d == 1]


def _m(a: Coord, b: Coord) -> float:
    return math.hypot((a[0] - b[0]) * _deg_m(a[1]), (a[1] - b[1]) * 111_320.0)


_NOT_CIRCUIT = re.compile(r"(?i)\b(spur|camp(site|ground)?s?|campsites?|connector|access|cutoff|cut-off|link)\b")


def _core_name(name: str) -> Tuple[str, ...]:
    """A trail's own name with "Trail", numbers and codes ("#359", "8A", "107C", "33") aside."""
    s = re.sub(r"#\s*\w+", " ", name.lower().replace("'", "").replace("’", ""))
    return tuple(w for w in re.findall(r"[a-z0-9]+", s) if w not in ("trail", "trails", "tr") and not re.fullmatch(r"\d+[a-z]?\d*[a-z]?", w))


def _name_parts(name: str) -> List[Tuple[str, ...]]:
    """The names a combined name lists: "Ozark Trail - Taum Sauk Section and Shut-Ins Trail" -> three."""
    return [_core_name(x) for x in re.split(r"\s+(?:and|&)\s+|\s+-\s+|/|,", name) if x.strip()] + [_core_name(name)]


def close_named_loops(chosen: List[Candidate], all_cands: Sequence[Candidate], gap_m: float = 400.0,
                      touch_m: float = 30.0) -> Tuple[List[Candidate], List[Tuple[str, str, float]]]:
    """A trail whose line stops short of closing is a loop when another line whose name carries its whole name
    joins its two ends: at Johnson's Shut-Ins the Shut-Ins Trail stops 169 m short, and the piece between is mapped
    as "Ozark Trail - Taum Sauk Section and Shut-Ins Trail" (Missouri State Parks lists a 2.3 mi loop).
    The joining piece is added to the trail; it stays a trail of its own too."""
    from .stitch import build_pieces
    out, closed = [], []
    # only short pieces can close a gap: index them by name word once (a square holds thousands of candidates)
    by_word: Dict[str, List[Tuple[Candidate, set, tuple]]] = defaultdict(list)
    for o in all_cands:
        if o.length > 3 * gap_m:
            continue
        ks = set(o.key.split())
        xs = [p[0] for e in o.piece.edges for p in e.coords]; ys = [p[1] for e in o.piece.edges for p in e.coords]
        bb = (min(xs), min(ys), max(xs), max(ys))
        for w in ks:
            by_word[w].append((o, ks, bb))
    for c in chosen:
        ends = _end_nodes(c.piece)
        toks = set(c.key.split())
        core = _core_name(c.name)
        # a real circuit only: no spurs, campsite paths or connectors
        if not core or _NOT_CIRCUIT.search(c.name):
            out.append(c)
            continue
        # any two loose ends near each other (a trail with side spurs has more than two)
        # (a long trail with many loose ends is no almost-closed circuit: skipped, which also keeps this fast)
        pairs = [(a, b) for i, a in enumerate(ends) for b in ends[i + 1:] if _m(a, b) <= gap_m] if len(ends) <= 8 else []
        if not pairs or not toks:
            out.append(c)
            continue
        joiner = None
        pad = 0.001
        for o, ks, bb in by_word.get(min(toks, key=lambda w: len(by_word.get(w, ()))), ()):
            if o is c or o.key == c.key or not toks <= ks or core not in _name_parts(o.name):
                continue
            pair = next((pr for pr in pairs if all(bb[0] - pad <= x[0] <= bb[2] + pad and bb[1] - pad <= x[1] <= bb[3] + pad for x in pr)), None)
            if pair is None:
                continue
            oe = [p for e in o.piece.edges for p in (e.coords[0], e.coords[-1])]
            pts = [p for e in o.piece.edges for p in e.coords]
            if all(min(_m(x, p) for p in pts) <= touch_m for x in pair) and any(min(_m(x, p) for p in oe) <= touch_m for x in pair):
                if joiner is None or o.length < joiner.length:
                    joiner = o
        if joiner is None:
            out.append(c)
            continue
        segs = [e.coords for e in c.piece.edges] + [e.coords for e in joiner.piece.edges]
        pieces = build_pieces(segs)
        best = max(pieces, key=lambda p: p.total_m) if pieces else None
        if best is None or best.total_m < c.length or len(_end_nodes(best)) >= len(ends) or best.total_m < 800 \
                or joiner.length > 0.25 * best.total_m:
            out.append(c)
            continue
        c.piece = best
        c.meta = dict(c.meta)
        c.meta["closed_by"] = joiner.name
        closed.append((c.name, joiner.name, round(min(_m(a, b) for a, b in pairs), 1)))
        out.append(c)
    return out, closed


def trail_id(key: str, start: Coord) -> str:
    h = hashlib.sha1(f"{key}|{start[0]:.3f}|{start[1]:.3f}".encode()).hexdigest()
    return h[:10]


def assign_park(parks: Sequence[dict], pt: Coord) -> Tuple[Optional[dict], List[dict]]:
    p = Point(pt)
    inside = [pk for pk in parks if pk["geom"].contains(p)]
    if not inside:
        return None, []
    rank = {"national_park": 0, "nature_reserve": 1, "protected_area": 2, "park": 3}

    def score(pk):
        # small, specific areas first; national forests (class 6, huge) last
        big = 1 if pk.get("protect_class") == "6" else 0
        return (big, pk["geom"].area, rank.get(pk["kind"], 9))

    inside.sort(key=score)
    return inside[0], inside


def assign_park_by_route(parks: Sequence[dict], pts: Sequence[Coord]):
    """The park holding most of the route (at least a fifth of it); small, specific areas win ties."""
    sample = pts[:: max(1, len(pts) // 40)]
    counts = []
    for pk in parks:
        minx, miny, maxx, maxy = pk["geom"].bounds
        n = sum(1 for p in sample if minx <= p[0] <= maxx and miny <= p[1] <= maxy and pk["geom"].contains(Point(p)))
        if n:
            counts.append((pk, n))
    if not counts:
        return None, []
    rank = {"national_park": 0, "nature_reserve": 1, "protected_area": 2, "park": 3}
    good = [(pk, n) for pk, n in counts if n >= 0.2 * len(sample)] or counts
    good.sort(key=lambda c: (-min(c[1], 0.6 * len(sample)), 1 if c[0].get("protect_class") == "6" else 0,
                             c[0]["geom"].area, rank.get(c[0]["kind"], 9)))
    return good[0][0], [c[0] for c in counts]


_DIRS = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]


def locality(pt: Coord, places: Sequence[Tuple[Coord, str, str]]) -> str:
    """'near Sedona' or '7 mi NE of Flagstaff', from the nearest town, village, hamlet or locality."""
    # only towns people know: a hamlet or an OSM "locality" like "Red Rock" reads as a park (Sharon, Dec 23 2026)
    places = [p for p in places if p[2] in ("city", "town", "village")]
    if not places:
        return ""
    weight = {"city": 0.5, "town": 0.7, "village": 0.9}
    best = min(places, key=lambda p: haversine_m(pt, p[0]) * weight.get(p[2], 1.0))
    d = haversine_m(pt, best[0])
    if d < 5000:
        return f"near {best[1]}"
    lat0 = math.radians(best[0][1])
    dx = (pt[0] - best[0][0]) * math.cos(lat0)
    dy = pt[1] - best[0][1]
    ang = (math.degrees(math.atan2(dx, dy)) + 360) % 360
    return f"{d / 1609.344:.0f} mi {_DIRS[int((ang + 22.5) // 45) % 8]} of {best[1]}"


def nearest_city(pt: Coord, places: Sequence[Tuple[Coord, str, str]]) -> str:
    """The city, town or village a trail is in or nearest to, for search results ("Sedona")."""
    towns = [p for p in places if p[2] in ("city", "town", "village")]
    if not towns:
        return ""
    weight = {"city": 0.6, "town": 0.8, "village": 1.0}
    return min(towns, key=lambda p: haversine_m(pt, p[0]) * weight[p[2]])[1]


def build_trails(chosen: Sequence[Candidate], sampler: TerrainSampler,
                 hints: Sequence[Coord], parks: Sequence[dict], hint_radius_m: float = 800.0,
                 places: Sequence[Tuple[Coord, str, str]] = ()) -> List[dict]:
    out = []
    for c in chosen:
        if c.length < MIN_ONE_WAY_M:
            continue
        g = c.geom()
        lat = g.centroid.y
        near = [h for h in hints if g.distance(Point(h)) * _deg_m(lat) <= hint_radius_m]
        route = route_for_piece(c.piece, near)
        one_way = line_length_m(route.coords)
        if one_way < MIN_ONE_WAY_M:
            continue
        pts, dists = resample(route.coords, 10.0)
        # 150 m median then 150 m mean: removes cliff-edge spikes in the 10 m elevation model.
        # Checked Dec 22, 2026: Island Trail comes out at 202 ft (AllTrails lists 206 ft).
        ele = smooth(median_filter(sampler.profile(pts), 15), 15)
        gain, loss = gain_loss(ele, 4.0)
        rtype = "loop" if route.closed else "out_and_back"
        # 0.7.5: measured on the full line (before simplifying) and along the slope
        one_way *= slope_factor(dists, ele)
        st = summarize(one_way, gain, loss, rtype, dists, ele)
        # compact profile, at most ~300 points
        step = max(1, len(pts) // 300)
        profile = [[round(dists[i], 1), round(ele[i], 1)] for i in range(0, len(pts), step)]
        if profile[-1][0] != round(dists[-1], 1):
            profile.append([round(dists[-1], 1), round(ele[-1], 1)])
        raw_coords = route.coords
        coords = simplify_m(route.coords, 1.5)
        # the network and the app measure on the simplified line: this brings their figures to the full line on the slope
        len_scale = round(one_way / max(1.0, line_length_m(coords)), 4)
        start = coords[0]
        park, all_parks = assign_park_by_route(parks, pts)
        out.append({
            "id": trail_id(c.key, start),
            "name": c.name,
            "key": c.key,
            "source": c.source,
            "official": c.meta,
            "park_id": park["id"] if park else None,
            "park_name": park["name"] if park else None,
            "areas": [p["name"] for p in all_parks],
            "locality": locality(pts[len(pts) // 2], places),
            "city": nearest_city(pts[0], places),
            "start": [round(start[0], 6), round(start[1], 6)],
            "route_kind": route.kind,
            **st,
            "len_scale": len_scale,
            "loss_m": round(loss, 1),
            "max_ele_m": round(max(ele), 1),
            "min_ele_m": round(min(ele), 1),
            "start_ele_m": round(ele[0], 1),
            "coords": [[round(x, 6), round(y, 6)] for x, y in coords],
            "display": [[[round(x, 6), round(y, 6)] for x, y in simplify_m(seg, 1.5)] for seg in route.display],
            "profile": profile,
            "bbox": [round(v, 6) for v in g.bounds],
            "_raw": raw_coords,
        })
    # disambiguate identical names in different places
    by_name: Dict[str, List[dict]] = defaultdict(list)
    for t in out:
        by_name[t["name"]].append(t)
    for name, ts in by_name.items():
        if len(ts) > 1:
            parks_seen = [t["park_name"] for t in ts]
            for t in ts:
                same_park = t["park_name"] and parks_seen.count(t["park_name"]) > 1
                t["subtitle"] = t["locality"] if (same_park or not t["park_name"]) else t["park_name"]
    return out


# extra-layer lines she approved as another name for one of our trails, though less than 70% of the line lies on it
# (Dec 27 2026 list: River's Edge lies on Riverside Trail and the official Confluence line)
APPROVED_MERGES = {"river's edge trail": "riverside trail"}

_GENERIC = {"trail", "trails", "tr", "loop", "spur", "path", "connector", "the", "of", "and", "to", "a", "untitled", "unnamed"}
_ROAD = re.compile(r"\b(road|rd|jeep|ohv|atv|utv|4wd|4x4|motorcycle|motorized|highway|hwy|fr|fs|two[- ]track|powerline|pipeline)\b", re.I)


def extra_name_ok(name: str) -> bool:
    """An extra-layer line is listed only under a real hiking-trail name: not a number or code ("6620e1 Trail",
    "Lh4005d Trail"), not a road or motorized route, nothing named for hunting (her rules, Dec 24 and 26 2026)."""
    n = (name or "").strip()
    toks = re.findall(r"[a-z0-9']+", n.lower())
    if not [t for t in toks if t not in _GENERIC and len(t) > 1 and not re.search(r"[0-9]", t)]:
        return False
    return not _ROAD.search(n) and not re.search(r"\bhunt", n, re.I)


def drop_unlisted_extras(trails: List[dict], extra_sources: Iterable[str]) -> Tuple[List[dict], List[str]]:
    extra_sources = set(extra_sources)
    keep, dropped = [], []
    for t in trails:
        if (t.get("official") or {}).get("fold_only"):
            continue   # only there to give its name to a longer line of ours; already folded or not needed
        if t.get("source") in extra_sources and not extra_name_ok(t.get("name", "")):
            dropped.append(t.get("name", ""))
        else:
            keep.append(t)
    return keep, dropped


def fold_covered_extras(trails: List[dict], extra_sources: Iterable[str], within_m: float = 30.0,
                        share: float = 0.7, step_m: float = 20.0,
                        bbox: Optional[List[float]] = None) -> Tuple[List[dict], List[Tuple[str, str]]]:
    """A trail from an extra official layer that lies mostly on one of our named trails is the same path under
    another name, so it is not listed twice: it is dropped and its name is kept on that trail as `aka`.
    Coverage counts only our named trails, so a layer line that names an unnamed path stays a trail.
    With `bbox` (the area this build read), only the part of the layer line inside it is measured: a 60 mi
    Ozark Trail section runs far beyond the OpenStreetMap lines one square reads."""
    extra_sources = set(extra_sources)
    base = [t for t in trails if t.get("source") not in extra_sources and len(t.get("coords") or []) > 1]
    if not extra_sources or not base:
        return trails, []
    import shapely
    lat0 = sum(t["coords"][0][1] for t in base) / len(base)
    kx, ky = _deg_m(lat0), 111_320.0
    geoms = [shapely.LineString([(x * kx, y * ky) for x, y in t["coords"]]) for t in base]
    tree = shapely.STRtree(geoms)
    keep, folded = [], []
    for t in trails:
        cs = t.get("coords") or []
        if t.get("source") not in extra_sources or len(cs) < 2:
            keep.append(t)
            continue
        shadow = bool((t.get("official") or {}).get("fold_only"))
        tkey = name_key(t.get("name") or "")
        line = shapely.LineString([(x * kx, y * ky) for x, y in cs])
        n = max(2, int(line.length / step_m) + 1)
        pts = [line.interpolate(i * line.length / (n - 1)) for i in range(n)]
        if bbox:
            inside = [p for p in pts if bbox[0] <= p.x / kx <= bbox[2] and bbox[1] <= p.y / ky <= bbox[3]]
            if len(inside) >= 2:
                pts, n = inside, len(inside)
        hits: Dict[int, int] = defaultdict(int)
        covered = 0
        for p in pts:
            idx = tree.query(p, predicate="dwithin", distance=within_m)
            if shadow:
                idx = [i for i in idx if name_key(base[int(i)].get("name") or "") != tkey]
            if len(idx):
                covered += 1
                best = min(idx, key=lambda i: geoms[i].distance(p))
                hits[int(best)] += 1
        want = APPROVED_MERGES.get((t.get("name") or "").lower())
        if want and covered / n >= 0.5:
            named = [i for i in hits if (base[i].get("name") or "").lower() == want]
            if named:
                hits = {i: hits[i] for i in named}
                covered = n
        if covered / n >= share:
            owner = base[max(hits, key=hits.get)]
            if name_key(t["name"]) != name_key(owner["name"]):
                aka = owner.setdefault("aka", [])
                if t["name"] not in aka:
                    aka.append(t["name"])
            folded.append((t["name"], owner["name"]))
        else:
            keep.append(t)
    return keep, folded
