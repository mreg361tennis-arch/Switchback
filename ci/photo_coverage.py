"""Counts how many trails would show Wikimedia Commons photos in the app: the same search the trail
page makes (photos within 600 m of the start or the middle of the trail). Read-only, one trail at a
time, a short pause between requests."""
import json, sys, time, urllib.parse, urllib.request

SITE = "https://mreg361tennis-arch.github.io/Switchback"
UA = "SwitchbackHikingApp/0.5 (photo coverage check; https://github.com/mreg361tennis-arch/Switchback)"


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def photos_near(lat, lon):
    q = urllib.parse.urlencode({"action": "query", "format": "json", "list": "geosearch", "gscoord": f"{lat}|{lon}",
                                "gsradius": 600, "gsnamespace": 6, "gslimit": 30})
    for attempt in range(3):
        try:
            res = get("https://commons.wikimedia.org/w/api.php?" + q)
            return [p["title"] for p in res.get("query", {}).get("geosearch", [])
                    if p["title"].lower().endswith((".jpg", ".jpeg", ".png"))]
        except Exception as e:
            time.sleep(2 + attempt * 3)
    return None


def words(s):
    skip = {"trail", "the", "and", "loop", "to", "of", "file", "jpg", "jpeg", "png"}
    return {w for w in "".join(c.lower() if c.isalnum() else " " for c in s).split() if w not in skip and len(w) > 1}


idx = get(SITE + "/data/regions.json")
bundle = get(SITE + "/" + idx["regions"][0]["bundle"])
trails = [t for t in bundle["trails"] if t.get("source") != "combo"]
have = none = failed = named = 0
no_list = []
for i, t in enumerate(trails):
    c = t["coords"]
    titles = set()
    ok = True
    for lon, lat in (t["start"], c[len(c) // 2]):
        r = photos_near(lat, lon)
        if r is None:
            ok = False
        else:
            titles |= set(r)
        time.sleep(0.15)
    if not ok and not titles:
        failed += 1
        continue
    if titles:
        have += 1
        if any(words(t["name"]) & words(x) for x in titles):
            named += 1
    else:
        none += 1
        no_list.append(t["name"])
    if t["name"] == "Soldier Pass Trail":
        print("Soldier Pass Trail photos:", sorted(titles)[:12], flush=True)
    if i % 100 == 0:
        print(f"{i}/{len(trails)} checked", flush=True)
print(f"PHOTOS: {have} of {len(trails)} trails have at least one Commons photo within 600 m of the start or middle; "
      f"{named} of those have a photo whose title names the trail; {none} have none; {failed} could not be checked")
print("PHOTOS none (first 40):", sorted(no_list)[:40])
