"""Live check of UNEP-WCMC's official WDPCA FeatureServer. This repo and its logs are public and the
data may not be redistributed, so this prints counts, sizes, times and service metadata only: never a
name, an attribute value of a site or a coordinate, and it writes no file."""
import gzip, json, re, sys, time, urllib.parse, urllib.request, urllib.error

BASE = "https://data-gis.unep-wcmc.org/server/rest/services/ProtectedSites/The_World_Database_of_Protected_Areas/FeatureServer"
UA = "SwitchbackHikingApp/0.7 (personal, noncommercial hiking app)"
FIELDS = "objectid,site_id,site_pid,name_eng,desig_eng,iucn_cat,status,status_yr,mang_auth"


def get(url, params=None, tries=2):
    if params:
        url += "?" + urllib.parse.urlencode(params)
    for k in range(tries):
        t = time.time()
        try:
            r = urllib.request.Request(url, headers={"User-Agent": UA, "Accept-Encoding": "gzip"})
            with urllib.request.urlopen(r, timeout=90) as f:
                raw = f.read(); enc = f.headers.get("Content-Encoding"); hd = dict(f.headers)
            body = gzip.decompress(raw) if enc == "gzip" else raw
            time.sleep(0.7)
            return body, len(raw), time.time() - t - 0.7, hd
        except urllib.error.HTTPError as e:
            print("  HTTP", e.code, "try", k + 1); time.sleep(4)
        except Exception as e:
            print("  error", type(e).__name__, "try", k + 1); time.sleep(4)
    return b"", 0, 0, {}


def js(url, params=None):
    b, n, t, h = get(url, params)
    try:
        return json.loads(b), n, t, h
    except Exception:
        print("  not JSON:", len(b), "bytes"); return {}, n, t, h


def box(b):
    return {"where": "1=1", "geometry": ",".join(map(str, b)), "geometryType": "esriGeometryEnvelope",
            "inSR": 4326, "spatialRel": "esriSpatialRelIntersects"}


def verts(fc):
    n = 0
    for f in fc.get("features", []):
        g = f.get("geometry") or {}
        polys = [g.get("coordinates")] if g.get("type") == "Polygon" else g.get("coordinates") or []
        n += sum(len(r) for p in polys if p for r in p)
    return n


b, n, t, h = get(BASE + "/info/iteminfo", {"f": "json"})
it = json.loads(b)
print("licence, service item:", it.get("licenseInfo"))
s, n, t, h = js(BASE, {"f": "json"})
print("Version in documentInfo:", re.findall(r"Version: \w+ 20\d\d", json.dumps(s.get("documentInfo"))), "| snippet:", re.findall(r"Version: \w+ 20\d\d", it.get("snippet", "")),
      "| citation:", re.findall(r"\[(\w+ 20\d\d)\]", it.get("accessInformation", "")), "| layer 1:", re.findall(r"Version: \w+ 20\d\d", json.dumps(js(BASE + "/1", {"f": "json"})[0])))
SRC = f"{BASE}/1/query"
print("== does a short page mean the end? offsets against the id list")
q = box([-112.9, 34.4, -110.9, 35.9])
ids = sorted(js(SRC, {**q, "returnIdsOnly": "true", "f": "json"})[0]["objectIds"])
for how in ("rows received", "rows asked"):
    seen = []; k = 0; sizes = []
    while len(sizes) < 15:
        d = js(SRC, {**q, "outFields": "objectid", "returnGeometry": "false", "f": "geojson", "orderByFields": "objectid", "resultOffset": k, "resultRecordCount": 7})[0]
        fs = d.get("features", []); sizes.append(len(fs)); seen += [f["id"] for f in fs]
        k += len(fs) if how == "rows received" else 7
        if not d.get("exceededTransferLimit"): break
    print(" ", how, sizes, "missing", len(set(ids) - set(seen)), "repeats", len(seen) - len(set(seen)))
print("== ids first, then batches of ids (what the app does)")
for name, b, o, step in [("n-arizona", [-112.9, 34.4, -110.9, 35.9], .00005, 200), ("arizona", [-114.82, 31.33, -109.04, 37.0], .00005, 200),
                         ("e-missouri", [-91.9, 37.0, -89.9, 39.0], .00005, 200), ("s-germany 4x2.5 (over 2,000)", [7.6, 47.5, 11.6, 50.0], .0001, 200)]:
    q = box(b); t0 = time.time()
    n1 = js(SRC, {**q, "returnCountOnly": "true", "f": "json"})[0].get("count")
    ids = sorted(js(SRC, {**q, "returnIdsOnly": "true", "f": "json"})[0].get("objectIds") or [])
    got = set(); sent = plain = vv = 0; slow = 0; bad = 0; big = 0
    for i in range(0, len(ids), step):
        d, n, t, h = js(SRC, {"objectIds": ",".join(map(str, ids[i:i + step])), "outFields": "objectid,site_id,name_eng,name,desig_eng,iucn_cat,status_yr,mang_auth",
                              "outSR": 4326, "f": "geojson", "maxAllowableOffset": o, "geometryPrecision": 5})
        if "error" in d: bad += 1; print("  error", str(d["error"])[:200]); continue
        got |= {f["id"] for f in d["features"] if f.get("geometry")}
        sent += n; plain += len(json.dumps(d, separators=(",", ":"))); vv += verts(d); slow = max(slow, t)
        big = max([big] + [verts({"features": [f]}) for f in d["features"]])
        if i == 0: print("  flag on first batch", d.get("exceededTransferLimit"), "url", len(urllib.parse.urlencode({"objectIds": ",".join(map(str, ids[:step]))})))
    print(f"  {name}: count {n1}, ids {len(ids)}, with shape {len(got)}, batches {-(-len(ids)//step)}, failed {bad}, sent {sent/1e6:.2f} MB, plain {plain/1e6:.2f} MB, {vv} points, biggest site {big}, slowest {slow:.1f}s, whole {time.time()-t0:.0f}s incl 0.7s waits")
print("== view-sized requests: phone screen 390x844 pt")
import math
for place, lon, lat in (("sedona", -111.76, 34.87), ("st louis", -90.6, 38.6), ("black forest", 8.2, 48.0)):
    for z, o in ((8, .003), (10, .0007), (12, .0002), (14, .00005)):
        w = 390 * 360 / (512 * 2 ** z) * 1.5; hh = 844 * 360 / (512 * 2 ** z) * math.cos(math.radians(lat)) * 1.5
        d, n, t, h = js(SRC, {**box([lon - w / 2, lat - hh / 2, lon + w / 2, lat + hh / 2]), "outFields": "objectid,site_id,name_eng,name,desig_eng,iucn_cat", "outSR": 4326, "f": "geojson",
                              "maxAllowableOffset": o, "geometryPrecision": 5, "resultRecordCount": 2000})
        print(f"  {place} z{z}: {len(d.get('features', []))} sites, more {d.get('exceededTransferLimit')}, sent {n/1e3:.0f} kB, {verts(d)} points, {t:.1f}s")
