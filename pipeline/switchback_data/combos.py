"""Loop records ("combos") for the bundle, built from network.find_loops."""
from __future__ import annotations

import hashlib
from typing import List

import numpy as np

from . import network
from .elevation import gain_loss, median_filter, smooth
from .geo import line_length_m, resample, simplify_m
from .junctions import END_GAP_M, Projector, turn_angle
from .stats import slope_factor, summarize
from .trails import assign_park_by_route, locality, nearest_city


def _profile(sampler, pts):
    ele = smooth(median_filter(sampler.profile(pts), 15), 15)
    return ele


def _cues(trails, net, steps, coords) -> List[list]:
    """[along, turn, names, onto]: where the loop moves from one trail to another (onto = the trail
    you turn onto) and where other trails branch off (onto = the trail you stay on)."""
    adj_names = {}
    for ti, a0, a1, n0, n1, ln in net["edges"]:
        nm = network.line_name(trails, net, ti)
        if nm:
            adj_names.setdefault(n0, set()).add(nm)
            adj_names.setdefault(n1, set()).add(nm)
    proj = Projector(coords[0][1])
    pts, dists = resample(coords, 5.0)
    xy = proj(pts)
    total = dists[-1]
    out = []
    along = 0.0
    for (k, fwd), (k2, fwd2) in zip(steps, steps[1:]):
        ti, a0, a1, n0, n1, ln = net["edges"][k]
        along += ln
        node = n1 if fwd else n0
        cur, nxt = network.line_name(trails, net, ti), network.line_name(trails, net, net["edges"][k2][0])
        if not nxt:
            continue   # onto an unnamed link path: the cue comes where it joins the next named trail
        others = sorted(adj_names.get(node, set()) - {cur, nxt})
        if cur == nxt and not others:
            continue
        if along < END_GAP_M or along > total - END_GAP_M:
            continue
        i = max(0, min(len(xy) - 1, int(round(along / 5.0))))
        turn = int(round(turn_angle(xy, i)))
        names = nxt if cur != nxt else ", ".join(others)
        if out and along - out[-1][0] < 25:
            continue
        out.append([round(along, 1), turn, names, nxt])
    return out


def loop_id(steps) -> str:
    key = "|".join(f"{k}{'+' if f else '-'}" for k, f in steps)
    return "loop-" + hashlib.sha1(key.encode()).hexdigest()[:10]


def _start_name(pt, named_starts) -> str:
    """'From Soldier Pass Trailhead' when the loop starts at a named trailhead or car park."""
    from .geo import haversine_m
    best = min(named_starts, key=lambda s: haversine_m(pt, s[0]), default=None)
    if best is None or haversine_m(pt, best[0]) > 250:
        return ""
    n = best[1]
    return f"From {n}" if any(w in n.lower() for w in ("trailhead", "parking", "lot")) else f"From {n} trailhead"


def build(trails: List[dict], net: dict, sampler, parks, places, log=print, trailheads=(), summits=(),
          named_starts=(), watch=(), named_trailheads=()) -> List[dict]:
    loops = network.find_loops(trails, net, trailheads=trailheads, summits=summits, watch=watch, log=log,
                               named_trailheads=named_trailheads)
    log(f"loops with a side trip to a summit or viewpoint: {sum(1 for lp in loops if lp.get('spur'))}")
    out = []
    tid_of = {}
    for lp in loops:
        steps = lp["steps"]
        raw = network.stitched(net, steps)
        if len(raw) < 3:
            continue
        pts, dists = resample(raw, 10.0)
        ele = _profile(sampler, pts)
        # walk it the way that descends the gentler side
        down_fwd = network.max_downhill_grade(dists, list(ele))
        rd = [dists[-1] - d for d in reversed(dists)]
        down_rev = network.max_downhill_grade(rd, list(reversed(list(ele))))
        flipped = down_rev < down_fwd - 0.01
        if flipped:
            steps = [(k, not f) for k, f in reversed(steps)]
            raw = network.stitched(net, steps)
            pts, dists = resample(raw, 10.0)
            ele = _profile(sampler, pts)
        gain, loss = gain_loss(ele, 4.0)
        length = line_length_m(raw) * slope_factor(dists, list(ele))
        st = summarize(length, gain, loss, "loop", dists, ele)
        if st["gain_m"] > network.MAX_GAIN_M:
            continue
        step = max(1, len(pts) // 300)
        profile = [[round(dists[i], 1), round(ele[i], 1)] for i in range(0, len(pts), step)]
        if profile[-1][0] != round(dists[-1], 1):
            profile.append([round(dists[-1], 1), round(ele[-1], 1)])
        coords = simplify_m(raw, 1.5)
        park, all_parks = assign_park_by_route(parks, pts)
        tid = loop_id(steps)
        lons, lats = [c[0] for c in raw], [c[1] for c in raw]
        rec = {
            "id": tid, "name": lp["name"], "key": lp["name"].lower(), "source": "combo",
            "official": {}, "park_id": park["id"] if park else None, "park_name": park["name"] if park else None,
            "areas": [p["name"] for p in all_parks], "locality": locality(pts[len(pts) // 2], places),
            # where it is: the park, else the trailhead it starts from, else the town (never an obscure place name)
            "subtitle": (park["name"] if park else "") or _start_name(raw[0], named_starts) or locality(pts[0], places),
            "city": nearest_city(pts[0], places),
            "start": [round(raw[0][0], 6), round(raw[0][1], 6)], "route_kind": "combo",
            **st, "loss_m": round(loss, 1), "max_ele_m": round(float(max(ele)), 1), "min_ele_m": round(float(min(ele)), 1),
            "start_ele_m": round(float(ele[0]), 1),
            "coords": [[round(x, 6), round(y, 6)] for x, y in coords],
            "display": [],   # the same as coords; the app fills it in (saves space)
            "profile": profile, "bbox": [round(min(lons), 6), round(min(lats), 6), round(max(lons), 6), round(max(lats), 6)],
            "combo": {"parts": lp["parts"], "stem_m": round(lp["stem"]), "climbs_steeper_side": True,
                      "edges": [[k, 1 if f else 0] for k, f in steps]},
            "_raw": raw, "_steps": steps,
        }
        tid_of[id(lp)] = tid
        if lp.get("spur"):
            rec["combo"]["spur_of"] = tid_of.get(id(lp.get("_base")))
        rec["junctions"] = _cues(trails, net, steps, raw)
        if not lp.get("spur") and lp.get("dupes"):
            # the same loop from other starts: listed on its page, and their ids (either direction) open this one
            rec["combo"]["other_starts"] = [f"{d['name']}, {d['length'] / 1609.344:.1f} mi" for d in lp["dupes"][:4]]
            rec["_aliases"] = [x for d in lp["dupes"] for x in (loop_id(d["steps"]), loop_id([(k, not f) for k, f in reversed(d["steps"])]))]
        back = [(k, not f) for k, f in reversed(steps)]
        rec["combo"]["reverse_junctions"] = _cues(trails, net, back, network.stitched(net, back))
        out.append(rec)
    log(f"loops: {len(out)} built from {len(loops)} candidates")
    return out


def build_vias(vias: List[dict], trails: List[dict], net: dict, sampler, parks, places, named_starts=()) -> List[dict]:
    """Records for vias.find's suggested hikes to landmarks: out and back, there by the route found."""
    out = []
    for v in vias:
        steps = v["steps"]
        raw = network.stitched(net, steps)
        if len(raw) < 3:
            continue
        pts, dists = resample(raw, 10.0)
        ele = _profile(sampler, pts)
        gain, loss = gain_loss(ele, 4.0)
        one_way = line_length_m(raw) * slope_factor(dists, list(ele))
        st = summarize(one_way, gain, loss, "out_and_back", dists, ele)
        step = max(1, len(pts) // 300)
        profile = [[round(dists[i], 1), round(ele[i], 1)] for i in range(0, len(pts), step)]
        if profile[-1][0] != round(dists[-1], 1):
            profile.append([round(dists[-1], 1), round(ele[-1], 1)])
        park, all_parks = assign_park_by_route(parks, pts)
        lons, lats = [c[0] for c in raw], [c[1] for c in raw]
        # where the walk starts, for "From ...": a trailhead, car park or road end, never an area or a park
        sn = (v.get("start_name") or "").strip()
        if sn and any(w in sn.lower() for w in ("trailhead", "parking", "lot", "car park")):
            start_name = sn
        elif sn and v.get("start_kind") in ("trailhead", "trailhead?", "parking"):
            start_name = f"{sn} trailhead" if v.get("start_kind") != "parking" else f"{sn} parking"
        else:
            start_name = _start_name(raw[0], named_starts).removeprefix("From ")
        if not start_name:
            where = locality(raw[0], places)
            start_name = {"parking": "a car park", "road": "a road end"}.get(v.get("start_kind"), "a trailhead") \
                + (f" {where}" if where else "")
        rec = {
            "id": "via-" + loop_id(steps), "name": v["name"], "key": v["name"].lower(), "source": "via",
            "official": {}, "park_id": park["id"] if park else None, "park_name": park["name"] if park else None,
            "areas": [p["name"] for p in all_parks], "locality": locality(pts[len(pts) // 2], places),
            "subtitle": start_name,
            "city": nearest_city(pts[0], places),
            "start": [round(raw[0][0], 6), round(raw[0][1], 6)], "route_kind": "via",
            **st, "loss_m": round(loss, 1), "max_ele_m": round(float(max(ele)), 1), "min_ele_m": round(float(min(ele)), 1),
            "start_ele_m": round(float(ele[0]), 1),
            "coords": [[round(x, 6), round(y, 6)] for x, y in simplify_m(raw, 1.5)],
            "display": [],
            "profile": profile, "bbox": [round(min(lons), 6), round(min(lats), 6), round(max(lons), 6), round(max(lats), 6)],
            "combo": {"parts": v["parts"], "stem_m": 0, "edges": [[k, 1 if f else 0] for k, f in steps]},
            "via_to": v["to"],
            "wet_crossing": v.get("wet"),
            "_own_end": v.get("own_end"), "_to_coords": v.get("to_coords", []), "_to_kind": v.get("kind"), "_to_coord": v.get("to_coord"),
            "_raw": raw,
        }
        rec["junctions"] = _cues(trails, net, steps, raw)
        out.append(rec)
    return out
