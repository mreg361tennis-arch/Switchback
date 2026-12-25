import concurrent.futures as cf, sys
from common import *
R = [l.split() for l in open("roots.txt") if l.strip()]
pat = re.compile(r"trail|recreat|\bhik", re.I); spat = re.compile(r"trail|recreat|park|outdoor|open_?data|hik|tourism|dnr|land", re.I)
def one(rt):
    st, root = rt; o = [f"\n### {st} {root}"]
    try:
        svcs = []; j = jget(root, timeout=25); svcs += j.get("services", [])
        for f in j.get("folders", [])[:60]:
            try: svcs += jget(f"{root}/{f}", timeout=25).get("services", [])
            except Exception: pass
        o.append(f"   {len(svcs)} services")
        c = [s for s in svcs if s["type"] in ("MapServer", "FeatureServer")]
        c = sorted(c, key=lambda s: (not pat.search(s["name"]), not spat.search(s["name"])))
        c = [s for s in c if spat.search(s["name"])][:40]; seen = set()
        for s in c:
            if s["name"] in seen: continue
            seen.add(s["name"]); nm = s["name"]; b = s.get("url") or (root.split("/rest/services")[0] + "/rest/services/" + nm + "/" + s["type"])
            try: ls = jget(b, timeout=20).get("layers", [])
            except Exception as e: o.append(f"   {nm}: {e}"[:100]); continue
            h = [f"{l['id']}:{l['name']}" for l in ls if pat.search(l["name"])]
            if h or pat.search(nm): o.append(f"   {b} -> {'; '.join(h)[:260]}")
    except Exception as e: o.append(f"   FAILED {type(e).__name__} {e}"[:150])
    return "\n".join(o)
with cf.ThreadPoolExecutor(12) as ex:
    for r in ex.map(one, R): print(r, flush=True)
def terms(x):
    st, u, g = x
    try:
        if re.match("^[0-9a-f]{32}$", u):
            j = jget(f"https://www.arcgis.com/sharing/rest/content/items/{u}"); t = text(j.get("description")) + " || LICENSE " + text(j.get("licenseInfo"))
        else: t = text(re.sub(r"(?is)<(script|style).*?</\1>", " ", get(u, timeout=25).decode("utf-8", "replace")))
        hits = []; last = -1
        for m in re.finditer(g, t, re.I):
            if m.start() < last: continue
            a = max(0, m.start() - 220); last = m.end() + 380; hits.append(t[a:last])
        return f"\n%%% {st} {u} ({len(t)} chars)\n" + "\n   ... ".join(hits[:5])
    except Exception as e: return f"\n%%% {st} {u} FAILED {type(e).__name__} {str(e)[:120]}"
T = [l.rstrip("\n").split("|", 2) for l in open("terms.txt") if l.strip()]
with cf.ThreadPoolExecutor(8) as ex:
    for r in ex.map(terms, T): print(r, flush=True)
S = "https://catalog.data.gov/api/3/action/package_search"
try:
    j = json.loads(get(S, {"q": 'title:trails', "fq": 'organization_type:"State Government"', "rows": 200}))["result"]
    print("\n@@@ data.gov", j["count"])
    for p in j["results"]:
        lic = p.get("license_title") or next((e["value"] for e in p.get("extras", []) if e["key"] == "license"), "")
        print("  ", p["organization"]["title"][:26], "|", p["title"][:60], "|", str(lic)[:50], "|", p.get("metadata_modified", "")[:7])
except Exception as e: print("data.gov failed", e)
