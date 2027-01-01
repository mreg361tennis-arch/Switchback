"""Joins the regions' trail lists into the search files and checks the sample.
Out: out/search-us.json.deflate (United States), out/search-more.json.deflate (the other countries),
out/report.txt (sizes, counts, the sample found or not)."""
import glob, json, os, re, sys, time, zlib
from collections import defaultdict

def norm(s): return " ".join(re.sub(r"[^a-z0-9]+", " ", (s or "").lower().replace("&", " and ").replace("'", "").replace("\u2019", "")).split())

parts = []
for p in sorted(glob.glob(os.path.join(sys.argv[1], "*", "part.json"))):
    parts += json.load(open(p))
# the same trail on both sides of a state line: one entry, both states named
by = defaultdict(list)
for e in parts: by[(e["country"], norm(e["name"]), str(e.get("kind", "")).startswith("place:"))].append(e)
pad = 0.01
merged = []
for k, es in by.items():
    es.sort(key=lambda e: -e["len"]); used = [False] * len(es)
    for i, e in enumerate(es):
        if used[i]: continue
        used[i] = True; regions = [e["region"]]
        for j in range(i + 1, len(es)):
            f = es[j]
            if used[j] or f["region"] == e["region"]: continue
            a, b = e["box"], f["box"]
            if a[0] - pad <= b[2] and b[0] - pad <= a[2] and a[1] - pad <= b[3] and b[1] - pad <= a[3]:
                used[j] = True; e["len"] += f["len"]; regions.append(f["region"])
                e["box"] = [min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])]
        e["region"] = " / ".join(sorted(set(regions), key=regions.index)); merged.append(e)
os.makedirs("out", exist_ok=True)
rep = open("out/report.txt", "w")
def say(*a): print(*a); print(*a, file=rep)

def write(es, path):
    es = sorted(es, key=lambda e: (norm(e["name"]), e["region"]))
    towns, parks, regions = {}, {}, {}
    def idx(d, v): return d.setdefault(v or "", len(d))
    rows = {"name": [], "lon": [], "lat": [], "bw": [], "bs": [], "be": [], "bn": [], "len": [], "park": [], "town": [], "region": [], "kind": [], "pkind": [], "alt": []}
    pkinds = {}
    for i, e in enumerate(es):
        rows["name"].append(e["name"]); rows["lon"].append(round(e["at"][0] * 1e5)); rows["lat"].append(round(e["at"][1] * 1e5))
        b = e["box"]; x, y = e["at"]   # the box as distances from the point, west, south, east, north (1e-4 degree)
        rows["bw"].append(round((x - b[0]) * 1e4 + 0.5)); rows["bs"].append(round((y - b[1]) * 1e4 + 0.5))
        rows["be"].append(round((b[2] - x) * 1e4 + 0.5)); rows["bn"].append(round((b[3] - y) * 1e4 + 0.5))
        rows["len"].append(round(e["len"])); rows["park"].append(idx(parks, e.get("park"))); rows["town"].append(idx(towns, e.get("town")))
        rows["region"].append(idx(regions, e["region"])); k = e.get("kind") or ""
        rows["kind"].append(1 if k == "route" else 2 if k.startswith("place:") else 0)
        rows["pkind"].append(idx(pkinds, k[6:]) if k.startswith("place:") else -1)
        for a in e.get("alt") or []: rows["alt"].append([i, a])
    doc = {"v": 1, "built": time.strftime("%Y-%m-%d"), "source": "OpenStreetMap contributors (ODbL), Geofabrik extracts",
           "parks": list(parks), "towns": list(towns), "regions": list(regions), "pkinds": list(pkinds), **rows}
    raw = json.dumps(doc, separators=(",", ":"), ensure_ascii=False).encode()
    c = zlib.compressobj(9, zlib.DEFLATED, -15); z = c.compress(raw) + c.flush()
    open(path, "wb").write(z)
    say(f"{path}: {sum(1 for e in es if not str(e.get('kind','')).startswith('place:'))} trails and {sum(1 for e in es if str(e.get('kind','')).startswith('place:'))} places, {len(raw)/1e6:.1f} MB raw, {len(z)/1e6:.1f} MB deflated, {len(parks)} parks, {len(towns)} towns")

us = [e for e in merged if e["country"] == "US"]; more = [e for e in merged if e["country"] != "US"]
write(us, "out/search-us.json.deflate"); write(more, "out/search-more.json.deflate")
for c, n in sorted(defaultdict(int, {k: sum(1 for e in merged if e["country"] == k) for k in {e["country"] for e in merged}}).items()):
    say("country", c, n)
by_region = defaultdict(int)
for e in us: by_region[e["region"].split(" / ")[0]] += 1
say("US states with entries:", len(by_region), dict(sorted(by_region.items())))

# the sample, searched the way the app searches (a mirror of TrailSearchIndex.search and Search.score), from St. Louis:
# found when one of the first 10 results is in the right state or country
JOIN = {"trail", "trails", "to", "via", "the", "and", "from", "of", "a", "loop"}
import unicodedata
def fold(s):
    s = unicodedata.normalize("NFKD", s or ""); s = "".join(c for c in s if not unicodedata.combining(c))
    return s.lower().replace("'", "").replace("\u2019", "")
def toks(s): return [t for t in re.split(r"[^0-9a-z]+", fold(s)) if t]
def score(query, name, place):
    al = toks(query)
    if not al: return 1
    q = al if all(w in JOIN for w in al) else [w for w in al if w not in JOIN]
    n, p = fold(name), fold(place); s = 0
    phrase, whole = " ".join(q), " ".join(al)
    if whole != phrase and n in (whole, whole + " trail"): s += 120
    elif n in (phrase, phrase + " trail", whole, whole + " trail"): s += 100
    elif n.startswith(phrase): s += 15
    for w in q:
        if n.startswith(w): s += 30
        elif (" " + w) in n: s += 20
        elif w in n: s += 10
        elif w in p: s += 5
        else: return 0
    for w in al:
        if w not in q and w in n: s += 2
    return s
import math
def dist(a, b): return math.hypot((a[0]-b[0])*111320*math.cos(math.radians(a[1])), (a[1]-b[1])*110540)
# a park is a place people hike to as well (the app adds these when it reads the files; they are not in the files)
PARKWORDS = {"state", "national", "park", "parks", "monument", "recreation", "area", "preserve", "reserve", "forest", "wilderness",
             "conservation", "natural", "nature", "historic", "historical", "site", "county", "regional", "city", "memorial", "scenic",
             "wildlife", "refuge", "management", "provincial", "of", "the", "and", "de"}
for country in ("US", "other"):
    members = defaultdict(list)
    for e in merged:
        if (e["country"] == "US") == (country == "US") and e.get("park") and not str(e.get("kind", "")).startswith("place:"):
            members[(e.get("park"), "")].append(e)
    for (pk, _), ms in sorted(members.items()):
        if len(ms) < 2: continue
        cx = sum(m["at"][0] for m in ms) / len(ms); cy = sum(m["at"][1] for m in ms) / len(ms)
        m0 = min(ms, key=lambda m: (m["at"][0] - cx) ** 2 + (m["at"][1] - cy) ** 2)
        box = [min(m["box"][0] for m in ms), min(m["box"][1] for m in ms), max(m["box"][2] for m in ms), max(m["box"][3] for m in ms)]
        most = lambda k: max(set(m.get(k) for m in ms), key=lambda v: (sum(1 for m in ms if m.get(k) == v), str(v)))
        merged.append({"name": pk, "at": m0["at"], "box": box, "len": 0, "park": pk, "town": most("town"), "region": most("region"),
                       "country": m0["country"], "kind": "place:Park", "alt": [], "parktrails": len(ms)})
words = defaultdict(set)
for i, e in enumerate(merged):
    for t in [e["name"]] + list(e.get("alt") or []):
        for w in toks(t):
            if w not in JOIN: words[w].add(i)
wl = sorted(words)
import bisect
def starting(w):
    out = set(); k = bisect.bisect_left(wl, w)
    while k < len(wl) and wl[k].startswith(w): out |= words[wl[k]]; k += 1
    return out
def search(query, near, limit=25):
    al = toks(query); ws = [w for w in al if w not in JOIN]
    if not ws or (max(len(w) for w in ws) < 3 and len("".join(ws)) < 4): return []
    cand = set()
    for w in set(ws): cand |= starting(w)
    found = []
    for i in cand:
        e = merged[i]; place = (e.get("park") or "") + " " + (e.get("town") or "")
        own = score(query, e["name"], "")
        if e.get("parktrails") and 0 < own < 100:
            ownw = [t for t in toks(e["name"]) if t not in PARKWORDS]
            if all(any(o.startswith(w) for o in ownw) for w in ws) and 2 * len(ws) >= len(ownw):
                own = score(query, " ".join(ws), "")
        if own > 0: found.append((i, own)); continue
        alt = max([score(query, a, "") for a in e.get("alt") or []] or [0])
        if alt > 0: found.append((i, alt - 1)); continue
        wp = max([score(query, n, place) for n in [e["name"]] + list(e.get("alt") or []) if any(w in fold(n) for w in ws)] or [0])
        if wp > 0: found.append((i, max(2, min(wp, 99) - 60)))
    if not found:
        for i, e in enumerate(merged):
            if e.get("park") and score(query, "", e["park"]) > 0: found.append((i, 1))
    fame = {}
    for i, sc in found:
        if sc >= 100 and dist(near, merged[i]["at"]) >= 50000:
            x, y = merged[i]["at"]; b = merged[i]["box"]; dy = 0.045; dx = 0.045 / max(0.2, math.cos(math.radians(y)))
            fame[i] = merged[i].get("parktrails") or sum(1 for j in cand if j != i and b[0] - dx <= merged[j]["at"][0] <= b[2] + dx and b[1] - dy <= merged[j]["at"][1] <= b[3] + dy)
    found.sort(key=lambda f: (-(f[1] >= 100), -(dist(near, merged[f[0]]["at"]) < 50000), -f[1], -fame.get(f[0], 0), dist(near, merged[f[0]]["at"])))
    out, places = [], 0
    for i, sc in found:
        if len(out) >= limit: break
        if str(merged[i].get("kind", "")).startswith("place:"):
            if places >= max(3, limit // 3): continue
            places += 1
        out.append(merged[i])
    return out
STL = (-90.6, 38.6)
rows = [l.rstrip("\n").split("\t") for l in open("ci/search/sample.tsv") if l.strip() and not l.startswith("#")]
okc = defaultdict(lambda: [0, 0])
for name, where, kind in rows:
    res = search(name, STL)[:10]
    good = [e for e in res if where.lower() in e["region"].lower() or (where == "United Kingdom" and e["country"] == "GB")]
    grp = ("US" if kind.startswith("US") else "abroad") + (" untuned" if "untuned" in kind else "")
    okc[grp][1] += 1; okc[grp][0] += bool(good)
    show = good[:2] or res[:2]
    say("SAMPLE", "FOUND" if good else "MISSED", "|", name, "|", where, "|",
        [(e["name"], e.get("kind"), e["region"], e.get("park"), e.get("town"), round(e["len"] / 1609, 1)) for e in show],
        "| place in the first 10:", res.index(good[0]) + 1 if good else "-")
for g, (a, b) in sorted(okc.items()): say("FOUND", g, a, "of", b)
