"""Measures an online name search (Photon, photon.komoot.io) on the sample: does it find trails, by place, how fast.
Run by hand from GitHub (the service is blocked where this is written). Light use: one request a second."""
import json, re, sys, time, urllib.parse, urllib.request
UA = "Switchback-hiking-app/0.7 (personal use; https://github.com/mreg361tennis-arch/Switchback)"
TRAIL_TAGS = {("highway", "path"), ("highway", "footway"), ("highway", "track"), ("highway", "bridleway"), ("highway", "steps"),
              ("route", "hiking"), ("route", "foot"), ("highway", "cycleway")}

def get(url, timeout=30):
    t = time.time()
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=timeout) as r:
        return r.read(), r.status, time.time() - t

def norm(s): return re.sub(r"[^a-z0-9 ]", "", (s or "").lower().replace("'", ""))

# the service's own page: what it says about use
for u in ("https://photon.komoot.io/",):
    try:
        b, st, dt = get(u)
        txt = " ".join(re.sub(r"<[^>]+>", " ", b.decode("utf-8", "replace")).split())
        for m in re.finditer(r".{0,250}(usage|fair|limit|heavy|commercial|licen|ODbL|terms).{0,250}", txt, re.I):
            print("TERMS", u, "...", m.group(0)[:500])
    except Exception as e:
        print("TERMS", u, "FAILED", e)

rows = [l.rstrip("\n").split("\t") for l in open("ci/search/sample.tsv") if l.strip() and not l.startswith("#")]
found = {}; times = []
for name, where, kind in rows:
    for variant, extra in (("any", ""), ("trails", "".join("&osm_tag=" + urllib.parse.quote(f"{k}:{v}") for k, v in sorted(TRAIL_TAGS)))):
        url = "https://photon.komoot.io/api/?" + urllib.parse.urlencode({"q": name, "limit": 10, "lang": "en"}) + extra
        try:
            b, st, dt = get(url); times.append(dt)
            feats = json.loads(b).get("features", [])
        except Exception as e:
            print("ROW", variant, name, "| ERROR", e); time.sleep(2); continue
        hits = []
        for f in feats:
            p = f.get("properties", {})
            place = p.get("state") if p.get("countrycode") == "US" else p.get("country")
            is_trail = (p.get("osm_key"), p.get("osm_value")) in TRAIL_TAGS
            same = norm(name) in norm(p.get("name")) or norm(p.get("name")) in norm(name)
            hits.append((p.get("name"), p.get("osm_key") + "=" + p.get("osm_value") if p.get("osm_key") else "", place, p.get("city") or p.get("county") or ""))
            if is_trail and same and (place or "").lower() == where.lower():
                found.setdefault(variant, set()).add(name)
        print("ROW", variant, name, "|", where, "|", round(dt, 2), "s |", hits[:5])
        time.sleep(1.1)
for v in ("any", "trails"):
    f = found.get(v, set())
    us = [r for r in rows if r[2].startswith("US")]; ab = [r for r in rows if r[2] == "abroad"]
    print(f"FOUND {v}: US {sum(r[0] in f for r in us)} of {len(us)}, abroad {sum(r[0] in f for r in ab)} of {len(ab)}")
    print(f"MISSED {v}:", [r[0] for r in rows if r[0] not in f])
times.sort(); print("TIME median", round(times[len(times)//2], 2), "s, slowest", round(times[-1], 2), "s")
