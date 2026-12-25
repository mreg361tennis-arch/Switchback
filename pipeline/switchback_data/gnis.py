"""USGS Geographic Names (GNIS) Domestic Names: public-domain place names with locations, used for places a hike
turns around at or passes that OpenStreetMap lacks or names differently (Havasupai Gardens, Horseshoe Mesa, Rhyolite
Canyon, a stock tank). Only names near one of our trails are kept: searchable and used for matching, never drawn as
map pins. Each keeps its GNIS id and its variant names from GNIS's all-names file."""
import csv
import io
import os
import re
import zipfile
from functools import lru_cache
from typing import Dict, List

URL = "https://prd-tnm.s3.amazonaws.com/StagedProducts/GeographicNames/DomesticNames/DomesticNames_{st}_Text.zip"
ALL_NAMES = "https://prd-tnm.s3.amazonaws.com/StagedProducts/GeographicNames/Topical/AllNames_National_Text.zip"
# feature class -> our kind. Points a hike goes to keep "named"; canyons, creeks and tanks get their own kind, since a
# canyon's point is its mouth and a hike may only pass it. Populated places, canals, civil and census areas are left
# out: towns and boundaries, not places on a hike.
KINDS = {"Summit": "named", "Spring": "named", "Gap": "named", "Arch": "named", "Falls": "named", "Pillar": "named",
         "Cliff": "named", "Flat": "named", "Bench": "named", "Plain": "named", "Basin": "named", "Area": "named",
         "Crater": "named", "Ridge": "named", "Cape": "named", "Lake": "lake", "Valley": "canyon", "Stream": "creek",
         "Reservoir": "tank", "Rapids": "named", "Range": "named", "Island": "named", "Crossing": "named"}
CLASSES = set(KINDS)
HISTORICAL = re.compile(r"\(historical\)", re.I)


def kind_for(cls: str, name: str) -> str:
    k = KINDS.get(cls, "named")
    if k == "tank" and not re.search(r"\b(tanks?|reservoir)\b", name, re.I):
        k = "lake"      # a reservoir called a lake or pond
    return k


def parse(text: str):
    """[(name, class, lon, lat, gnis_id, src_lon, src_lat)] from the pipe-separated file; historical names left out."""
    out = []
    for r in csv.DictReader(io.StringIO(text.lstrip("\ufeff")), delimiter="|"):
        try:
            lat, lon = float(r["prim_lat_dec"]), float(r["prim_long_dec"])
        except (KeyError, TypeError, ValueError):
            continue
        name, cls = r.get("feature_name") or "", r.get("feature_class")
        if cls not in CLASSES or not name or not (lat or lon) or HISTORICAL.search(name):
            continue
        try:
            slat, slon = float(r.get("source_lat_dec") or 0), float(r.get("source_long_dec") or 0)
        except ValueError:
            slat = slon = 0.0
        out.append((name, cls, lon, lat, r.get("feature_id") or "", slon, slat))
    return out


def _fetch(url: str, cache: str):
    if not os.path.exists(cache):
        import requests
        r = requests.get(url, timeout=300)
        r.raise_for_status()
        with open(cache + ".part", "wb") as f:
            f.write(r.content)
        os.replace(cache + ".part", cache)
    return cache


@lru_cache(maxsize=4)
def load(state: str):
    """Names for one state (two-letter code); [] when the file can't be had (the build goes on without it)."""
    if not state:
        return []
    cache = os.path.join(os.environ.get("SB_CACHE", "/tmp"), f"gnis_{state}.zip")
    try:
        _fetch(URL.format(st=state.upper()), cache)
        with zipfile.ZipFile(cache) as z:
            name = next(n for n in z.namelist() if n.endswith(".txt"))
            return parse(z.read(name).decode("utf-8", "replace"))
    except Exception as e:  # noqa: BLE001 - a missing names file only means fewer places
        print("GNIS names not loaded:", state, e)
        return []


def variants(ids) -> Dict[str, List[str]]:
    """Variant names by GNIS id, from the national all-names file (streamed; {} if it can't be had)."""
    want = set(i for i in ids if i)
    if not want:
        return {}
    cache = os.path.join(os.environ.get("SB_CACHE", "/tmp"), "gnis_allnames.zip")
    out: Dict[str, List[str]] = {}
    try:
        _fetch(ALL_NAMES, cache)
        with zipfile.ZipFile(cache) as z:
            name = next(n for n in z.namelist() if n.endswith(".txt"))
            with z.open(name) as fh:
                for i, line in enumerate(io.TextIOWrapper(fh, "utf-8", errors="replace")):
                    if i == 0:
                        continue
                    p = line.split("|", 3)
                    if len(p) > 2 and p[0] in want and p[2] == "Variant" and p[1] and not HISTORICAL.search(p[1]):
                        if p[1] not in out.setdefault(p[0], []):
                            out[p[0]].append(p[1])
    except Exception as e:  # noqa: BLE001
        print("GNIS variant names not loaded:", e)
    return out
