"""USGS PAD-US 4.0 (public domain, per its ScienceBase item and metadata): who manages the land each trail
starts on, and what kind of land it is. Read from the state download, cached by the build. A failure leaves
the trails without it, never with a guess."""
import os
import zipfile
from typing import Dict, List, Optional

import requests
import shapely

from .sources import UA

STATE_FILES = {   # PAD-US 4.0 State Downloads (ScienceBase item 652d4f80d34e44db0e2ee45c)
    "AZ": "https://www.sciencebase.gov/catalog/file/get/652d4f80d34e44db0e2ee45c?f=__disk__f4%2Fa1%2Ff9%2Ff4a1f9e14f183182a9798fee2e27171124813834",
    "MO": "https://www.sciencebase.gov/catalog/file/get/652d4f80d34e44db0e2ee45c?f=__disk__9a%2F51%2F42%2F9a5142d7d05b374ffdaa60601a91dd5fa600c4df",
}
SOURCE = "USGS PAD-US 4.0"
WANT = ["Mang_Name", "d_Mang_Nam", "d_Mang_Name", "Mang_Type", "d_Mang_Typ", "d_Mang_Type", "Des_Tp", "d_Des_Tp",
        "Unit_Nm", "Pub_Access", "d_Pub_Acce", "d_Pub_Access"]


def _download(state: str, cache: str) -> Optional[str]:
    url = STATE_FILES.get(state)
    if not url:
        return None
    os.makedirs(os.path.join(cache, "padus"), exist_ok=True)
    path = os.path.join(cache, "padus", f"PADUS4_0_State_{state}_GDB.zip")
    if not os.path.exists(path):
        r = requests.get(url, timeout=600, headers=UA, stream=True)
        r.raise_for_status()
        with open(path + ".part", "wb") as f:
            for chunk in r.iter_content(1 << 20):
                f.write(chunk)
        os.replace(path + ".part", path)
    return path


def load(state: str, cache: str, bbox, log=print) -> List[dict]:
    """Polygons in WGS84 touching bbox, each {"geom", "manager", "type", "designation", "unit", "access"}."""
    try:
        import pyogrio
        from pyproj import Transformer
        path = _download(state, cache)
        if not path:
            return []
        with zipfile.ZipFile(path) as z:
            gdb = next(n.split(".gdb/")[0] + ".gdb" for n in z.namelist() if ".gdb/" in n)
        src = f"/vsizip/{path}/{gdb}"
        layers = [l[0] for l in pyogrio.list_layers(src)]
        layer = next((l for l in layers if "fee" in l.lower() and "designation" not in l.lower()), None) \
            or next((l for l in layers if "combined" in l.lower()), layers[0])
        info = pyogrio.read_info(src, layer=layer)
        crs = info["crs"]
        fields = [f for f in WANT if f in list(info["fields"])]
        to_layer = Transformer.from_crs("EPSG:4326", crs, always_xy=True)
        xs, ys = to_layer.transform([bbox[0], bbox[2], bbox[0], bbox[2]], [bbox[1], bbox[1], bbox[3], bbox[3]])
        meta, _, geoms, cols = pyogrio.raw.read(src, layer=layer, columns=fields,
                                                bbox=(min(xs), min(ys), max(xs), max(ys)))
        to_wgs = Transformer.from_crs(crs, "EPSG:4326", always_xy=True)
        names = list(meta["fields"])
        out = []
        for i, wkb in enumerate(geoms):
            if wkb is None:
                continue
            g = shapely.from_wkb(wkb)
            g = shapely.transform(g, lambda c: _tx(to_wgs, c))
            row = {n: cols[j][i] for j, n in enumerate(names)}
            def pick(*ks):
                for k in ks:
                    v = row.get(k)
                    if v not in (None, ""):
                        return str(v)
                return ""
            out.append({"geom": g.buffer(0) if not g.is_valid else g,
                        "manager": pick("d_Mang_Nam", "d_Mang_Name", "Mang_Name"),
                        "type": pick("d_Mang_Typ", "d_Mang_Type", "Mang_Type"),
                        "designation": pick("d_Des_Tp", "Des_Tp"),
                        "unit": pick("Unit_Nm"), "access": pick("d_Pub_Acce", "d_Pub_Access", "Pub_Access")})
        log(f"PAD-US {state}: {len(out)} areas from layer {layer}; managers: "
            f"{sorted({o['manager'] for o in out})[:40]}")
        return out
    except Exception as e:
        log(f"PAD-US {state}: not read: {e}")
        return []


def _tx(t, c):
    import numpy as np
    x, y = t.transform(c[:, 0], c[:, 1])
    return np.column_stack([x, y])


def assign(trails: List[dict], areas: List[dict]) -> Dict[str, int]:
    """trail["land"] = the area its start is in (manager, type, designation, unit), or {"unknown": true}."""
    if not areas:
        return {}
    tree = shapely.STRtree([a["geom"] for a in areas])
    counts: Dict[str, int] = {}
    for t in trails:
        if t.get("source") in ("via",) or not t.get("start"):
            continue
        p = shapely.Point(t["start"])
        hit = [areas[i] for i in tree.query(p, predicate="intersects")]
        if not hit:
            t["land"] = {"unknown": True, "source": SOURCE}
            counts["unknown"] = counts.get("unknown", 0) + 1
            continue
        a = min(hit, key=lambda a: a["geom"].area)     # the most specific area
        t["land"] = {k: a[k] for k in ("manager", "type", "designation", "unit") if a[k]}
        t["land"]["source"] = SOURCE
        counts[a["manager"]] = counts.get(a["manager"], 0) + 1
    return counts
