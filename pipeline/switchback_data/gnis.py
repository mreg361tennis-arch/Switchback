"""USGS Geographic Names (GNIS) Domestic Names: public-domain place names with locations, used for places a hike
turns around at that OpenStreetMap lacks or names differently (Havasupai Gardens, Horseshoe Mesa). Only names
near a trail are kept, as kind "named": searchable and used for matching, never drawn as map pins."""
import csv
import io
import os
import zipfile
from functools import lru_cache

URL = "https://prd-tnm.s3.amazonaws.com/StagedProducts/GeographicNames/DomesticNames/DomesticNames_{st}_Text.zip"
# feature classes a hike can go to
CLASSES = {"Summit", "Spring", "Gap", "Arch", "Falls", "Pillar", "Cliff", "Flat", "Bench", "Plain", "Basin", "Area",
           "Crater", "Ridge", "Cape", "Lake"}


def parse(text: str):
    """[(name, class, lon, lat)] from the pipe-separated file."""
    out = []
    for r in csv.DictReader(io.StringIO(text.lstrip("\ufeff")), delimiter="|"):
        try:
            lat, lon = float(r["prim_lat_dec"]), float(r["prim_long_dec"])
        except (KeyError, TypeError, ValueError):
            continue
        if r.get("feature_class") in CLASSES and r.get("feature_name") and (lat or lon):
            out.append((r["feature_name"], r["feature_class"], lon, lat))
    return out


@lru_cache(maxsize=4)
def load(state: str):
    """Names for one state (two-letter code); [] when the file can't be had (the build goes on without it)."""
    if not state:
        return []
    cache = os.path.join(os.environ.get("SB_CACHE", "/tmp"), f"gnis_{state}.zip")
    try:
        if not os.path.exists(cache):
            import requests
            r = requests.get(URL.format(st=state.upper()), timeout=120)
            r.raise_for_status()
            with open(cache, "wb") as f:
                f.write(r.content)
        with zipfile.ZipFile(cache) as z:
            name = next(n for n in z.namelist() if n.endswith(".txt"))
            return parse(z.read(name).decode("utf-8", "replace"))
    except Exception as e:  # noqa: BLE001 - a missing names file only means fewer places
        print("GNIS names not loaded:", state, e)
        return []
