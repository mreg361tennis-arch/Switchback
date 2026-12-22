"""Check the free web sources the app uses at runtime, from GitHub Actions (this repo's dev
session can't reach them). Prints coverage of Wikimedia Commons photos and Wikipedia articles near
our test trails, and the shape of TrailSplits and Open-Meteo answers. Few, sequential requests."""
import json, math, random, sys, time, urllib.parse, urllib.request

UA = "SwitchbackHikingApp/0.4 (personal hiking app; https://github.com/mreg361tennis-arch/Switchback)"
BUNDLE = "https://mreg361tennis-arch.github.io/Switchback/data/regions/sedona-flagstaff.json"


def get(url, timeout=30):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=timeout) as r:
        body = r.read()
        return json.loads(body), time.time() - t0, dict(r.headers)


def commons_near(lat, lon, radius=600):
    q = {"action": "query", "format": "json", "generator": "geosearch", "ggscoord": f"{lat}|{lon}",
         "ggsradius": radius, "ggsnamespace": 6, "ggslimit": 30, "prop": "imageinfo",
         "iiprop": "url|extmetadata", "iiurlwidth": 640,
         "iiextmetadatafilter": "Artist|LicenseShortName|ImageDescription"}
    d, dt, _ = get("https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode(q))
    return list((d.get("query") or {}).get("pages", {}).values()), dt


def wiki_near(host, lat, lon, radius=3000):
    q = {"action": "query", "format": "json", "list": "geosearch", "gscoord": f"{lat}|{lon}",
         "gsradius": radius, "gslimit": 20}
    d, dt, _ = get(f"https://{host}/w/api.php?" + urllib.parse.urlencode(q))
    return [p["title"] for p in (d.get("query") or {}).get("geosearch", [])], dt


def words(s):
    stop = {"trail", "the", "loop", "trailhead", "of", "and", "canyon", "rock", "#"}
    return {w for w in "".join(c.lower() if c.isalnum() else " " for c in s).split() if w not in stop and len(w) > 2}


def main():
    bundle, _, _ = get(BUNDLE, 120)
    trails = bundle["trails"]
    region = json.load(open("pipeline/regions/sedona-flagstaff.json"))
    tests = {t["name"].lower() for t in region.get("test_trails", [])}
    picks = [t for t in trails if t["name"].lower() in tests]
    random.seed(4)
    picks += random.sample([t for t in trails if t not in picks], 25)
    have_any = have_named = have_wiki = 0
    for t in picks:
        mid = t["coords"][len(t["coords"]) // 2]
        files = {}
        dts = []
        for pt in (t["start"], mid):
            pages, dt = commons_near(pt[1], pt[0])
            dts.append(dt)
            for p in pages:
                files[p["title"]] = p
            time.sleep(0.5)
        key = words(t["name"])
        named = [f for f in files if key & words(f)]
        lic = [((p.get("imageinfo") or [{}])[0].get("extmetadata") or {}).get("LicenseShortName", {}).get("value") for p in files.values()]
        titles, wdt = wiki_near("en.wikipedia.org", t["start"][1], t["start"][0])
        wnamed = [x for x in titles if key & words(x)]
        have_any += bool(files); have_named += bool(named); have_wiki += bool(wnamed)
        print(f"TRAIL {t['name']} ({t.get('locality','')}): {len(files)} photos within 600 m "
              f"(name match {len(named)}: {named[:2]}), licenses {sorted(set(filter(None, lic)))[:4]}, "
              f"commons {max(dts):.1f}s | wikipedia matches {wnamed[:3]} of {len(titles)} nearby ({wdt:.1f}s)")
        time.sleep(0.5)
    n = len(picks)
    print(f"SUMMARY commons any photo {have_any}/{n}, name-matched {have_named}/{n}, wikipedia name match {have_wiki}/{n}")
    titles, _ = wiki_near("en.wikivoyage.org", 34.8697, -111.7610, 10000)
    print("WIKIVOYAGE near Sedona:", titles[:10])

    # TrailSplits, keyless: two calls
    try:
        d, dt, h = get("https://api.trailsplits.com/trails/v1/bbox?min_lat=34.80&min_lng=-111.85&max_lat=34.90&max_lng=-111.74&type=hiking&limit=5")
        print(f"TRAILSPLITS bbox {dt:.1f}s headers", {k: v for k, v in h.items() if k.lower().startswith(("x-", "cache"))})
        print("TRAILSPLITS bbox body:", json.dumps(d)[:1500])
        feats = d.get("features") or []
        if feats:
            rid = (feats[0].get("properties") or {}).get("osm_relation_id") or (feats[0].get("properties") or {}).get("osm_id") or feats[0].get("id")
            r, dt, _ = get(f"https://api.trailsplits.com/trails/v1/relation/{rid}")
            g = r.get("geometry") or {}
            print(f"TRAILSPLITS relation {rid} {dt:.1f}s keys {list(r)} props {r.get('properties')} geometry {g.get('type')} "
                  f"parts {len(g.get('coordinates') or [])}")
    except Exception as e:
        print("TRAILSPLITS error", repr(e))
    # US coverage outside our region: Great Smoky Mountains and Zion
    for name, bb in (("Smokies", (35.60, -83.55, 35.70, -83.40)), ("Zion", (37.20, -113.00, 37.30, -112.90))):
        try:
            d, dt, _ = get("https://api.trailsplits.com/trails/v1/bbox?min_lat=%s&min_lng=%s&max_lat=%s&max_lng=%s&type=hiking&limit=20" % bb)
            print(f"TRAILSPLITS {name}: {len(d.get('features') or [])} relations",
                  [(f.get('properties') or {}).get('name') for f in (d.get('features') or [])][:8])
        except Exception as e:
            print("TRAILSPLITS", name, "error", repr(e))
    try:
        d, dt, _ = get("https://api.open-meteo.com/v1/forecast?latitude=34.87&longitude=-111.76&hourly=precipitation_probability,temperature_2m,weather_code&forecast_days=2&timezone=America%2FPhoenix")
        print(f"OPEN-METEO {dt:.1f}s keys {list(d.get('hourly', {}))} first {d['hourly']['time'][:2]}")
    except Exception as e:
        print("OPEN-METEO error", repr(e))


if __name__ == "__main__":
    main()
