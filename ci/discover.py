import sys, concurrent.futures as cf
from common import *
ST = """Alabama Alaska Arizona Arkansas California Colorado Connecticut Delaware Florida Georgia Hawaii Idaho Illinois Indiana Iowa Kansas Kentucky Louisiana Maine Maryland Massachusetts Michigan Minnesota Mississippi Missouri Montana Nebraska Nevada New_Hampshire New_Jersey New_Mexico New_York North_Carolina North_Dakota Ohio Oklahoma Oregon Pennsylvania Rhode_Island South_Carolina South_Dakota Tennessee Texas Utah Vermont Virginia Washington West_Virginia Wisconsin Wyoming""".replace("New_", "New_").split()
S = "https://www.arcgis.com/sharing/rest/search"
orgs = {}
def org(i):
    if i not in orgs:
        try: orgs[i] = jget(f"https://www.arcgis.com/sharing/rest/portals/{i}").get("name") or "?"
        except Exception: orgs[i] = "?"
    return orgs[i]
def one(st):
    st = st.replace("_", " "); seen = {}
    for q in (f'title:trails AND "{st}"', f'title:trail AND "{st}" AND (state OR statewide OR DNR OR parks)', f'(title:trails OR tags:trails) AND tags:"{st}"', f'title:"{st} trails"'):
        try:
            j = jget(S, {"q": f'({q}) AND (type:"Feature Service" OR type:"Map Service") AND access:public', "num": 60, "sortField": "numviews", "sortOrder": "desc"})
            for r in j["results"]: seen[r["id"]] = r
        except Exception as e: print(st, "search failed", e)
    return st, list(seen.values())
gov = re.compile(r"state|dept|department|natural|park|dnr|gis|geo|conserv|transport|wildlife|environment|recreation|commission|forest|commonwealth|dep\b|map|open data|university", re.I)
bad = re.compile(r"county|city of|town of|national park service|snow|water trail|birding|wine|brewery|scenic byway|historic trail", re.I)
with cf.ThreadPoolExecutor(6) as ex:
    for st, rs in ex.map(one, ST):
        out = []
        for r in rs:
            t = r.get("title") or ""
            if not re.search("trail", t, re.I) or bad.search(t): continue
            o = org(r["orgId"]) if r.get("orgId") else r.get("owner", "")
            if bad.search(o): continue
            sc = (st.lower() in o.lower()) * 4 + bool(gov.search(o)) * 2 + (st.lower() in t.lower()) + (r.get("numViews", 0) > 2000) + (r.get("numViews", 0) > 20000)
            out.append((-sc, -r.get("numViews", 0), t[:60], o[:45], day(r.get("modified")), len(text(r.get("licenseInfo"))), r["id"], (r.get("url") or "").replace("/arcgis/rest/services/", "/~/")[:130]))
        out.sort(); print(f"\n## {st} ({len(rs)} found)")
        us = set()
        for x in out:
            if x[7] in us: continue
            us.add(x[7]); print("|".join(str(v) for v in (-x[0], -x[1], *x[2:])))
            if len(us) >= 11: break
