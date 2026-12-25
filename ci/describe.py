import sys, concurrent.futures as cf
from common import *
NAME = re.compile(r"^(trail_?name|trl_?name|name|trailname|trail_nm|primary_?name|full_?name|trail|label|title|tr_name|trail_name_1|displayname|.*trail.*name.*|.*trl.*nam.*|.*_name|name_.*|.*name)$", re.I)
def svc(u):
    out = []
    u = u.rstrip("/"); m = re.match(r"(.*/(?:MapServer|FeatureServer))(?:/(\d+))?$", u)
    base, only = m.group(1), m.group(2)
    ids = [int(only)] if only else None
    root = jget(base)
    if ids is None: ids = [l["id"] for l in root.get("layers", []) if not l.get("subLayerIds")][:14]
    cp = text(root.get("copyrightText"))
    if cp: out.append("   copyright: " + cp[:200])
    if text(root.get("serviceDescription") or root.get("description")): out.append("   service desc: " + text(root.get("serviceDescription") or root.get("description"))[:300])
    for i in ids:
        try:
            l = jget(f"{base}/{i}"); g = (l.get("geometryType") or "").replace("esriGeometry", "")
            fs = [f["name"] for f in l.get("fields") or []]
            n = jget(f"{base}/{i}/query", {"where": "1=1", "returnCountOnly": "true"}).get("count")
            strs = [f["name"] for f in l.get("fields") or [] if f["type"].endswith("String") and NAME.match(f["name"])]
            best = []
            for f in strs[:6]:
                try: best.append((jget(f"{base}/{i}/query", {"where": f"{f} IS NOT NULL AND {f} <> '' AND {f} <> ' '", "returnCountOnly": "true"}).get("count"), f))
                except Exception: pass
            ed = (l.get("editingInfo") or {}); ed = day(ed.get("dataLastEditDate") or ed.get("lastEditDate"))
            out.append(f"   [{i}] {l.get('name')} | {g} | n={n} | named={sorted(best, key=lambda x: -(x[0] or 0))[:3]} | edited {ed} | caps {l.get('capabilities')} | fmt {(l.get('supportedQueryFormats') or '')[:30]}\n       fields: {','.join(fs)[:420]}")
            c2 = text(l.get("copyrightText")); d2 = text(l.get("description"))
            if c2 and c2 != cp: out.append("       layer copyright: " + c2[:200])
            if d2: out.append("       layer desc: " + d2[:300])
        except Exception as e: out.append(f"   [{i}] failed: {e}")
    return out
def one(line):
    st, ref = line.split(None, 1); o = [f"\n### {st} {ref}"]
    try:
        u = ref
        if re.match(r"^[0-9a-f]{32}$", ref):
            j = jget(f"https://www.arcgis.com/sharing/rest/content/items/{ref}"); u = j.get("url")
            o.append(f"   item: {j['title']} | owner {j['owner']} | modified {day(j['modified'])} | {u}")
            o.append("   LICENSE: " + (text(j.get("licenseInfo"))[:1500] or "(blank)"))
            o.append("   credits: " + str(j.get("accessInformation"))[:250])
            d = text(j.get("description")); o.append("   desc: " + d[:450])
            for m in re.finditer(r"[^.]{0,160}(licen[sc]e|terms of use|redistribut|copyright|public domain|commercial|constraint|USGS|openstreetmap)[^.]{0,200}\.", d[450:], re.I): o.append("   desc..: " + m.group(0)[:360])
        o += svc(u)
    except Exception as e: o.append(f"   FAILED {type(e).__name__} {e}")
    return "\n".join(o)
L = [l.strip() for l in open(sys.argv[1]) if l.strip() and l[0] != "#"]
with cf.ThreadPoolExecutor(8) as ex:
    for r in ex.map(one, L): print(r, flush=True)
