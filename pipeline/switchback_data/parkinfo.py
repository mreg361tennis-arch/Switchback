"""What a hiker should check before going, from official sources only, each named with the date it was read:
Forest Service recreation sites (fees, passes, permits, season), official park websites from Wikidata (CC0)
when OpenStreetMap has none, and where a trail crosses into a park. No data never means free: the app says
"check before you go"."""
import datetime as dt
import re
from typing import Dict, List, Sequence

import requests
import shapely
from shapely.geometry import LineString, Point

from .geo import haversine_m
from .sources import UA, arcgis_query

USFS_REC_SITES = ("https://apps.fs.usda.gov/arcx/rest/services/EDW/"
                  "EDW_InfraRecreationSites_01/MapServer/0/query")
FIELDS = ("site_name,site_subtype,fee_charged,fee_type,fee_description,passes,permit_information,"
          "open_season,recarea_name")


def _short(s, n=280):
    s = re.sub(r"<[^>]+>", " ", str(s or ""))       # the service's text can carry HTML
    s = " ".join(s.split())
    return s if len(s) <= n else s[: n - 1].rsplit(" ", 1)[0] + "…"


def forest_sites(bbox) -> List[dict]:
    """Forest Service recreation sites with fee, pass or permit text, as points. [] when the service fails."""
    try:
        feats = arcgis_query(USFS_REC_SITES, bbox, FIELDS)
    except Exception as e:
        print("Forest Service recreation sites: not read:", e, flush=True)
        return []
    read = dt.date.today().isoformat()
    out = []
    for f in feats:
        p = f.get("properties") or {}
        g = f.get("geometry") or {}
        if g.get("type") != "Point":
            continue
        fee, passes, permit = (p.get("fee_charged") or "").upper(), _short(p.get("passes")), _short(p.get("permit_information"))
        text = _short(p.get("fee_description"))
        if fee not in ("Y", "N") and not (passes or permit or text):
            continue
        rec = {"at": [round(g["coordinates"][0], 6), round(g["coordinates"][1], 6)], "site": p.get("site_name") or "",
               "kind": p.get("site_subtype") or "", "source": "USDA Forest Service recreation sites", "read": read}
        if fee == "Y":
            rec["fee"] = True
        elif fee == "N":
            rec["fee"] = False      # the Forest Service says no fee at this site; the app still names the source
        for k, v in (("fee_type", _short(p.get("fee_type"), 60)), ("fee_text", text), ("passes", passes),
                     ("permit", permit), ("season", _short(p.get("open_season"), 80)), ("area", p.get("recarea_name") or "")):
            if v:
                rec[k] = v
        out.append(rec)
    return out


def sites_near_trails(sites: Sequence[dict], trails: Sequence[dict], within_m: float = 400) -> List[dict]:
    """Only sites near the start of one of our trails (a trailhead, a day-use area)."""
    if not sites:
        return []
    starts = [t["start"] for t in trails if t.get("start")]
    tree = shapely.STRtree([Point(s) for s in starts]) if starts else None
    out = []
    for s in sites:
        if tree is None:
            break
        hit = tree.query(Point(s["at"]), predicate="dwithin", distance=within_m / 90_000.0)
        if any(haversine_m(s["at"], starts[i]) <= within_m for i in hit):
            out.append(s)
    return out


def wikidata_websites(parks: List[dict], log=print) -> int:
    """Official website (P856) for parks with a wikidata tag and no website, when the item's English label is
    the park's name (the same park, not a namesake)."""
    want = {p["wikidata"]: p for p in parks if p.get("wikidata") and not p.get("website")}
    ids = [q for q in want if re.fullmatch(r"Q\d+", q)]
    n = 0
    for i in range(0, len(ids), 50):
        try:
            r = requests.get("https://www.wikidata.org/w/api.php", timeout=60, headers=UA, params={
                "action": "wbgetentities", "ids": "|".join(ids[i:i + 50]), "props": "claims|labels",
                "languages": "en", "format": "json"})
            r.raise_for_status()
            ents = r.json().get("entities", {})
        except Exception as e:
            log("Wikidata websites: not read:", e)
            return n
        for q, e in ents.items():
            p = want.get(q)
            label = ((e.get("labels") or {}).get("en") or {}).get("value", "")
            if not p or _key(label) != _key(p["name"]):
                continue
            for c in (e.get("claims") or {}).get("P856", []):
                url = ((c.get("mainsnak") or {}).get("datavalue") or {}).get("value")
                if isinstance(url, str) and url.startswith("http"):
                    p["website"] = url
                    p["website_source"] = "Wikidata"
                    n += 1
                    break
    return n


def _key(s):
    return re.sub(r"[^a-z0-9]", "", (s or "").lower())


def crossings(trail: dict, parks: Sequence[dict], max_n: int = 3) -> List[dict]:
    """Where the trail goes into a park from outside it: {"park", "park_id", "at", "along"}."""
    coords = trail.get("coords") or []
    if len(coords) < 2:
        return []
    line = LineString(coords)
    out = []
    for p in parks:
        g = p["geom"]
        if not line.intersects(g.boundary) or g.contains(Point(coords[0])):
            continue   # a trail starting inside needs no mark: the trail page names the park
        hit = line.intersection(g.boundary)
        pts = [hit] if hit.geom_type == "Point" else [x for x in getattr(hit, "geoms", []) if x.geom_type == "Point"]
        if not pts:
            continue
        first = min(pts, key=lambda q: line.project(q))
        along = line.project(first) / max(line.length, 1e-12) * float(trail.get("one_way_m") or trail.get("length_m") or 0)
        out.append({"park": p["name"], "park_id": p["id"], "at": [round(first.x, 6), round(first.y, 6)], "along": round(along)})
    out.sort(key=lambda c: c["along"])
    return out[:max_n]
