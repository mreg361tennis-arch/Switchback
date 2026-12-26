"""Pack one built square for a GitHub release, and merge the squares' lists for the app.

  python -m switchback_data.area_publish pack SITE_DIR REGION_ID BASE_URL OUT_DIR
      -> OUT_DIR/<id>.json.deflate (raw DEFLATE; the app inflates it) and <id>.meta.json (with its address)
  python -m switchback_data.area_publish index META_DIR OUT_DIR
      -> OUT_DIR/areas.json (every square, for the app) and names.json.deflate (every trail and place name,
         so search finds squares not loaded yet)
"""
import glob
import hashlib
import json
import os
import sys
import zlib


def pack(site, rid, base, out):
    os.makedirs(out, exist_ok=True)
    raw = open(os.path.join(site, "data", "regions", f"{rid}.json"), "rb").read()
    meta = json.load(open(os.path.join(site, "data", "regions", f"{rid}.meta.json")))
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    packed = c.compress(raw) + c.flush()
    open(os.path.join(out, f"{rid}.json.deflate"), "wb").write(packed)
    b = json.loads(raw)
    meta.update({"bundle": f"{base}/{rid}.json.deflate", "bundle_sha1": hashlib.sha1(packed).hexdigest(),
                 "bundle_bytes": len(packed), "raw_bytes": len(raw), "on_demand": True,
                 # names for search across squares not loaded: [name, kind, lon, lat, trail id or ""]
                 "names": [[t["name"], "loop" if t["source"] == "combo" else ("via" if t["source"] == "via" else "trail"),
                            t["start"][0], t["start"][1], t["id"], t.get("subtitle") or t.get("park_name") or t.get("city") or ""]
                           for t in b["trails"]]
                          + [[p[0], p[1], p[2], p[3], "", p[4] if len(p) > 4 else ""] for p in b.get("places") or []]})
    json.dump(meta, open(os.path.join(out, f"{rid}.meta.json"), "w"))
    print(rid, f"{len(raw) / 1e6:.1f} MB -> {len(packed) / 1e6:.2f} MB packed, {len(meta['names'])} names")


def region_names(site_url):
    """Names from the older regions on Pages (Sedona), which the squares leave out: [name, kind, lon, lat, "", id, note].
    The area id is empty because the app always holds those regions."""
    import urllib.request
    out = []
    try:
        idx = json.load(urllib.request.urlopen(site_url.rstrip("/") + "/data/regions.json", timeout=60))
        for r in idx.get("regions", []):
            b = json.load(urllib.request.urlopen(site_url.rstrip("/") + "/" + r["bundle"], timeout=120))
            out += [[t["name"], "loop" if t.get("source") == "combo" else ("via" if t.get("source") == "via" else "trail"),
                     t["start"][0], t["start"][1], "", t["id"], t.get("subtitle") or t.get("park_name") or t.get("city") or ""]
                    for t in b.get("trails", [])]
            print(f"region {r['id']}: {len(b.get('trails', []))} trail names added")
    except Exception as e:
        print("older regions' names not added:", e)
    return out


def index(meta_dir, out, site_url=""):
    os.makedirs(out, exist_ok=True)
    metas = [json.load(open(p)) for p in sorted(glob.glob(os.path.join(meta_dir, "*.meta.json")))]
    names = []
    for m in metas:
        for n in m.pop("names", []):
            names.append(n[:4] + [m["id"]] + n[4:])
    if site_url:
        names += region_names(site_url)
    json.dump({"schema": 1, "regions": metas}, open(os.path.join(out, "areas.json"), "w"), indent=1)
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    packed = c.compress(json.dumps(names, separators=(",", ":")).encode()) + c.flush()
    open(os.path.join(out, "names.json.deflate"), "wb").write(packed)
    print(f"{len(metas)} squares, {sum(m['trail_count'] for m in metas)} listings, {len(names)} names "
          f"({len(packed) / 1e6:.2f} MB packed); packed squares {sum(m['bundle_bytes'] for m in metas) / 1e6:.0f} MB")


if __name__ == "__main__":
    cmd, *rest = sys.argv[1:]
    {"pack": pack, "index": index}[cmd](*rest)
