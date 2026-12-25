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


def restricted(state: str, cache: str, bbox, log=print, trails: Optional[List[dict]] = None) -> List[dict]:
    """Land a route shouldn't be sent into without a warning, clipped to bbox and simplified to about 20 m:
    tribal land from PAD-US's Proclamation layer (Mang_Type TRIB) unless coded open (OA), and any area PAD-US
    codes closed to the public (Pub_Access XA). Each {"name", "kind": "tribal"|"closed", "access", "source",
    "rings": [[[lon, lat], ...], ...]} with its holes as further rings (even-odd)."""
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
        box = shapely.box(bbox[0] - 0.05, bbox[1] - 0.05, bbox[2] + 0.05, bbox[3] + 0.05)
        out = []
        for layer, want in ((next((l for l in layers if "proclamation" in l.lower()), None), "tribal"),
                            (next((l for l in layers if "fee" in l.lower() and "designation" not in l.lower()), None), "closed")):
            if not layer:
                continue
            info = pyogrio.read_info(src, layer=layer)
            to_layer = Transformer.from_crs("EPSG:4326", info["crs"], always_xy=True)
            to_wgs = Transformer.from_crs(info["crs"], "EPSG:4326", always_xy=True)
            xs, ys = to_layer.transform([box.bounds[0], box.bounds[2], box.bounds[0], box.bounds[2]],
                                        [box.bounds[1], box.bounds[1], box.bounds[3], box.bounds[3]])
            meta, _, geoms, cols = pyogrio.raw.read(src, layer=layer, columns=["Mang_Type", "Pub_Access", "Unit_Nm"],
                                                    bbox=(min(xs), min(ys), max(xs), max(ys)))
            names = list(meta["fields"])
            for i, wkb in enumerate(geoms):
                row = {n: str(cols[j][i] or "") for j, n in enumerate(names)}
                if wkb is None:
                    continue
                if want == "tribal" and not (row["Mang_Type"] == "TRIB" and row["Pub_Access"] != "OA"):
                    continue
                if want == "closed" and row["Pub_Access"] != "XA":
                    continue
                g = shapely.transform(shapely.from_wkb(wkb), lambda c: _tx(to_wgs, c))
                g = (g if g.is_valid else g.buffer(0)).intersection(box).simplify(0.0002)
                for poly in getattr(g, "geoms", [g]):
                    if poly.geom_type != "Polygon" or poly.is_empty or poly.area < 1e-8:
                        continue
                    rings = [poly.exterior] + list(poly.interiors)
                    out.append({"name": row["Unit_Nm"] or ("Tribal land" if want == "tribal" else "Closed area"),
                                "kind": want, "access": row["Pub_Access"], "source": SOURCE,
                                "rings": [[[round(x, 5), round(y, 5)] for x, y in r.coords] for r in rings]})
        out = keep_open_trails(out, trails or [], log=log)
        log(f"PAD-US {state}: restricted areas in this region: {[(a['name'], a['kind'], a['access']) for a in out][:30]}")
        return out
    except Exception as e:
        log(f"PAD-US {state}: restricted areas not read: {e}")
        return []


def report(trails: List[dict], places: list, areas: List[dict], log=print) -> None:
    """Prints our trails whose line enters a restricted area and named places inside one (for checking)."""
    if not areas:
        return
    polys = [shapely.Polygon(a["rings"][0], a["rings"][1:]) for a in areas]
    tree = shapely.STRtree(polys)
    hits = []
    for t in trails:
        if len(t.get("coords") or []) < 2:
            continue
        line = shapely.LineString(t["coords"])
        inside = [areas[i]["name"] for i in tree.query(line, predicate="intersects")]
        if inside:
            hits.append((t.get("name"), t.get("source"), sorted(set(inside))))
    log(f"RESTRICTED trails entering tribal or closed land: {len(hits)}")
    for h in hits:
        log(f"RESTRICTED trail | {h[0]} | {h[1]} | {h[2]}")
    for p in places:
        if len(p) >= 4 and p[1] != "trailhead":
            q = shapely.Point(p[2], p[3])
            inside = [areas[i]["name"] for i in tree.query(q, predicate="intersects")]
            if inside:
                log(f"RESTRICTED place | {p[0]} | {p[1]} | {inside}")


def keep_open_trails(areas: List[dict], trails: List[dict], log=print) -> List[dict]:
    """PAD-US's closed code (XA) is often wrong where people hike (Missouri river accesses, conservation areas,
    land trusts): a closed area a named trail runs into is dropped. Tribal areas always stay."""
    lines = [shapely.LineString(t["coords"]) for t in trails
             if t.get("name") and len(t.get("coords") or []) > 1 and t.get("source") not in ("via", "combo")]
    if not lines:
        return areas
    tree = shapely.STRtree(lines)
    kept, dropped = [], []
    for a in areas:
        if a["kind"] == "closed" and len(tree.query(shapely.Polygon(a["rings"][0], a["rings"][1:]), predicate="intersects")):
            dropped.append(a["name"])
            continue
        kept.append(a)
    if dropped:
        log(f"PAD-US closed areas dropped because a named trail runs into them: {sorted(set(dropped))}")
    return kept
