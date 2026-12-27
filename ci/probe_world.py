"""Checks the free services a worldwide Switchback would use, from GitHub (they're blocked where it's written).
Prints what each answers and how fast. Light use: a handful of requests per run, run by hand."""
import json, sys, time, urllib.parse, urllib.request

UA = "Switchback-hiking-app/0.7 (personal use; https://github.com/mreg361tennis-arch/Switchback)"


def get(url, data=None, timeout=90):
    req = urllib.request.Request(url, data=data, headers={"User-Agent": UA})
    t = time.time()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        body = r.read()
    return body, time.time() - t


if "usgslive" in sys.argv[1:]:
    # 0.7.5 F: the USGS trails layer asked live near a hike, as the phone would: speed, answers, what it adds
    import time as _t
    sys.stdout.reconfigure(line_buffering=True)
    url = "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer/37/query"
    spots = {"spurcross": (-111.952, 33.886), "sedona": (-111.808, 34.822), "pinnacle": (-111.835, 33.728), "sabino": (-110.81, 32.31),
             "flagstaff": (-111.69, 35.33), "castlewood": (-90.54, 38.55), "taumsauk": (-90.728, 37.573), "rockwoods": (-90.668, 38.567),
             "babler": (-90.69, 38.62), "grandcanyon": (-112.125, 36.06)}
    for name, (x, y) in spots.items():
        for rep in range(3):
            q = {"where": "1=1", "geometry": f"{x-0.02},{y-0.02},{x+0.02},{y+0.02}", "geometryType": "esriGeometryEnvelope", "inSR": "4326",
                 "spatialRel": "esriSpatialRelIntersects", "outFields": "name,trailtype,hikerpedestrian,motorcycle,ohvover50inches,sourceoriginator",
                 "outSR": "4326", "returnGeometry": "true", "f": "json"}
            t0 = _t.time()
            try:
                body, _ = get(url + "?" + urllib.parse.urlencode(q), timeout=30)
                d = json.loads(body); fs = d.get("features") or []
                print(f"USGS|{name}|{rep}|{_t.time()-t0:.2f}s|{'error ' + str(d['error'])[:80] if 'error' in d else len(fs)}")
                if name == "spurcross" and rep == 0:
                    for f in fs:
                        a = f.get("attributes") or {}; ps = (f.get("geometry") or {}).get("paths") or []
                        ends = [[round(c, 5) for c in pth[0]] + [round(c, 5) for c in pth[-1]] for pth in ps]
                        print("SPUR|" + json.dumps({"name": a.get("name"), "hiker": a.get("hikerpedestrian"), "org": a.get("sourceoriginator"), "ends": ends}))
            except Exception as e:
                print(f"USGS|{name}|{rep}|{_t.time()-t0:.2f}s|FAILED {str(e)[:80]}")
            _t.sleep(1)
    sys.exit(0)

if "mostarts2" in sys.argv[1:]:
    sys.stdout.reconfigure(line_buffering=True)
    base = "https://gis.dnr.mo.gov/server/rest/services/sphs_trails/SPHS_trails_public/MapServer"
    for name, bb in {"castlewood": "-90.64,38.50,-90.51,38.57", "taumsauk": "-90.76,37.55,-90.70,37.60"}.items():
        for lid in (2, 3):
            q = {"where": "1=1", "geometry": bb, "geometryType": "esriGeometryEnvelope", "inSR": "4326", "spatialRel": "esriSpatialRelIntersects",
                 "outFields": "*", "outSR": "4326", "returnGeometry": "true", "f": "json", "resultRecordCount": "200"}
            d = json.loads(get(base + f"/{lid}/query?" + urllib.parse.urlencode(q), timeout=60)[0])
            for f in d.get("features", []):
                a = f.get("attributes") or {}; g = f.get("geometry") or {}
                if lid == 2:
                    print("P2|" + json.dumps({"area": name, "trail": a.get("TRAIL_NAME"), "type": a.get("PNT_TYPE"), "desc": a.get("DESCRIPT"),
                                              "pt": [round(g.get("x", 0), 6), round(g.get("y", 0), 6)]}))
                else:
                    print("L3|" + json.dumps({"area": name, "trail": a.get("TRAIL_NAME"), "cls": a.get("TRAIL_CLASS"), "th": a.get("TH_NUM"),
                                              "paths": [[[round(x, 6), round(y, 6)] for x, y in pth] for pth in g.get("paths", [])]}))
    sys.exit(0)

if "mostarts" in sys.argv[1:]:
    # Missouri DNR's own trailheads and trail routes near six test hikes (public, not the lines our routes use)
    sys.stdout.reconfigure(line_buffering=True)
    base = "https://gis.dnr.mo.gov/server/rest/services/sphs_trails/SPHS_trails_public/MapServer"
    meta = json.loads(get(base + "?f=json", timeout=60)[0])
    print("LAYERS|" + json.dumps([(l.get("id"), l.get("name")) for l in meta.get("layers", [])]))
    spots = {"castlewood": "-90.58,38.53,-90.51,38.57", "taumsauk": "-90.76,37.55,-90.70,37.60", "alfoster": "-90.71,38.51,-90.60,38.56",
             "rockwoods": "-90.70,38.54,-90.63,38.59"}
    for name, bb in spots.items():
        for lid in [l.get("id") for l in meta.get("layers", [])]:
            q = {"where": "1=1", "geometry": bb, "geometryType": "esriGeometryEnvelope", "inSR": "4326", "spatialRel": "esriSpatialRelIntersects",
                 "outFields": "*", "outSR": "4326", "returnGeometry": "true", "f": "json", "resultRecordCount": "60"}
            try:
                d = json.loads(get(base + f"/{lid}/query?" + urllib.parse.urlencode(q), timeout=60)[0])
            except Exception as e:
                print(f"MO|{name}|{lid}|FAILED {str(e)[:80]}"); continue
            for f in d.get("features", [])[:60]:
                a = f.get("attributes") or {}; g = f.get("geometry") or {}
                pt = (g.get("x"), g.get("y")) if "x" in g else ((g.get("paths") or [[None]])[0][0] if g.get("paths") else None)
                nm = a.get("TRAIL_NAME") or a.get("NAME") or a.get("POI_NAME") or a.get("TH_NAME") or a.get("FEATURE_NAME") or a.get("PARK_NAME")
                print("MO|" + json.dumps({"area": name, "layer": lid, "name": nm, "park": a.get("PARK_NAME"), "type": a.get("POI_TYPE") or a.get("TYPE") or a.get("TRAIL_CLASS"),
                                          "len_mi": round((a.get("shape.STLength()") or 0) / 1609.344, 2) if a.get("shape.STLength()") else None, "pt": pt,
                                          "keys": [k for k in a if a[k] not in (None, "", " ")][:14]}))
    sys.exit(0)

if "npsapi" in sys.argv[1:]:
    # NPS developer API with the public DEMO_KEY (small limits): which named places it gives, with coordinates
    sys.stdout.reconfigure(line_buffering=True)
    for park in ("grca", "pefo", "sagu", "chir", "orpi", "moca", "wupa"):
        for ep in ("places", "parkinglots", "visitorcenters", "thingstodo"):
            u = f"https://developer.nps.gov/api/v1/{ep}?" + urllib.parse.urlencode({"parkCode": park, "limit": "500", "api_key": "DEMO_KEY"})
            try:
                d = json.loads(get(u, timeout=60)[0])
            except Exception as e:
                print(f"NPSAPI|{park}|{ep}|FAILED {str(e)[:120]}"); continue
            items = d.get("data") or []
            print(f"NPSAPI|{park}|{ep}|total={d.get('total')}|got={len(items)}")
            for it in items:
                lat, lon = it.get("latitude"), it.get("longitude")
                if not lat and isinstance(it.get("location"), dict): lat, lon = it["location"].get("latitude"), it["location"].get("longitude")
                if not lat and it.get("latLong"): lat = it["latLong"]
                tags = ",".join((it.get("tags") or [])[:6]) if isinstance(it.get("tags"), list) else ""
                print("NPSITEM|" + json.dumps({"park": park, "ep": ep, "title": it.get("title") or it.get("name"), "lat": lat, "lon": lon, "tags": tags}))
            time.sleep(1)
    sys.exit(0)

if "gain2" in sys.argv[1:]:
    # counts only: what a state layer adds beyond OSM ways, Forest Service and USGS trail lines, in sampled 0.1-degree tiles
    import math, random, re as _re
    sys.stdout.reconfigure(line_buffering=True)
    def J(url, data=None):
        for i in range(3):
            try: return json.loads(get(url, data=data, timeout=120)[0])
            except Exception as e: print(f"   FAILED {str(e)[:120]}"); time.sleep(8)
        return None
    def gd(a, b):
        k = math.cos(math.radians((a[1] + b[1]) / 2)); return math.hypot((a[0] - b[0]) * k, a[1] - b[1]) * 111320
    def find(q, must):
        r = J("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": q + ' type:"Feature Service"', "num": "15", "f": "json"}))
        for it in (r or {}).get("results", []):
            print("FOUND|" + json.dumps({k: it.get(k) for k in ("title", "owner", "url")}))
        for it in (r or {}).get("results", []):
            if it.get("url") and _re.search(must, (it.get("title") or "") + " " + (it.get("owner") or ""), _re.I):
                svc = J(it["url"] + "?f=json") or {}
                for L in svc.get("layers", []):
                    if "line" in (L.get("geometryType") or "").lower(): return it["url"] + "/" + str(L["id"])
        return None
    def ags(u, bb, where="1=1"):
        out, off = [], 0
        while True:
            r = J(u + "/query?" + urllib.parse.urlencode({"where": where, "geometry": bb, "geometryType": "esriGeometryEnvelope", "inSR": "4326",
                  "spatialRel": "esriSpatialRelIntersects", "outFields": "*", "outSR": "4326", "returnGeometry": "true", "maxAllowableOffset": "0.00005",
                  "resultOffset": str(off), "resultRecordCount": "1000", "f": "json"}))
            fs = (r or {}).get("features") or []
            out += [(f.get("attributes") or {}, (f.get("geometry") or {}).get("paths") or []) for f in fs]; off += len(fs)
            if len(fs) < 1000 and not (r or {}).get("exceededTransferLimit"): return out
            if off > 30000: return out
    USFS = "https://apps.fs.usda.gov/arcx/rest/services/EDW/EDW_TrailNFSPublish_01/MapServer/0"
    USGS = "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer/37"
    BAD = _re.compile(r"snowmobil|\bohv\b|\borv\b|\batv\b|motor|jeep|4x4|water trail|canoe|kayak|paddl|enduro|equestrian only|bike only|ski", _re.I)
    which = [a for a in sys.argv[1:] if a.startswith("st=")]
    which = which[0][3:].split(",") if which else ["UT", "CT", "SD"]
    STATES = [x for x in [
              ("UT", "https://services1.arcgis.com/99lidPhWCzftIe9K/arcgis/rest/services/TrailsAndPathways/FeatureServer/0", None, "-114.1,37,-109,42"),
              ("CT", 'Connecticut DEEP trails', r"deep|ctdeep|connecticut", "-73.75,40.95,-71.78,42.06"),
              ("SD", "https://ert.gfp.sd.gov/arcgis/rest/services/SD_Public/RecreationalTrails/MapServer/0", None, "-104.1,42.4,-96.4,46"),
              ("ND", "https://services3.arcgis.com/G9FKQ0xH9VagrUos/arcgis/rest/services/North_Dakota_Statewide_Trails/FeatureServer/0", None, "-104.1,45.9,-96.5,49")] if x[0] in which]
    random.seed(int(next((a[5:] for a in sys.argv if a.startswith('seed=')), '7')))
    for st, q, must, bb in STATES:
        u = q if q.startswith("http") else find(q, must)
        print(f"STATE|{st}|layer={u}")
        if not u: continue
        meta = J(u + "?f=json") or {}
        print(f"META|{st}|{meta.get('name')}|copyright={(meta.get('copyrightText') or '')[:200]}|fields={[f['name'] for f in meta.get('fields') or []]}")
        feats = ags(u, bb)
        hk = [f for f in (meta.get("fields") or []) if _re.search(r"hik|ped|foot|walk", f["name"], _re.I)]
        keep = []
        for a, paths in feats:
            name = next((str(a[k]) for k in a if _re.search(r"name", k, _re.I) and a[k]), "")
            if BAD.search(name): continue
            if hk:
                v = str(a.get(hk[0]["name"])).lower()
                if v in ("n", "no", "0", "false"): continue
            if str(a.get("MotorizedAllowed") or a.get("Motorized") or "").lower() in ("y", "yes", "1", "true"): continue
            if _re.search(r"\broad\b|^tc\d|proposed|proposal", name, _re.I): continue
            keep.append((name, paths))
        print(f"FEATS|{st}|all={len(feats)}|hiking={len(keep)}|filter field={hk[0]['name'] if hk else None}")
        tiles = {}
        for name, paths in keep:
            for pth in paths:
                for a, b in zip(pth, pth[1:]):
                    t = (math.floor(a[0] * 10), math.floor(a[1] * 10)); tiles.setdefault(t, []).append((name, a, b))
        pick = random.sample(sorted(tiles), min(int(next((a[6:] for a in sys.argv if a.startswith('tiles=')), '12')), len(tiles)))
        T = N = 0; newnames = {}; newm = {}
        for t in pick:
            tb = f"{t[0]/10},{t[1]/10},{(t[0]+1)/10},{(t[1]+1)/10}"
            time.sleep(3); ov = J(random.choice(["https://overpass-api.de/api/interpreter", "https://overpass.private.coffee/api/interpreter"]), data=urllib.parse.urlencode({"data": f'[out:json][timeout:90];way["highway"]({t[1]/10},{t[0]/10},{(t[1]+1)/10},{(t[0]+1)/10});out tags geom;'}).encode())
            if ov is None: print(f"TILE|{st}|{tb}|overpass failed"); continue
            G = {}; names = set()
            def add(pts):
                for a, b in zip(pts, pts[1:]):
                    n = max(1, int(gd(a, b) / 20))
                    for i in range(n + 1):
                        p = (a[0] + (b[0] - a[0]) * i / n, a[1] + (b[1] - a[1]) * i / n); G.setdefault((round(p[0] * 1000), round(p[1] * 1000)), []).append(p)
            for w in ov.get("elements", []):
                add([(g["lon"], g["lat"]) for g in w.get("geometry", [])])
                for k in ("name", "alt_name", "official_name"):
                    if w.get("tags", {}).get(k): names.add(w["tags"][k].lower())
            for src in (USFS, USGS):
                for a, paths in ags(src, tb):
                    for pth in paths: add(pth)
                    for k in a:
                        if _re.search(r"name", k, _re.I) and a[k]: names.add(str(a[k]).lower())
            def near(p):
                x, y = round(p[0] * 1000), round(p[1] * 1000)
                return any(gd(p, q) <= 30 for i in (-1, 0, 1) for j in (-1, 0, 1) for q in G.get((x + i, y + j), []))
            tt = tn = 0
            for name, a, b in tiles[t]:
                L = gd(a, b); tt += L; m = ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)
                if not (near(a) or near(m) or near(b)):
                    tn += L; newm[name] = newm.get(name, 0) + L
                core = {w for w in _re.findall(r"[a-z0-9]+", name.lower()) if w not in ("trail", "trails", "loop", "the", "of")}
                if core and not any(core <= set(_re.findall(r"[a-z0-9]+", o)) for o in names): newnames[name] = tb
            T += tt; N += tn
            print(f"TILE|{st}|{tb}|state {tt/1609:.1f} mi|new {tn/1609:.1f} mi")
        print(f"GAIN|{st}|tiles {len(pick)} of {len(tiles)}|state {T/1609:.0f} mi|new beyond OSM+USFS+USGS {N/1609:.0f} mi ({100*N/max(T,1):.0f}%)")
        print(f"NEWLINES|{st}|" + json.dumps(sorted(((k, round(v / 1609, 1)) for k, v in newm.items()), key=lambda x: -x[1])[:25]))
        print(f"NEWNAMES|{st}|{len(newnames)}|" + json.dumps(sorted(newnames)[:40]))
    # the two states left from the first run
    print("ND|" + json.dumps((J("https://services3.arcgis.com/G9FKQ0xH9VagrUos/arcgis/rest/services/North_Dakota_Statewide_Trails/FeatureServer?f=json") or {}).get("layers")))
    print("KS|" + json.dumps((J("https://kanplan.ksdot.gov/arcgis_web_adaptor/rest/services/Bike/Rail_Trails_of_Kansas/MapServer/layers?f=json") or {}).get("layers", [{}])[:5])[:800])
    sys.exit(0)

if "stategain" in sys.argv[1:]:
    # state trail layers (public-list states only are dumped; others only counted) and USGS layer 37, by map area
    import base64, gzip
    sys.stdout.reconfigure(line_buffering=True)
    SRC = [
        ("MO-routes", "https://gis.dnr.mo.gov/server/rest/services/sphs_trails/SPHS_trails_public/MapServer/3", "-92,36,-89.5,39.2", True),
        ("MO-long", "https://gis.dnr.mo.gov/server/rest/services/sphs_trails/SPHS_trails_public/MapServer/7", "-92,36,-89.5,39.2", True),
        ("MO-nondnr", "https://gis.dnr.mo.gov/server/rest/services/sphs_trails/SPHS_trails_public/MapServer/8", "-92,36,-89.5,39.2", True),
        ("USGS-MO", "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer/37", "-92,36,-89.5,39.2", True),
        ("SD", "https://ert.gfp.sd.gov/arcgis/rest/services/SD_Public/RecreationalTrails/MapServer/0", "-104.1,42.4,-96.4,46", False),
        ("KS-rail", "https://kanplan.ksdot.gov/arcgis_web_adaptor/rest/services/Bike/Rail_Trails_of_Kansas/MapServer/0", "-102.1,36.9,-94.5,40.1", False),
    ]
    def J(url, tries=2):
        for i in range(tries):
            try:
                return json.loads(get(url, timeout=60)[0])
            except Exception as e:
                print(f"   try {i+1} FAILED {str(e)[:150]}"); time.sleep(5)
        return None
    for name, u, bb, dump in SRC:
        meta = J(u + "?f=json")
        if not meta: print(f"SRC|{name}|UNREACHABLE"); continue
        print(f"SRC|{name}|{meta.get('name')}|copyright={meta.get('copyrightText')}|fields={[f['name'] for f in meta.get('fields') or []]}")
        common = {"where": "1=1", "geometry": bb, "geometryType": "esriGeometryEnvelope", "inSR": "4326", "spatialRel": "esriSpatialRelIntersects"}
        c = J(u + "/query?" + urllib.parse.urlencode({**common, "returnCountOnly": "true", "f": "json"}))
        print(f"COUNT|{name}|{c}")
        if not dump or not c or not c.get("count"): continue
        feats, off = [], 0
        while off < c["count"] and off < 20000:
            r = J(u + "/query?" + urllib.parse.urlencode({**common, "outFields": "*", "outSR": "4326", "returnGeometry": "true",
                                                       "maxAllowableOffset": "0.00005", "resultOffset": str(off), "resultRecordCount": "1000", "f": "json"}))
            if not r or not r.get("features"): break
            for f in r["features"]:
                paths = (f.get("geometry") or {}).get("paths") or []
                feats.append({"a": f.get("attributes"), "p": [[[round(x, 5), round(y, 5)] for x, y, *_ in pth] for pth in paths]})
            off += len(r["features"])
            if not r.get("exceededTransferLimit") and len(r["features"]) < 1000: break
        blob = base64.b64encode(gzip.compress(json.dumps(feats, separators=(",", ":")).encode())).decode()
        print(f"DUMP|{name}|{len(feats)}|{len(blob)}")
        for i in range(0, len(blob), 60000): print(f"B64|{name}|{i // 60000}|{blob[i:i + 60000]}")
    # North Dakota's finished inventory on ArcGIS Online, if it is published
    for q in ('"North Dakota" trails owner:NDGISHub', 'title:"North Dakota" trails inventory', 'North Dakota statewide trails'):
        r = J("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": q, "num": "8", "f": "json"}))
        for it in (r or {}).get("results", []):
            print("ND|" + json.dumps({k: it.get(k) for k in ("title", "owner", "type", "url", "licenseInfo", "modified")})[:500])
    sys.exit(0)

if "land" in sys.argv[1:]:
    # how PAD-US 4.0 (AZ) and Census TIGER 2024 American Indian areas code a few test points
    import os, subprocess, zipfile
    from collections import Counter
    subprocess.run([sys.executable, "-m", "pip", "install", "-q", "pyogrio", "shapely", "pyproj"], check=True)
    import importlib, site
    site.addsitedir(site.getusersitepackages()); importlib.invalidate_caches()
    import pyogrio, shapely
    from pyproj import Transformer
    PTS = {"Mount Baldy summit": (-109.562619, 33.905954), "West Baldy #94 line end": (-109.5593, 33.9111),
           "West Baldy #94 trailhead": (-109.501233, 33.964857)}
    os.makedirs("/tmp/land", exist_ok=True)
    def dl(url, path):
        if not os.path.exists(path):
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=900) as r, open(path, "wb") as f:
                while True:
                    b = r.read(1 << 20)
                    if not b: break
                    f.write(b)
        print("downloaded", path, os.path.getsize(path))
    pz = "/tmp/land/padus_az.zip"
    dl("https://www.sciencebase.gov/catalog/file/get/652d4f80d34e44db0e2ee45c?f=__disk__f4%2Fa1%2Ff9%2Ff4a1f9e14f183182a9798fee2e27171124813834", pz)
    with zipfile.ZipFile(pz) as z:
        gdb = next(n.split(".gdb/")[0] + ".gdb" for n in z.namelist() if ".gdb/" in n)
    src = f"/vsizip/{pz}/{gdb}"
    layers = [l[0] for l in pyogrio.list_layers(src)]
    print("PADUS layers:", layers)
    for layer in layers:
        try:
            info = pyogrio.read_info(src, layer=layer)
        except Exception as e:
            print("  ", layer, "no info", e); continue
        if not info.get("crs"): continue
        fields = list(info["fields"])
        to_l = Transformer.from_crs("EPSG:4326", info["crs"], always_xy=True)
        for label, (x, y) in PTS.items():
            X, Y = to_l.transform(x, y)
            meta, _, geoms, cols = pyogrio.raw.read(src, layer=layer, bbox=(X - 1, Y - 1, X + 1, Y + 1))
            names = list(meta["fields"])
            for i, wkb in enumerate(geoms):
                if wkb is None or not shapely.from_wkb(wkb).contains(shapely.Point(X, Y)): continue
                row = {n: str(cols[j][i]) for j, n in enumerate(names) if n in ("Mang_Type", "d_Mang_Typ", "Mang_Name", "d_Mang_Nam", "Des_Tp", "d_Des_Tp", "Unit_Nm", "Pub_Access", "d_Pub_Acce", "Loc_Ds", "Own_Type", "d_Own_Type", "Own_Name", "d_Own_Name", "GAP_Sts", "Access_Src", "Comments")}
                print(f"PT|{layer}|{label}|{row}")
        if "Pub_Access" in fields and "Mang_Type" in fields:
            meta, _, _, cols = pyogrio.raw.read(src, layer=layer, columns=["Mang_Type", "Pub_Access", "Unit_Nm"], read_geometry=False)
            c = Counter(zip(cols[0], cols[1]))
            print(f"ACCESS|{layer}|by (Mang_Type, Pub_Access):", sorted(c.items(), key=lambda kv: -kv[1])[:40])
            print(f"TRIB|{layer}|", sorted({(u, a) for t, a, u in zip(cols[0], cols[1], cols[2]) if t == "TRIB"})[:60])
    tz = "/tmp/land/aiannh.zip"
    try:
        dl("https://www2.census.gov/geo/tiger/TIGER2024/AIANNH/tl_2024_us_aiannh.zip", tz)
        meta, _, geoms, cols = pyogrio.raw.read(f"/vsizip/{tz}", bbox=(-109.7, 33.8, -109.4, 34.0))
        names = list(meta["fields"])
        print("AIANNH fields:", names)
        for i, wkb in enumerate(geoms):
            g = shapely.from_wkb(wkb)
            row = {n: str(cols[j][i]) for j, n in enumerate(names)}
            print("AIANNH|", row.get("NAMELSAD"), {lab: g.contains(shapely.Point(*pt)) for lab, pt in PTS.items()})
    except Exception as e:
        print("AIANNH FAILED", e)
    sys.exit(0)

if "npspoi" in sys.argv[1:]:
    # NPS points of interest, two services; Grand Canyon and Chiricahua by map area only
    BASE = "https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/"
    SVC = {"geo": BASE + "NPS_Public_POIs_Geographic/FeatureServer/0", "pois": BASE + "NPS_Public_POIs/FeatureServer/0"}
    AREAS = {"GRCA": "-112.35,35.95,-111.85,36.3", "CHIR": "-109.45,31.8,-109.2,32.05"}
    sys.stdout.reconfigure(line_buffering=True)
    def tryget(url, tries=2):
        for i in range(tries):
            try:
                b, t = get(url, timeout=40)
                return b, t
            except Exception as e:
                print(f"   try {i+1} FAILED {str(e)[:160]} <- {url[:140]}")
                time.sleep(5)
        return None, 0
    for key in ("NPS Public POIs", "NPS_Public_POIs_Geographic"):
        b, _ = tryget("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": f'"{key}" owner:NPS*', "num": "8", "f": "json"}), 2)
        for r in (json.loads(b).get("results", []) if b else []):
            print("ITEM|" + json.dumps({k: r.get(k) for k in ("id", "title", "owner", "type", "url", "licenseInfo", "accessInformation", "snippet", "modified")}))
    for name, u in SVC.items():
        print(f"== {name} {u}")
        for root in (u.rsplit("/", 1)[0] + "?f=json", u + "?f=json"):
            b, t = tryget(root)
            if not b: print("   UNREACHABLE", root); continue
            d = json.loads(b)
            print(f"META|{name}|{root[-30:]}|{t:.1f}s|" + json.dumps({k: d.get(k) for k in ("name", "serviceDescription", "description", "copyrightText", "maxRecordCount", "capabilities", "supportedQueryFormats", "error")}))
            if "fields" in d: print(f"FIELDS|{name}|" + ",".join(f["name"] for f in d["fields"]))
        for area, bb in AREAS.items():
            common = {"where": "1=1", "geometry": bb, "geometryType": "esriGeometryEnvelope", "inSR": "4326", "spatialRel": "esriSpatialRelIntersects"}
            b, _ = tryget(u + "/query?" + urllib.parse.urlencode({**common, "returnCountOnly": "true", "f": "json"}))
            print(f"COUNT|{name}|{area}|" + (b.decode()[:200] if b else "FAILED"))
            b, t = tryget(u + "/query?" + urllib.parse.urlencode({**common, "outFields": "*", "outSR": "4326", "resultRecordCount": "2000", "f": "geojson"}))
            if not b: print(f"GEOJSON|{name}|{area}|FAILED"); continue
            try:
                g = json.loads(b)
            except Exception as e:
                print(f"GEOJSON|{name}|{area}|not json {b[:200]!r}"); continue
            fs = g.get("features") or []
            print(f"GEOJSON|{name}|{area}|{t:.1f}s|type={g.get('type')}|{len(fs)} features|exceeded={g.get('exceededTransferLimit') or g.get('properties')}")
            for f in fs:
                c = (f.get("geometry") or {}).get("coordinates")
                print(f"POI|{name}|{area}|" + json.dumps({"c": c, "p": f.get("properties")}, separators=(",", ":")))
            time.sleep(1)
    sys.exit(0)

if "ntd" in sys.argv[1:]:
    u = "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer/37"
    d = json.loads(get(u + "?f=json")[0])
    print("== layer 37 description:", " ".join(str(d.get("description", "")).split())[:1500])
    print("   copyright:", d.get("copyrightText"))
    for q in ('"National Transportation Dataset" owner:USGS_The_National_Map', 'title:"USGS National Transportation Dataset"'):
        try:
            b, _ = get("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": q, "num": "6", "f": "json"}))
            for r in json.loads(b).get("results", []):
                print("   item:", r.get("title"), "|", r.get("owner"), "|", r.get("type"), "| licence:", " ".join(str(r.get("licenseInfo") or "").split())[:600],
                      "| access:", " ".join(str(r.get("accessInformation") or "").split())[:200])
        except Exception as e:
            print("search FAILED", e)
    for url in ("https://www.usgs.gov/faqs/are-usgs-reportspublications-copyrighted",
                "https://www.usgs.gov/information-policies-and-instructions/copyrights-and-credits"):
        try:
            b, _ = get(url)
            import re as _re
            t = _re.sub(r"<[^>]+>", " ", b.decode("utf-8", "replace"))
            hits = [m.group(0) for m in _re.finditer(r".{0,300}(public domain|National Map).{0,300}", t, _re.I | _re.S)][:4]
            print("== " + url); [print("   ...", " ".join(h.split())[:600]) for h in hits]
        except Exception as e:
            print(url, "FAILED", e)
    # what the layer holds by source, in the Grand Canyon and near Phoenix's mountain parks
    for label, bb in (("Grand Canyon", "-112.25,35.95,-111.85,36.25"), ("Phoenix", "-112.15,33.4,-111.85,33.65"),
                      ("Chiricahua", "-109.45,31.9,-109.25,32.05"), ("Tucson", "-110.95,32.25,-110.7,32.4")):
        q = urllib.parse.urlencode({"where": "1=1", "geometry": bb, "geometryType": "esriGeometryEnvelope", "inSR": "4326",
                                    "outFields": "name,namealternate,sourceoriginator,hikerpedestrian,trailtype", "returnGeometry": "false",
                                    "resultRecordCount": "2000", "f": "json"})
        try:
            fs = [f["attributes"] for f in json.loads(get(u + "/query?" + q)[0]).get("features", [])]
            from collections import Counter as _C
            print(f"== {label}: {len(fs)} pieces; by source {_C(f['sourceoriginator'] for f in fs).most_common(6)}")
            print("   names:", sorted({f["name"] for f in fs if f["name"]})[:80])
        except Exception as e:
            print(label, "FAILED", e)
        time.sleep(1)
    sys.exit(0)

if "sources2" in sys.argv[1:]:
    def J(url):
        return json.loads(get(url)[0])
    GC = "-112.25,35.95,-111.85,36.25"; AZ = "-114.9,31.3,-109.0,37.0"; MO = "-92.0,36.0,-90.0,39.0"
    def cnt(url, bbox, where="1=1"):
        q = urllib.parse.urlencode({"where": where, "geometry": bbox, "geometryType": "esriGeometryEnvelope", "inSR": "4326",
                                    "returnCountOnly": "true", "f": "json"})
        try:
            return J(url + "/query?" + q).get("count")
        except Exception as e:
            return f"FAILED {e}"
    def samp(url, bbox, fields, n=12, where="1=1"):
        q = urllib.parse.urlencode({"where": where, "geometry": bbox, "geometryType": "esriGeometryEnvelope", "inSR": "4326",
                                    "outFields": fields, "returnGeometry": "false", "resultRecordCount": str(n), "f": "json"})
        try:
            return [f["attributes"] for f in J(url + "/query?" + q).get("features", [])]
        except Exception as e:
            return f"FAILED {e}"
    # USGS The National Map transportation: its trails layer (National Digital Trails)
    base = "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer"
    try:
        d = J(base + "?f=json")
        print("== USGS transportation layers:", [(l["id"], l["name"]) for l in d.get("layers", [])])
        for l in d.get("layers", []):
            if "trail" in l["name"].lower():
                u = f"{base}/{l['id']}"
                li = J(u + "?f=json")
                print("   layer", l["id"], l["name"], "fields:", [f["name"] for f in li.get("fields", [])][:40])
                print("   count Grand Canyon:", cnt(u, GC), " AZ:", cnt(u, AZ), " MO:", cnt(u, MO))
                print("   sample:", json.dumps(samp(u, GC, "*", 6))[:1500])
                time.sleep(1)
    except Exception as e:
        print("USGS transportation FAILED", e)
    # BLM GTLF
    base = "https://gis.blm.gov/arcgis/rest/services/transportation/BLM_Natl_GTLF_Public_Display/MapServer"
    try:
        d = J(base + "?f=json")
        print("== BLM GTLF layers:", [(l["id"], l["name"]) for l in d.get("layers", [])])
        for l in d.get("layers", [])[:6]:
            u = f"{base}/{l['id']}"
            li = J(u + "?f=json")
            if li.get("type") != "Feature Layer":
                continue
            print("   layer", l["id"], l["name"], "fields:", [f["name"] for f in li.get("fields", [])][:40])
            print("   count AZ:", cnt(u, AZ), " MO:", cnt(u, MO))
            print("   sample AZ:", json.dumps(samp(u, "-112.5,33.2,-111.5,34.0", "*", 4))[:1200])
            time.sleep(1)
    except Exception as e:
        print("BLM FAILED", e)
    # NPS points of interest elsewhere than mapservices.nps.gov
    for q in ('"NPS Public - POIs" OR "NPS_Public_POIs"', 'title:"Points of Interest" owner:nps'):
        try:
            b, _ = get("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": q, "num": "8", "f": "json"}))
            for r in json.loads(b).get("results", []):
                print("   NPS POI item:", r.get("title"), "|", r.get("owner"), "|", r.get("type"), "|", r.get("url"), "|",
                      " ".join(str(r.get("licenseInfo") or "").split())[:240])
        except Exception as e:
            print("NPS search FAILED", e)
    # Arizona State Parks trails: licence text in full
    try:
        b, _ = get("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": 'owner:gsexauer_azstateparks', "num": "10", "f": "json"}))
        for r in json.loads(b).get("results", []):
            if "Trail" in (r.get("title") or ""):
                print("   AZSP:", r.get("title"), "|", r.get("url"), "| licence:", " ".join(str(r.get("licenseInfo") or "").split())[:700],
                      "| access:", " ".join(str(r.get("accessInformation") or "").split())[:200])
    except Exception as e:
        print("AZSP FAILED", e)
    # Missouri DNR state park trails
    for q in ('Missouri State Parks trails owner:MoDNR', 'Missouri Department of Natural Resources state park trails'):
        try:
            b, _ = get("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": q + ' type:"Feature Service"', "num": "6", "f": "json"}))
            for r in json.loads(b).get("results", []):
                print("   MO:", r.get("title"), "|", r.get("owner"), "|", r.get("url"), "| licence:", " ".join(str(r.get("licenseInfo") or "").split())[:400],
                      "| access:", " ".join(str(r.get("accessInformation") or "").split())[:120])
        except Exception as e:
            print("MO FAILED", e)
        time.sleep(1)
    sys.exit(0)

if "sources" in sys.argv[1:]:
    def j(label, url, keys=("name", "copyrightText", "description", "serviceDescription", "count", "maxRecordCount", "type", "layers")):
        try:
            b, t = get(url)
            d = json.loads(b)
            out = {k: (" ".join(str(d[k]).split())[:400] if not isinstance(d[k], list) else [x.get("name") for x in d[k]][:25])
                   for k in keys if k in d}
            print(f"== {label} ({t:.1f} s):", json.dumps(out)[:1600])
            return d
        except Exception as e:
            print(f"== {label}: FAILED {e}")
        time.sleep(1)
    def count(label, url, bbox):
        q = urllib.parse.urlencode({"where": "1=1", "geometry": bbox, "geometryType": "esriGeometryEnvelope", "inSR": "4326",
                                    "returnCountOnly": "true", "f": "json"})
        try:
            print(f"   count {label}:", json.loads(get(url + "/query?" + q)[0]))
        except Exception as e:
            print(f"   count {label}: FAILED {e}")
    def sample(label, url, bbox, fields="*", n=8):
        q = urllib.parse.urlencode({"where": "1=1", "geometry": bbox, "geometryType": "esriGeometryEnvelope", "inSR": "4326",
                                    "outFields": fields, "returnGeometry": "false", "resultRecordCount": str(n), "f": "json"})
        try:
            d = json.loads(get(url + "/query?" + q)[0])
            print(f"   sample {label}:", json.dumps([f["attributes"] for f in d.get("features", [])])[:1800])
        except Exception as e:
            print(f"   sample {label}: FAILED {e}")
    GC = "-112.2,36.0,-111.9,36.2"     # Grand Canyon South Rim
    AZ = "-114.9,31.3,-109.0,37.0"
    MO = "-92.0,36.0,-90.0,39.0"
    # NPS points of interest
    for u in ("https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/NPS_Public_POIs/FeatureServer",
              "https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/NPS_Public_POIs/FeatureServer/0"):
        j("NPS POIs " + u.rsplit("/", 1)[-1], u + "?f=json")
    nps0 = "https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/NPS_Public_POIs/FeatureServer/0"
    count("NPS POIs Grand Canyon", nps0, GC); count("NPS POIs AZ", nps0, AZ); count("NPS POIs MO", nps0, MO)
    sample("NPS POIs Grand Canyon", nps0, GC, n=25)
    j("NPS Public Trails layer (is it back?)", "https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/NPS_Public_Trails/FeatureServer/0?f=json")
    # USGS National Digital Trails
    for u in ("https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer?f=json",
              "https://cartowfs.nationalmap.gov/arcgis/rest/services/transportation/MapServer?f=json"):
        j("USGS transportation", u)
    try:
        b, _ = get("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": '"National Digital Trails" owner:USGS_The_National_Map OR title:"National Digital Trails"', "num": "8", "f": "json"}))
        for r in json.loads(b).get("results", []):
            print("   item:", r.get("title"), "|", r.get("owner"), "|", r.get("type"), "|", r.get("url"), "|", " ".join(str(r.get("licenseInfo") or "").split())[:200])
    except Exception as e:
        print("NTD search FAILED", e)
    # BLM GTLF
    for u in ("https://gis.blm.gov/arcgis/rest/services/transportation/BLM_Natl_GTLF_Public_Display/MapServer?f=json",
              "https://gis.blm.gov/arcgis/rest/services/transportation/BLM_Natl_GTLF/MapServer?f=json"):
        j("BLM GTLF", u)
    # state parks
    for q in ('Arizona State Parks trails', 'Missouri State Parks trails'):
        try:
            b, _ = get("https://www.arcgis.com/sharing/rest/search?" + urllib.parse.urlencode({"q": q + ' type:"Feature Service"', "num": "6", "f": "json"}))
            for r in json.loads(b).get("results", []):
                print(f"   {q}:", r.get("title"), "|", r.get("owner"), "|", r.get("url"), "|", " ".join(str(r.get("licenseInfo") or "").split())[:200], "|", " ".join(str(r.get("accessInformation") or "").split())[:100])
        except Exception as e:
            print(q, "FAILED", e)
        time.sleep(1)
    sys.exit(0)

if "parks" in sys.argv[1:]:
    # licences and fields of the park, fee and website sources, a few light requests each
    def show(label, url, grep=None, n=1500, data=None):
        try:
            b, t = get(url, data=data)
            txt = b.decode("utf-8", "replace")
            if grep:
                import re as _re
                hits = [m.group(0) for m in _re.finditer(r".{0,200}(" + grep + r").{0,300}", txt, _re.I | _re.S)][:4]
                print(f"== {label}: {len(b)} bytes in {t:.1f} s")
                for h in hits:
                    print("   ...", " ".join(h.split())[:600])
            else:
                print(f"== {label}: {len(b)} bytes in {t:.1f} s\n", txt[:n])
        except Exception as e:
            print(f"== {label}: FAILED {e}")
        time.sleep(2)
    if "padus" in sys.argv[1:]:
        base = "https://www.sciencebase.gov/catalog/item"
        for iid in ("65294599d34e44db0e2ed7cf",):
            try:
                j = json.loads(get(f"{base}/{iid}?format=json")[0])
                print("== PAD-US 4 item:", j.get("title"), "| rights:", " ".join(str(j.get("rights", "")).split())[:300])
                for f in j.get("files", []):
                    print("   file", f.get("name"), f.get("size"), f.get("url"))
                for w in j.get("webLinks", []):
                    print("   link", w.get("title"), w.get("uri"))
                kids = json.loads(get(f"https://www.sciencebase.gov/catalog/items?parentId={iid}&format=json&max=40&fields=title,id")[0])
                for k in kids.get("items", []):
                    print("   child", k["id"], k["title"])
                    if "State" in k["title"] or "Arizona" in k["title"]:
                        kj = json.loads(get(f"{base}/{k['id']}?format=json")[0])
                        for f in kj.get("files", [])[:60]:
                            if any(x in f.get("name", "") for x in ("_AZ", "_MO", "AZ_", "MO_", ".xml")):
                                print("      file", f.get("name"), f.get("size"), f.get("url"))
                        for w in kj.get("webLinks", [])[:10]:
                            print("      link", w.get("title"), w.get("uri"))
                    time.sleep(1)
                xmls = [f.get("url") for f in j.get("files", []) if str(f.get("name", "")).lower().endswith(".xml")][:1]
                for x in xmls:
                    show("PAD-US 4 metadata XML", x, grep="useconst|distliab", n=0)
            except Exception as e:
                print("PAD-US 4 FAILED", e)
        sys.exit(0)
    show("ScienceBase PAD-US search", "https://www.sciencebase.gov/catalog/items?q=PAD-US%20Protected%20Areas%20Database&format=json&max=6&fields=title,id,link", n=2500)
    try:
        b, _ = get("https://www.sciencebase.gov/catalog/items?q=PAD-US%20Protected%20Areas%20Database&format=json&max=6&fields=title,id")
        items = [i for i in json.loads(b)["items"] if "PAD-US" in i["title"]]
        for it in items[:2]:
            show("PAD-US item " + it["title"], f"https://www.sciencebase.gov/catalog/item/{it['id']}?format=json",
                 grep="constraint|licen|public domain|rights|citation", n=0)
            b2, _ = get(f"https://www.sciencebase.gov/catalog/item/{it['id']}?format=json")
            j = json.loads(b2)
            xmls = [f.get("url") for f in j.get("files", []) if str(f.get("name", "")).lower().endswith(".xml")][:1]
            for x in xmls:
                show("PAD-US metadata XML", x, grep="useconst|accconst|distliab|public domain", n=0)
    except Exception as e:
        print("PAD-US items FAILED", e)
    fs = "https://apps.fs.usda.gov/arcx/rest/services/EDW/EDW_InfraRecreationSites_01/MapServer/0"
    show("USFS recreation sites layer", fs + "?f=json", grep="copyrightText|\"name\":\"(fee|pass|permit|season|site_name|url|rec_area)[a-z_]*\"", n=0)
    show("USFS recreation sites near Sedona", fs + "/query?" + urllib.parse.urlencode({
        "where": "1=1", "geometry": "-111.85,34.80,-111.70,34.95", "geometryType": "esriGeometryEnvelope", "inSR": "4326",
        "outFields": "*", "returnGeometry": "false", "resultRecordCount": "3", "f": "json"}), n=3000)
    show("RIDB without a key", "https://ridb.recreation.gov/api/v1/facilities?limit=1", n=600)
    show("RIDB docs", "https://ridb.recreation.gov/docs", grep="apikey|api key|sign up|register|terms", n=0)
    show("Wikidata licensing", "https://www.wikidata.org/wiki/Wikidata:Licensing", grep="CC0|Creative Commons", n=0)
    show("Wikidata: Coconino National Forest website", "https://www.wikidata.org/w/api.php?" + urllib.parse.urlencode({
        "action": "wbsearchentities", "search": "Coconino National Forest", "language": "en", "format": "json", "limit": "2"}), n=800)
    sys.exit(0)

ONLY_OVERPASS = "overpass" in sys.argv[1:]
if ONLY_OVERPASS:
    # the app's live lookup: a small named-trail query on each server, a pause between
    q = '[out:json][timeout:25];way["highway"~"^(path|footway|track)$"]["name"~"Brins|Soldier",i](around:15000,34.87,-111.76);out geom;'
    for srv in ("https://overpass-api.de/api/interpreter", "https://overpass.private.coffee/api/interpreter"):
        for i in range(2):
            try:
                b, t = get(srv, data=urllib.parse.urlencode({"data": q}).encode())
                el = json.loads(b)["elements"]
                print(f"{srv.split('/')[2]} try {i + 1}: {len(el)} ways in {t:.1f} s:", sorted({x['tags']['name'] for x in el}))
            except Exception as e:
                print(f"{srv.split('/')[2]} try {i + 1}: FAILED {e}")
            time.sleep(5)
    sys.exit(0)

print("== Photon name search")
for q, near in (("Dogwood Trail", (38.61, -90.68)), ("Dogwood Trail", None), ("Hörnli", (46.0, 7.75)),
                ("Babler", (38.61, -90.68)), ("Brins Mesa", (34.87, -111.76)), ("Sentiero", (46.0, 11.0))):
    p = {"q": q, "limit": 8}
    if near:
        p.update({"lat": near[0], "lon": near[1]})
    try:
        b, s = get("https://photon.komoot.io/api/?" + urllib.parse.urlencode(p))
        fs = json.loads(b)["features"]
        print(f"{q} near {near}: {len(fs)} in {s:.2f} s")
        for f in fs:
            pr = f["properties"]
            print("   ", pr.get("name"), "|", pr.get("osm_key"), pr.get("osm_value"), "|", pr.get("city") or pr.get("county"),
                  pr.get("state"), pr.get("country"), "| type", pr.get("type"))
    except Exception as e:
        print(q, "FAILED", e)

QUERY = """[out:json][timeout:60];
(
  way["highway"~"^(path|footway|track|bridleway|steps)$"]({b});
  relation["route"~"^(hiking|foot)$"]({b});
  node["highway"="trailhead"]({b});
  node["natural"~"^(peak|spring|saddle)$"]({b});
  node["tourism"="viewpoint"]({b});
  nwr["amenity"="parking"]({b});
);
out body geom qt;"""
print("\n== Overpass trails for one area")
areas = {"Babler State Park, Missouri": (38.59, -90.72, 38.64, -90.66),
         "Zermatt, Switzerland": (45.98, 7.70, 46.05, 7.80),
         "Lake District, England": (54.42, -3.20, 54.50, -3.05),
         "Sedona (reference)": (34.83, -111.83, 34.92, -111.73)}
servers = ["https://overpass.private.coffee/api/interpreter", "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
           "https://overpass-api.de/api/interpreter"]
for name, (s, w, n, e) in areas.items():
    q = QUERY.replace("{b}", f"{s},{w},{n},{e}")
    for srv in servers[:2]:
        try:
            b, t = get(srv, data=urllib.parse.urlencode({"data": q}).encode())
            el = json.loads(b)["elements"]
            ways = [x for x in el if x["type"] == "way" and x.get("tags", {}).get("highway")]
            named = [x for x in ways if x["tags"].get("name")]
            sac = sum(1 for x in ways if "sac_scale" in x["tags"])
            rels = [x for x in el if x["type"] == "relation"]
            print(f"{name} via {srv.split('/')[2]}: {len(b) / 1e6:.2f} MB in {t:.1f} s; {len(ways)} paths, {len(named)} named, "
                  f"{sac} with sac_scale, {len(rels)} hiking routes: {sorted({x['tags'].get('name', '?') for x in rels})[:6]}")
            print("    names:", sorted({x['tags']['name'] for x in named})[:15])
        except Exception as ex:
            print(f"{name} via {srv.split('/')[2]}: FAILED {ex}")
        time.sleep(2)

print("\n== AWS terrain tiles (elevation)")
for z, x, y in ((14, 4122, 6331), (12, 1062, 1446), (14, 8540, 5798)):
    try:
        b, t = get(f"https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png")
        print(f"z{z} {x}/{y}: {len(b) / 1e3:.0f} KB in {t:.2f} s")
    except Exception as e:
        print("terrain FAILED", e)
