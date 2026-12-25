"""Download source data. Runs in GitHub Actions (these hosts are public, no keys)."""
from __future__ import annotations

import json
import os
import subprocess
import time
from typing import Dict, List, Sequence, Tuple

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
            if attempt == 4:
                raise
            print(f"download retry {attempt + 1} for {url}: {e}", flush=True)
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
                 page: int = 1000) -> List[dict]:
    """Paged envelope query returning GeoJSON features in WGS84. Checks the total against the server's own
    count and retries with smaller pages if pages came back short (Dec 22 2026: one run got 51 of 427)."""
    expected = arcgis_count(url, bbox, where)
    for size in (page, 200, 100):
        feats = _arcgis_pages(url, bbox, out_fields, where, size)
        if expected is None or len(feats) >= expected:
            return feats
        print(f"{url}: got {len(feats)} of {expected} features with page size {size}; retrying", flush=True)
        time.sleep(5)
    raise RuntimeError(f"{url}: only {len(feats)} of {expected} features after retries")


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
        params = {
            "where": where,
            "geometry": ",".join(str(v) for v in bbox),
            "geometryType": "esriGeometryEnvelope",
            "inSR": "4326",
            "spatialRel": "esriSpatialRelIntersects",
            "outFields": out_fields,
            "outSR": "4326",
            "returnGeometry": "true",
            "resultOffset": str(offset),
            "resultRecordCount": str(page),
            "f": "geojson",
        }
        for attempt in range(4):
            try:
                r = requests.get(url, params=params, timeout=120, headers=UA)
                r.raise_for_status()
                data = r.json()
                break
            except Exception:
                if attempt == 3:
                    raise
                time.sleep(3 * (attempt + 1))
        if "error" in data:
            raise RuntimeError(f"{url}: {data['error']}")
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
                                         "hiker_pedestrian_managed,hiker_pedestrian_accpt,trail_class,"
                                         "national_trail_designation,gis_miles")


USGS_TRAILS = "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer/37/query"


def nps_trails_from_usgs(bbox) -> List[dict]:
    """The Park Service's trail lines as USGS's National Map serves them (its trails layer, public domain), shaped
    like the NPS service's features, for when the NPS service doesn't answer."""
    feats = arcgis_query(USGS_TRAILS, bbox, "name,namealternate,trailtype,sourceoriginator,primarytrailmaintainer",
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
                                   "VIA": "USGS National Map"}})
    return out


def usfs_trails_from_usgs(bbox) -> List[dict]:
    """The Forest Service's trail lines from USGS's National Map, shaped like the Forest Service service's
    features, for when that service doesn't answer."""
    feats = arcgis_query(USGS_TRAILS, bbox, "name,trailnumber,trailtype,sourceoriginator,primarytrailmaintainer,lengthmiles",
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
                                   "gis_miles": p.get("lengthmiles"), "via": "USGS National Map"}})
    return out
