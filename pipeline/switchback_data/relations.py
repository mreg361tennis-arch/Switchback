"""OpenStreetMap hiking route relations kept as their own records ("Brins Mesa Loop" as mapped, with its
member trails in order), and other names of trails' ways. The app uses them to build a hike for a page's name
when none of our cards fits: a relation that fits is a ready-made hike, its member trails count as named trails,
and its from and to are places."""
from typing import Dict, List, Sequence

from .geo import haversine_m, line_length_m, simplify_m

MAX_LINE_M = 40_000      # longer routes (the Arizona Trail) keep their names, not their line


def stitch(lines: Sequence[Sequence]) -> (List, float):
    """Member ways in order, each turned to join the one before; the gaps' total in metres."""
    out: List = []
    gap = 0.0
    for ln in lines:
        ln = [tuple(c) for c in ln]
        if not out:
            out = list(ln)
            continue
        end = out[-1]
        d0, d1 = haversine_m(end, ln[0]), haversine_m(end, ln[-1])
        if len(out) == len(lines[0]) and min(haversine_m(out[0], ln[0]), haversine_m(out[0], ln[-1])) < min(d0, d1):
            out.reverse()          # the first way was drawn the other way round
            end = out[-1]
            d0, d1 = haversine_m(end, ln[0]), haversine_m(end, ln[-1])
        if d1 < d0:
            ln = ln[::-1]
        gap += min(d0, d1)
        out += ln[1:] if min(d0, d1) < 1 else ln
    return out, gap


def records(rels: Sequence[dict], inside) -> List[dict]:
    out = []
    for r in rels:
        line, gap = stitch(r["lines"])
        if len(line) < 2 or not (inside(line[0]) or inside(line[-1])):
            continue
        length = line_length_m(line)
        if length < 200:
            continue
        rec = {k: r[k] for k in ("name", "ref", "from", "to", "via", "roundtrip", "network") if r.get(k)}
        if r.get("aka"):
            rec["aka"] = r["aka"]
        if r.get("members"):
            rec["members"] = r["members"][:40]
        rec["id"] = f"osmr{r['id']}"
        rec["lengthM"] = round(length)
        rec["gapM"] = round(gap)
        rec["start"] = [round(line[0][0], 6), round(line[0][1], 6)]
        rec["end"] = [round(line[-1][0], 6), round(line[-1][1], 6)]
        if length <= MAX_LINE_M and not r.get("superroute"):
            rec["line"] = [[round(x, 6), round(y, 6)] for x, y in simplify_m(line, 6)]
        out.append(rec)
    return out


def end_places(recs: Sequence[dict]) -> List[tuple]:
    """A route's from and to, at its ends, as places a page's name can point to ("to Fremont Saddle")."""
    out = []
    for r in recs:
        if r.get("roundtrip") == "yes" or r.get("gapM", 0) > 300 or "line" not in r:
            continue
        for key, at in (("from", r["start"]), ("to", r["end"])):
            n = (r.get(key) or "").strip()
            if 3 <= len(n) <= 60:
                out.append((tuple(at), n, "named"))
    return out


def add_way_names(trails: List[dict], way_aka: Dict[str, set]) -> int:
    """A trail's ways' other names ("Teacup Trail" for "Tea Cup Trail", "8" for Romero) go in its aka."""
    n = 0
    for t in trails:
        alts = way_aka.get(t.get("name", ""))
        if not alts or t.get("source") in ("combo", "via"):
            continue
        aka = list(t.get("aka") or [])
        for a in sorted(alts):
            if a != t["name"] and a not in aka:
                aka.append(a)
                n += 1
        if aka:
            t["aka"] = aka
    return n
