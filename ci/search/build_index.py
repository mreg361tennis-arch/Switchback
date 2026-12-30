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
for e in parts: by[(e["country"], norm(e["name"]))].append(e)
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
    rows = {"name": [], "lon": [], "lat": [], "bw": [], "bs": [], "be": [], "bn": [], "len": [], "park": [], "town": [], "region": [], "kind": [], "alt": []}
    for i, e in enumerate(es):
        rows["name"].append(e["name"]); rows["lon"].append(round(e["at"][0] * 1e5)); rows["lat"].append(round(e["at"][1] * 1e5))
        b = e["box"]; x, y = e["at"]   # the box as distances from the point, west, south, east, north (1e-4 degree)
        rows["bw"].append(round((x - b[0]) * 1e4 + 0.5)); rows["bs"].append(round((y - b[1]) * 1e4 + 0.5))
        rows["be"].append(round((b[2] - x) * 1e4 + 0.5)); rows["bn"].append(round((b[3] - y) * 1e4 + 0.5))
        rows["len"].append(round(e["len"])); rows["park"].append(idx(parks, e.get("park"))); rows["town"].append(idx(towns, e.get("town")))
        rows["region"].append(idx(regions, e["region"])); rows["kind"].append(1 if e.get("kind") == "route" else 0)
        for a in e.get("alt") or []: rows["alt"].append([i, a])
    doc = {"v": 1, "built": time.strftime("%Y-%m-%d"), "source": "OpenStreetMap contributors (ODbL), Geofabrik extracts",
           "parks": list(parks), "towns": list(towns), "regions": list(regions), **rows}
    raw = json.dumps(doc, separators=(",", ":"), ensure_ascii=False).encode()
    c = zlib.compressobj(9, zlib.DEFLATED, -15); z = c.compress(raw) + c.flush()
    open(path, "wb").write(z)
    say(f"{path}: {len(es)} trails, {len(raw)/1e6:.1f} MB raw, {len(z)/1e6:.1f} MB deflated, {len(parks)} parks, {len(towns)} towns")

us = [e for e in merged if e["country"] == "US"]; more = [e for e in merged if e["country"] != "US"]
write(us, "out/search-us.json.deflate"); write(more, "out/search-more.json.deflate")
for c, n in sorted(defaultdict(int, {k: sum(1 for e in merged if e["country"] == k) for k in {e["country"] for e in merged}}).items()):
    say("country", c, n)
by_region = defaultdict(int)
for e in us: by_region[e["region"].split(" / ")[0]] += 1
say("US states with entries:", len(by_region), dict(sorted(by_region.items())))

# the sample: found when an entry with that name (or holding it) is in the right state or country
idxn = defaultdict(list)
for e in merged: idxn[norm(e["name"])].append(e)
rows = [l.rstrip("\n").split("\t") for l in open("ci/search/sample.tsv") if l.strip() and not l.startswith("#")]
okc = defaultdict(lambda: [0, 0])
for name, where, kind in rows:
    q = norm(name); hits = idxn.get(q, [])
    if not hits: hits = [e for k, v in idxn.items() if q in k or k in q and len(k) >= 6 for e in v]
    good = [e for e in hits if where.lower() in e["region"].lower() or (where == "United Kingdom" and e["country"] == "GB")]
    grp = "US" if kind.startswith("US") else where
    okc[grp][1] += 1; okc[grp][0] += bool(good)
    show = good[:2] or hits[:2]
    say("SAMPLE", "FOUND" if good else "MISSED", "|", name, "|", where, "|",
        [(e["name"], e["region"], e.get("park"), e.get("town"), round(e["len"] / 1609, 1)) for e in show], "| same name:", len(hits))
for g, (a, b) in okc.items(): say("FOUND", g, a, "of", b)
