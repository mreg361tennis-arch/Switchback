"""Download source data. Runs in GitHub Actions (these hosts are public, no keys)."""
from __future__ import annotations

import json
import os
import subprocess
import time
from typing import Dict, List, Optional, Sequence, Tuple

import re
import requests

from .geo import Coord

UA = {"User-Agent": "switchback-trail-build (personal hiking app; github.com/mreg361tennis-arch/switchback)"}

GEOFABRIK_AZ = "https://download.geofabrik.de/north-america/us/arizona-latest.osm.pbf"
NPS_TRAILS = ("https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/"
              "NPS_Public_Trails/FeatureServer/0/query")
USFS_TRAILS = ("https://apps.fs.usda.gov/arcx/rest/services/EDW/"
               "EDW_TrailNFSPublish_01/MapServer/0/query")


def download(url: str, path: str) -> str:
    if os.path.exists(path) and os.path.getsize(path) > 0:
        return path
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    for attempt in range(5):
        try:
            with requests.get(url, stream=True, timeout=120, headers=UA) as r:
                r.raise_for_status()
                tmp = path + ".part"
                with open(tmp, "wb") as f:
                    for chunk in r.iter_content(1 << 20):
                        f.write(chunk)
                os.replace(tmp, path)
            return path
        except Exception as e:  # transient network errors on hosted runners
            print(f"download retry {attempt + 1} for {url}: {e}", flush=True)
            if attempt == 1:
                # "Network is unreachable" on some runners is the IPv6 route (Dec 27 2026): curl over IPv4
                try:
                    subprocess.run(["curl", "-4", "-fsSL", "--retry", "4", "--retry-all-errors", "--retry-delay", "15",
                                    "-o", path + ".part", url], check=True, timeout=1800)
                    os.replace(path + ".part", path)
                    return path
                except Exception as e2:
                    print(f"curl over IPv4 failed too for {url}: {e2}", flush=True)
            if attempt == 4:
                raise
            time.sleep(15 * (attempt + 1))
    return path


def osm_extract(cache: str, bbox: Sequence[float], url: str = GEOFABRIK_AZ, region_id: str = "region") -> str:
    """State extract from Geofabrik, cut to the region with osmium-tool."""
    full = download(url, os.path.join(cache, "osm", os.path.basename(url)))
    out = os.path.join(cache, f"{region_id}.osm.pbf")
    b = ",".join(str(v) for v in bbox)
    subprocess.run(["osmium", "extract", "-b", b, "-s", "smart", "--overwrite", "-o", out, full], check=True)
    return out


def arcgis_query(url: str, bbox: Sequence[float], out_fields: str, where: str = "1=1",
                 page: int = 200) -> List[dict]:
    """Every feature in the envelope, as GeoJSON in WGS84, or an error: never a short answer.

    Asks the service for the ids of every matching feature first (an answer that isn't limited by its page size),
    then fetches them by id in that fixed order and checks that each one came back. Paging with resultOffset and no
    order can repeat some features and skip others on some servers, and the old check (total against the count)
    passed such an answer (Jan 1 2027). A service that leaves ids out after retries raises, so the build keeps the
    live square rather than publish the short answer."""
    ids, oid = _arcgis_ids(url, bbox, where)
    if ids is None:
        # a layer that doesn't give ids: the old way, pages checked against the count
        return _arcgis_paged_checked(url, bbox, out_fields, where)
    got: Dict[int, dict] = {}
    for attempt in range(3):
        todo = [i for i in ids if i not in got]
        for k in range(0, len(todo), page):
            chunk = todo[k:k + page]
            fields = out_fields if out_fields.strip() == "*" or oid in out_fields.split(",") else out_fields + "," + oid
            data = _arcgis_get(url, {"objectIds": ",".join(str(i) for i in chunk), "outFields": fields,
                                     "outSR": "4326", "returnGeometry": "true", "f": "geojson"})
            for f in data.get("features", []):
                fid = f.get("id")
                if fid is None:
                    fid = (f.get("properties") or {}).get(oid)
                if fid is not None:
                    got[int(fid)] = f
        if len(got) >= len(ids):
            break
        print(f"{url}: {len(got)} of {len(ids)} features after try {attempt + 1}; asking again for the rest", flush=True)
        time.sleep(5 * (attempt + 1))
    missing = [i for i in ids if i not in got]
    if missing:
        raise RuntimeError(f"{url}: only {len(got)} of {len(ids)} features after retries (ids left out: {missing[:10]})")
    return [got[i] for i in ids]


def _arcgis_get(url: str, params: dict) -> dict:
    for attempt in range(4):
        try:
            r = requests.get(url, params=params, timeout=120, headers=UA)
            r.raise_for_status()
            data = r.json()
            if "error" in data:
                raise RuntimeError(f"{url}: {data['error']}")
            return data
        except Exception:
            if attempt == 3:
                raise
            time.sleep(3 * (attempt + 1))
    return {}


def _arcgis_ids(url: str, bbox, where: str):
    """The sorted ids of every feature matching, and the id field's name; (None, None) if the layer won't say."""
    try:
        data = _arcgis_get(url, {"where": where, "geometry": ",".join(str(v) for v in bbox),
                                 "geometryType": "esriGeometryEnvelope", "inSR": "4326",
                                 "spatialRel": "esriSpatialRelIntersects", "returnIdsOnly": "true", "f": "json"})
    except Exception as e:
        raise RuntimeError(f"{url}: no list of ids: {e}")
    ids = data.get("objectIds")
    if ids is None and "objectIdFieldName" not in data:
        return None, None
    return sorted(int(i) for i in (ids or [])), data.get("objectIdFieldName") or "OBJECTID"


def _arcgis_paged_checked(url: str, bbox, out_fields: str, where: str) -> List[dict]:
    expected = arcgis_count(url, bbox, where)
    if expected is None:
        raise RuntimeError(f"{url}: gives neither ids nor a count, so a short answer couldn't be told")
    for size in (1000, 200, 100):
        feats = _arcgis_pages(url, bbox, out_fields, where, size)
        if len(feats) == expected:
            return feats
        print(f"{url}: got {len(feats)} of {expected} features with page size {size}; retrying", flush=True)
        time.sleep(5)
    raise RuntimeError(f"{url}: {len(feats)} features, not the {expected} the service counts, after retries")


def arcgis_count(url: str, bbox, where: str = "1=1"):
    params = {"where": where, "geometry": ",".join(str(v) for v in bbox), "geometryType": "esriGeometryEnvelope",
              "inSR": "4326", "spatialRel": "esriSpatialRelIntersects", "returnCountOnly": "true", "f": "json"}
    try:
        r = requests.get(url, params=params, timeout=120, headers=UA)
        r.raise_for_status()
        return int(r.json()["count"])
    except Exception:
        return None


def _arcgis_pages(url: str, bbox, out_fields: str, where: str, page: int) -> List[dict]:
    feats: List[dict] = []
    offset = 0
    while True:
        data = _arcgis_get(url, {
            "where": where, "geometry": ",".join(str(v) for v in bbox), "geometryType": "esriGeometryEnvelope",
            "inSR": "4326", "spatialRel": "esriSpatialRelIntersects", "outFields": out_fields, "outSR": "4326",
            "returnGeometry": "true", "resultOffset": str(offset), "resultRecordCount": str(page), "f": "geojson"})
        batch = data.get("features", [])
        feats.extend(batch)
        exceeded = data.get("exceededTransferLimit") or data.get("properties", {}).get("exceededTransferLimit")
        if len(batch) < page and not exceeded:
            break
        if not batch:
            break
        offset += len(batch)
    return feats


def lines_from_feature(f: dict) -> List[List[Coord]]:
    g = f.get("geometry") or {}
    t = g.get("type")
    if t == "LineString":
        return [[tuple(c[:2]) for c in g["coordinates"]]]
    if t == "MultiLineString":
        return [[tuple(c[:2]) for c in part] for part in g["coordinates"]]
    return []


def nps_trails(bbox) -> List[dict]:
    return arcgis_query(NPS_TRAILS, bbox, "TRLNAME,TRLALTNAME,MAPLABEL,UNITCODE,UNITNAME,TRLSTATUS,"
                                        "TRLCLASS,TRLUSE,PUBLICDISPLAY,OPENTOPUBLIC,EDITDATE")


def usfs_trails(bbox) -> List[dict]:
    return arcgis_query(USFS_TRAILS, bbox, "trail_name,trail_no,trail_type,admin_org,managing_org,"
                                         "hiker_pedestrian_managed,hiker_pedestrian_accpt,hiker_pedestrian_accpt_disc,"
                                         "terra_motorized,motorcycle_managed,motorcycle_accpt,motorcycle_accpt_disc,"
                                         "atv_managed,atv_accpt,atv_accpt_disc,fourwd_managed,fourwd_accpt,fourwd_accpt_disc,"
                                         "trail_class,national_trail_designation,gis_miles")


USGS_TRAILS = "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer/37/query"


def nps_trails_from_usgs(bbox) -> List[dict]:
    """The Park Service's trail lines as USGS's National Map serves them (its trails layer, public domain), shaped
    like the NPS service's features, for when the NPS service doesn't answer."""
    feats = arcgis_query(USGS_TRAILS, bbox, "name,namealternate,trailtype,hikerpedestrian,motorcycle,ohvover50inches,ohvisorunder50inches,sourceoriginator,primarytrailmaintainer",
                         where="sourceoriginator='National Park Service'")
    out = []
    for f in feats:
        p = f.get("properties") or {}
        nm = (p.get("name") or "").strip()
        if not nm:
            continue
        out.append({"type": "Feature", "geometry": f.get("geometry"),
                    "properties": {"TRLNAME": nm, "TRLALTNAME": p.get("namealternate") or "", "MAPLABEL": nm,
                                   "UNITCODE": "", "UNITNAME": "", "TRLSTATUS": "", "PUBLICDISPLAY": "",
                                   "trailtype": p.get("trailtype") or "", "hikerpedestrian": p.get("hikerpedestrian") or "",
                                   **{k: p.get(k) or "" for k in ("motorcycle", "ohvover50inches", "ohvisorunder50inches")}, "VIA": "USGS National Map"}})
    return out


def _trail_name_key(n: str) -> str:
    n = re.sub(r"#\s*\w+", " ", (n or "").lower())
    return " ".join(w for w in re.findall(r"[a-z0-9]+", n) if w not in ("trail", "trails", "tr", "no"))


def missing_from(answer: List[dict], copy: List[dict], near_m: float = 30.0, covered: float = 0.5,
                 name_field: Optional[str] = None) -> List[dict]:
    """The lines of `copy` (USGS's copy of an agency's trails) that the agency's own `answer` leaves out: under
    `covered` of the line lies within `near_m` of any answered line. A service can answer for some parks and
    silently leave others out, so its answer is topped up from the copy, never replaced.

    With `name_field`, a copy line whose name the answer already has is never added: the agency has that trail, and
    the copy's line for it is an older or other alignment that would be stitched onto the agency's line under the
    same name (Jan 1 2027: Kentucky Camp #164, 16.9 mi from the Forest Service, listed as 19.2 mi with the copy's
    4.8 mi line joined to it)."""
    if name_field:
        have_names = {_trail_name_key((f.get("properties") or {}).get(name_field) or "") for f in answer}
        copy = [f for f in copy if _trail_name_key((f.get("properties") or {}).get(name_field) or "") not in have_names]
    from shapely.geometry import LineString
    from shapely.ops import unary_union
    import math as _m
    def lines(f):
        return [l for l in lines_from_feature(f) if len(l) > 1]
    pts = [c for f in copy for l in lines(f) for c in l]
    if not pts:
        return []
    lat0 = sum(c[1] for c in pts) / len(pts)
    kx, ky = 111_320.0 * _m.cos(_m.radians(lat0)), 110_540.0
    def proj(l):
        return LineString([(x * kx, y * ky) for x, y in l])
    have = [proj(l) for f in answer for l in lines(f)]
    zone = unary_union([g.buffer(near_m) for g in have]) if have else None
    out = []
    for f in copy:
        ls = [proj(l) for l in lines(f)]
        total = sum(g.length for g in ls)
        if total <= 0:
            continue
        inside = sum(g.intersection(zone).length for g in ls) if zone is not None else 0.0
        if inside / total < covered:
            out.append(f)
    return out


def usfs_trails_from_usgs(bbox) -> List[dict]:
    """The Forest Service's trail lines from USGS's National Map, shaped like the Forest Service service's
    features, for when that service doesn't answer."""
    feats = arcgis_query(USGS_TRAILS, bbox, "name,trailnumber,trailtype,hikerpedestrian,motorcycle,ohvover50inches,ohvisorunder50inches,sourceoriginator,primarytrailmaintainer,lengthmiles",
                         where="sourceoriginator='U.S. Forest Service'")
    out = []
    for f in feats:
        p = f.get("properties") or {}
        nm = (p.get("name") or "").strip()
        if not nm:
            continue
        out.append({"type": "Feature", "geometry": f.get("geometry"),
                    "properties": {"trail_name": nm, "trail_no": p.get("trailnumber") or "",
                                   "trail_type": (p.get("trailtype") or "").upper(), "admin_org": "",
                                   "gis_miles": p.get("lengthmiles"), "hikerpedestrian": p.get("hikerpedestrian") or "",
                                   **{k: p.get(k) or "" for k in ("motorcycle", "ohvover50inches", "ohvisorunder50inches")}, "via": "USGS National Map"}})
    return out


# Extra official layers, used only when EXTRA_SOURCES names them (a test build to measure what they add).
AZ_STATE_PARKS = ("https://services1.arcgis.com/KbxwQRRfWyEYLgp4/arcgis/rest/services/"
                  "Arizona_State_Parks_and_Trails_Freedom_250/FeatureServer/62/query")
NPS_POIS = ("https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/NPS_Public_POIs/FeatureServer/0/query",
            "https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/NPS_Public_POIs_Geographic/FeatureServer/0/query")
# names that say a line isn't for walking; "jeep" and "road" alone don't (the line's own fields decide, trails.py)
_NOT_HIKING = re.compile(r"snowmobil|\bohv\b|\borv\b|\batv\b|\butv\b|motori[sz]ed|motorcycle|4x4|water trail|canoe|kayak|paddl|"
                         r"enduro|race|bike only|ski\b|\bproposed\b", re.I)


def usgs_trails(bbox) -> List[dict]:
    """USGS National Digital Trails (public domain) where walking is allowed, from originators other than the Park
    Service and the Forest Service (their own services already give those)."""
    feats = arcgis_query(USGS_TRAILS, bbox, "name,namealternate,trailnumber,hikerpedestrian,motorcycle,ohvover50inches,ohvisorunder50inches,trailtype,sourceoriginator",
                         where="hikerpedestrian IN ('Yes','Y') AND trailtype='Terra Trail'")
    out = []
    for f in feats:
        p = f.get("properties") or {}
        nm = (p.get("name") or "").strip()
        org = (p.get("sourceoriginator") or "")
        if not nm or _NOT_HIKING.search(nm) or org in ("National Park Service", "U.S. Forest Service"):
            continue
        out.append({"type": "Feature", "geometry": f.get("geometry"),
                    "properties": {"name": nm, "org": org, "hikerpedestrian": "Yes",
                                   **{k: p.get(k) or "" for k in ("motorcycle", "ohvover50inches", "ohvisorunder50inches")}}})
    return out


def az_state_parks_trails(bbox) -> List[dict]:
    feats = arcgis_query(AZ_STATE_PARKS, bbox, "TrailName,Foot,Motorized,PrimeUse,Manager")
    out = []
    for f in feats:
        p = f.get("properties") or {}
        nm = (p.get("TrailName") or "").strip()
        if (not nm or _NOT_HIKING.search(nm) or str(p.get("Foot") or "").lower() in ("no", "n")
                or str(p.get("Motorized") or "").lower() in ("yes", "y")):
            continue
        out.append({"type": "Feature", "geometry": f.get("geometry"), "properties": {"name": nm, "org": "Arizona State Parks",
                                                                                     "Foot": p.get("Foot") or ""}})
    return out


_POI_KEEP = [(r"trailhead", "trailhead"), (r"overlook|viewpoint|vista|view", "viewpoint"), (r"peak|summit|mountain", "peak"),
             (r"waterfall|falls", "waterfall"), (r"arch|bridge \(natural\)|natural bridge", "landmark"), (r"spring", "spring"),
             (r"cave", "cave"), (r"junction|intersection", "junction"), (r"ruin|historic|cultural|petroglyph|archeolog", "landmark"),
             (r"campground|campsite|backcountry", "campground"), (r"natural feature|point of interest|landmark|rock|canyon", "landmark")]
_POI_DROP = re.compile(r"restroom|toilet|parking|picnic|ranger|information|visitor|food|lodg|gas|store|shuttle|entrance|"
                       r"fee|water fill|drinking|trash|recycl|post office|bus|lot\b|amphitheat|telephone|atm", re.I)


def nps_pois(bbox) -> List[Tuple[Coord, str, str]]:
    """Named NPS points of interest people walk to, as (coord, name, kind); raises if no copy answers."""
    last = None
    for url in NPS_POIS:
        try:
            feats = arcgis_query(url, bbox, "*")
        except Exception as e:
            last = e
            continue
        out = []
        for f in feats:
            p = {k.lower(): v for k, v in (f.get("properties") or {}).items()}
            g = f.get("geometry") or {}
            if g.get("type") != "Point":
                continue
            nm = str(p.get("poiname") or p.get("name") or p.get("poi_name") or "").strip()
            ty = " ".join(str(p.get(k) or "") for k in ("poitype", "type", "poi_type", "category", "maplabel"))
            if not nm or _POI_DROP.search(ty + " " + nm):
                continue
            kind = next((k for pat, k in _POI_KEEP if re.search(pat, ty, re.I)), None)
            if kind:
                out.append((tuple(g["coordinates"][:2]), nm, kind))
        return out
    raise RuntimeError(f"NPS points of interest: no copy answered ({last})")


MO_DNR_SECTIONS = "https://gis.dnr.mo.gov/server/rest/services/sphs_trails/SPHS_trails_public/MapServer/8/query"


def mo_trail_sections(bbox) -> List[dict]:
    """Missouri DNR's layer of trails outside state parks (mostly Ozark Trail sections), walking ones only."""
    feats = arcgis_query(MO_DNR_SECTIONS, bbox, "TRAIL_NAME,TRAIL_USE,TRAIL_TYPE,TRAIL_ASSOC")
    out = []
    for f in feats:
        p = f.get("properties") or {}
        nm = (p.get("TRAIL_NAME") or "").strip()
        use = str(p.get("TRAIL_USE") or "")
        if not nm or _NOT_HIKING.search(nm) or (use and not re.search(r"hik|foot|ped|walk|multi", use, re.I)):
            continue
        out.append({"type": "Feature", "geometry": f.get("geometry"), "properties": {"name": nm, "org": p.get("TRAIL_ASSOC") or "Missouri DNR"}})
    return out


def state_shape(cache: str, extract_url: str):
    """The outline Geofabrik cuts its state extract to (its .poly file beside the .osm.pbf), as a shapely shape, or
    None when the extract has none. Lines from the national sources (USGS, Forest Service, Park Service) don't stop at
    a state line, so a square on the border can pick up a neighbour's trails (Jan 2 2027: Shimek Forest, Iowa, in a
    Missouri square); those belong with that state."""
    from shapely.geometry import Polygon
    from shapely.ops import unary_union
    if not extract_url.endswith("-latest.osm.pbf"):
        return None
    url = extract_url[: -len("-latest.osm.pbf")] + ".poly"
    path = download(url, os.path.join(cache, "osm", os.path.basename(url)))
    rings, cur, hole, parts = [], None, False, []
    lines = [l.strip() for l in open(path) if l.strip()]
    for l in lines[1:]:
        if cur is None:
            if l == "END":
                break
            cur, hole = [], l.startswith("!")
        elif l == "END":
            if len(cur) >= 3:
                rings.append((hole, cur))
            cur = None
        else:
            x, y = l.split()[:2]
            cur.append((float(x), float(y)))
    outer = [Polygon(r) for h, r in rings if not h]
    holes = [Polygon(r) for h, r in rings if h]
    if not outer:
        return None
    shape = unary_union(outer)
    if holes:
        shape = shape.difference(unary_union(holes))
    return shape.buffer(0.003)   # about 300 m: a trailhead on the line is still in

