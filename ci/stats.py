from common import *
U = "https://carto.nationalmap.gov/arcgis/rest/services/transportation/MapServer/37"
def grp(u, f, where="1=1", n=70):
    try:
        j = jget(u + "/query", {"where": where, "groupByFieldsForStatistics": f, "outStatistics": json.dumps([{"statisticType": "count", "onStatisticField": "OBJECTID" if "gisagodnr" not in u else "OBJECTID", "outStatisticFieldName": "n"}])}, 90)
        r = sorted(((x["attributes"].get("n") or x["attributes"].get("N"), x["attributes"].get(f) or x["attributes"].get(f.lower()) or x["attributes"].get(f.upper())) for x in j["features"]), key=lambda t: -(t[0] or 0))
        print(f"{u[-60:]} {f} [{len(r)}]:", "; ".join(f"{a} {str(b)[:45]}" for a, b in r[:n]))
    except Exception as e: print(u[-60:], f, "FAILED", e)
grp(U, "sourceoriginator", n=140)
B = "https://services1.arcgis.com/"
grp(B + "FjPcSmEFuDYlIdKC/arcgis/rest/services/DEEP_Trails_Set/FeatureServer/3", "TRAILCLASS"); grp(B + "FjPcSmEFuDYlIdKC/arcgis/rest/services/DEEP_Trails_Set/FeatureServer/3", "TRAILSTAT"); grp(B + "FjPcSmEFuDYlIdKC/arcgis/rest/services/DEEP_Trails_Set/FeatureServer/3", "HIKE"); grp(B + "FjPcSmEFuDYlIdKC/arcgis/rest/services/DEEP_Trails_Set/FeatureServer/2", "MAPLABEL", n=25); grp(B + "FjPcSmEFuDYlIdKC/arcgis/rest/services/DEEP_Trails_Set/FeatureServer/2", "INTEREST")
T = B + "99lidPhWCzftIe9K/arcgis/rest/services/TrailsAndPathways/FeatureServer/0"
for f in ("Status", "DesignatedUses", "Class", "DataSource", "OwnerSteward"): grp(T, f, n=25)
W = "https://services2.arcgis.com/TGEC20q86HQAeMS6/arcgis/rest/services/WA_RCO_Trails_Database_Public_View/FeatureServer/0"
for f in ("trail_type", "trail_class", "primary_use"): grp(W, f, n=25)
try: print("WA fields", ",".join(x["name"] for x in jget(W)["fields"]))
except Exception as e: print(e)
grp("https://gisagodnr.state.mi.us/arcgis/rest/services/DNR/DNRTrailsOPENDATA/FeatureServer/2", "TrailApprovalStatus"); grp("https://gisagodnr.state.mi.us/arcgis/rest/services/DNR/DNRTrailsOPENDATA/FeatureServer/2", "DNRTrail"); grp("https://gisagodnr.state.mi.us/arcgis/rest/services/DNR/DNRTrailsOPENDATA/FeatureServer/2", "HikingName", n=12)
K = "https://services3.arcgis.com/ghsX9CKghMvyYjBU/arcgis/rest/services/Ky_Recreational_Trails/FeatureServer/0"
for f in ("OWNER", "HIKING", "STATUS"): grp(K, f, n=20)
I = "https://gisdata.in.gov/server/rest/services/Hosted/Trails_AGOL_RO/FeatureServer/0"
for f in ("status", "trailtype", "hike", "geogsource"): grp(I, f, n=20)
N = B + "QWdNfRs7lkPq4g4Q/arcgis/rest/services/Statewide_Trails_in_New_Jersey/FeatureServer/10"
for f in ("TRAIL_TYPE", "HIKING"): grp(N, f, n=20)
M = B + "hGdibHYSPO59RG1h/arcgis/rest/services/Hiking_Trails_for_NextGen_911/FeatureServer/0"
grp(M, "SRC_DATA", n=30)
V = "https://services5.arcgis.com/Uzks6LSde6r23wwG/arcgis/rest/services/Vermont_Trails_SCORP_Public/FeatureServer/0"
for f in ("DataSource", "PED"): grp(V, f, n=30)
D = B + "CNPdEkvnGl65jCX8/arcgis/rest/services/Idaho_Recreation_Trails/FeatureServer/128"
for f in ("System_Type", "JURISDICTION", "SYMBOL"): grp(D, f, n=25)
grp(D[:-3] + "130", "SITE_TYPE")
grp("https://nhgeodata.unh.edu/hosting/rest/services/Hosted/CSD_RecreationResources/FeatureServer/2", "source", n=30)
grp("https://services8.arcgis.com/EGLHaPsFjrD7UY3t/arcgis/rest/services/Alabama_Trails_Existing_and_Proposed_Network/FeatureServer/3", "Trail_Use", n=20)
grp(B + "xx", "x") if 0 else None
S = "https://www.arcgis.com/sharing/rest/search"
print("\n== more searches")
for st, q in [("ME", 'owner:*maine* trails'), ("ME", '"Maine" trails (DACF OR "Parks and Lands" OR MNAP OR IFW)'), ("GA", '"Georgia" trails (DNR OR "state parks" OR "wildlife management")'), ("IL", '"Illinois" trails (IDNR OR "natural resources" OR IDOT)'), ("KS", '"Kansas" trails (KDWP OR "wildlife and parks" OR "state park")'), ("LA", '"Louisiana" trails ("state parks" OR CRT OR LDWF)'), ("MS", '"Mississippi" trails (MDWFP OR MDEQ OR MARIS OR "state parks")'), ("NV", '"Nevada" trails (NDOR OR "outdoor recreation" OR "trail finder")'), ("OK", '"Oklahoma" trails ("state parks" OR tourism OR OTRD)'), ("SD", '"South Dakota" trails (GFP OR "game, fish")'), ("WY", '"Wyoming" trails (SPHST OR "state parks" OR "trails program" OR SPCR)'), ("MD", '"Maryland" trails (DNR OR "park service" OR iMAP) land'), ("MT", '"Montana" trails (MSL OR "state library" OR statewide OR recreation)'), ("NM", '"New Mexico" trails (EMNRD OR statewide OR "outdoor recreation")'), ("OR", '"Oregon" trails (statewide OR OPRD OR ODF)'), ("AR", '"Arkansas" trails (statewide OR "state parks" OR ADPHT OR AGIO)'), ("NC", '"North Carolina" trails (statewide OR "state parks")')]:
    try:
        rs = jget(S, {"q": f'({q}) (type:"Feature Service" OR type:"Map Service" OR type:"Shapefile" OR type:"File Geodatabase")', "num": 40, "sortField": "numviews", "sortOrder": "desc"})["results"]; k = 0
        print("##", st)
        for r in rs:
            if not re.search("trail", r["title"], re.I) or re.search(r"county|city|snow|blm|\bnps|paddl|water trail|usfs|forest service|appalach|motor|lewis|birding|closure", r["title"] + r["owner"] + (r.get("url") or ""), re.I): continue
            k += 1; print("  ", r["title"][:55], "|", r["owner"][:28], "|", day(r["modified"])[:7], "|", r["type"][:9], "|", r["id"], "|", (r.get("url") or "").replace("https://", "")[:100])
            if k >= 6: break
    except Exception as e: print(st, e)
