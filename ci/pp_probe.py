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


print("== service metadata")
s, n, t, h = js(BASE, {"f": "json"})
for k in ("currentVersion", "capabilities", "maxRecordCount", "copyrightText", "hasStaticData", "documentInfo", "error"):
    if k in s: print(k, "=", json.dumps(s[k])[:900])
print("headers", {k: v for k, v in h.items() if k.lower() in ("last-modified", "etag", "cache-control", "date", "access-control-allow-origin")})
for L in (0, 1, 2):
    d, n, t, h = js(f"{BASE}/{L}", {"f": "json"})
    print("layer", L, d.get("name"), "editingInfo", d.get("editingInfo"), "maxRecordCount", d.get("maxRecordCount"),
          "lastEdit", d.get("hasLastEditTime"), "fields", [f["name"] for f in d.get("fields", [])][:40] if L == 2 else "")
    if L == 1:
        print("advanced", json.dumps(d.get("advancedQueryCapabilities"))[:1500])
        print("description", json.dumps(d.get("description"))[:3000])
for u in ("/info/iteminfo", "/info/itemInfo", "/1/info/metadata"):
    b, n, t, h = get(BASE + u, {"f": "json"}, 1)
    txt = b.decode("utf8", "replace")
    print(u, n, "bytes")
    if u != "/1/info/metadata":
        print(txt[:3000])
    else:
        for m in re.findall(r"<(ModDate|SyncDate|CreaDate|pubDate|reviseDate|useLimit|resEd|date)>([^<]{0,900})<", txt): print("  ", m)
for L in (0, 1):
    d, n, t, h = js(f"{BASE}/{L}/query", {"where": "1=1", "returnCountOnly": "true", "f": "json"})
    print("total layer", L, d.get("count"), d.get("error"), f"{t:.1f}s")
d, n, t, h = js(f"{BASE}/1/query", {"where": "1=1", "f": "json", "outStatistics": json.dumps([
    {"statisticType": "max", "onStatisticField": "objectid", "outStatisticFieldName": "m"},
    {"statisticType": "max", "onStatisticField": "site_id", "outStatisticFieldName": "s"},
    {"statisticType": "max", "onStatisticField": "status_yr", "outStatisticFieldName": "y"}])})
print("max objectid/site_id/status_yr", [f["attributes"] for f in d.get("features", [])], f"{t:.1f}s")

print("== release pages")
for u in ("https://www.protectedplanet.net/en/thematic-areas/wdpa", "https://www.protectedplanet.net/en/thematic-areas/wdpca", "https://www.protectedplanet.net/en",
          "https://www.protectedplanet.net/en/resources/wdpca-latest", "https://api.protectedplanet.net/", "https://api.protectedplanet.net/documentation"):
    b, n, t, h = get(u, None, 1)
    txt = re.sub(r"<[^>]+>", " ", b.decode("utf8", "replace"))
    dates = sorted(set(re.findall(r"(?:January|February|March|April|May|June|July|August|September|October|November|December) 202[5-7]", txt)))
    files = sorted(set(re.findall(r"WDP?C?A_[A-Z][a-z]{2}20\d\d[A-Za-z_-]{0,20}", b.decode("utf8", "replace"))))[:5]
    print(u, n, "bytes", dates[:12], files, [x.strip()[:160] for x in re.findall(r"[^.]{0,80}(?:release|updated|Last update)[^.]{0,80}", txt)][:4])

print("== region queries")
R = {"sedona .35x.25": [-111.95, 34.75, -111.60, 35.00], "n-arizona 2x1.5": [-112.9, 34.4, -110.9, 35.9],
     "arizona state": [-114.82, 31.33, -109.04, 37.0], "e-missouri 2x2": [-91.9, 37.0, -89.9, 39.0], "sw-germany 1.5x1 (dense)": [7.8, 47.8, 9.3, 48.8]}
off = {"z7 0.005": .005, "z10 0.0007": .0007, "z13 0.0001": .0001, "z15 0.00002": .00002}
for name, b in R.items():
    q = box(b)
    print("--", name)
    for L in (0, 1):
        d, n, t, h = js(f"{BASE}/{L}/query", {**q, "returnCountOnly": "true", "f": "json"})
        print("  count layer", L, d.get("count"), d.get("error"), f"{t:.1f}s")
    total = d.get("count") or 0
    ids, n, t, h = js(f"{BASE}/1/query", {**q, "returnIdsOnly": "true", "f": "json"})
    print("  ids", len(ids.get("objectIds") or []), f"{n/1e3:.1f} kB {t:.1f}s")
    for on, o in off.items():
        if total > 1500 and o < .0001: continue
        got = {}; size = plain = 0; tt = 0; pages = 0; vv = 0; step = 500; k = 0; gz = 0
        while True:
            d, n, t, h = js(f"{BASE}/1/query", {**q, "outFields": FIELDS, "outSR": 4326, "f": "geojson", "maxAllowableOffset": o,
                            "geometryPrecision": 5, "orderByFields": "objectid", "resultOffset": k, "resultRecordCount": step})
            if "error" in d: print("   error", json.dumps(d["error"])[:300]); break
            fs = d.get("features", [])
            pages += 1; size += n; tt += t; vv += verts(d); plain += len(json.dumps(d))
            gz += len(gzip.compress(json.dumps(d, separators=(",", ":")).encode()))
            for f in fs: got[f.get("id") or f["properties"].get("objectid")] = f
            more = d.get("exceededTransferLimit") or (d.get("properties") or {}).get("exceededTransferLimit")
            if not fs or not more or pages > 20: break
            k += len(fs)
        nog = sum(1 for f in got.values() if not f.get("geometry"))
        print(f"  geojson {on}: {len(got)}/{total} sites, {pages} pages, sent {size/1e3:.0f} kB, plain {plain/1e3:.0f} kB, gz {gz/1e3:.0f} kB, {vv} points, no-geometry {nog}, {tt:.1f}s")
    for f in ("json", "pbf"):
        x, n, t, h = get(f"{BASE}/1/query", {**q, "outFields": FIELDS, "outSR": 4326 if f == "json" else 3857, "f": f, "maxAllowableOffset": .0001 if f == "json" else 11,
                         "geometryPrecision": 5 if f == "json" else 0, "orderByFields": "objectid", "resultRecordCount": 500,
                         **({"quantizationParameters": json.dumps({"mode": "view", "originPosition": "upperLeft", "tolerance": 11})} if f == "pbf" else {})})
        print(f"  {f} z13 first 500: sent {n/1e3:.0f} kB, plain {len(x)/1e3:.0f} kB, gz {len(gzip.compress(x))/1e3:.0f} kB, {t:.1f}s")
print("== paging check: page size 7 against ids, Sedona")
q = box(R["n-arizona 2x1.5"]); seen = []; k = 0
for i in range(6):
    d, n, t, h = js(f"{BASE}/1/query", {**q, "outFields": "objectid", "returnGeometry": "false", "f": "geojson", "orderByFields": "objectid", "resultOffset": k, "resultRecordCount": 7})
    fs = d.get("features", []); seen += [f.get("id") or f["properties"]["objectid"] for f in fs]; k += len(fs)
    print("  page", i, len(fs), "keys", [x for x in d if x != "features"], "more", d.get("exceededTransferLimit"), (d.get("properties") or {}).get("exceededTransferLimit"))
    if len(fs) < 7: break
print("  repeats", len(seen) - len(set(seen)))
