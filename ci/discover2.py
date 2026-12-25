from common import *
Q = {
"Alabama":["ADCNR trails","Alabama state parks trails","Alabama recreational trails forever wild"],
"Arkansas":["Arkansas trails ADPT state parks","Arkansas GIS Office trails","Arkansas State Parks trails"],
"California":["California State Parks recreational routes","CA State Parks trails","California Department of Parks and Recreation routes","California statewide trails CNRA"],
"Colorado":["COTREX","CPW trails","Colorado Parks and Wildlife trails COTREX"],
"Georgia":["Georgia DNR state park trails","Georgia State Parks trails","Georgia statewide trails"],
"Illinois":["IDNR trails Illinois Department of Natural Resources","Illinois state park trails","Illinois statewide trails"],
"Kansas":["KDWP trails","Kansas state park trails","Kansas statewide trails inventory"],
"Louisiana":["Louisiana state parks trails","Louisiana trails office of state parks","Louisiana recreational trails"],
"Maine":["Maine trails Bureau of Parks and Lands","Maine Trails MaineDACF","MaineTrailFinder","Maine statewide trails"],
"Minnesota":["Minnesota DNR trails division of parks and trails","Minnesota state park trails roads","MnDNR hiking trails"],
"Mississippi":["Mississippi state parks trails MDWFP","Mississippi statewide trails"],
"Missouri":["Missouri state parks trails MoDNR SPHS","Missouri Department of Conservation trails MDC","Missouri statewide trails"],
"Montana":["Montana FWP trails","Montana state parks trails","Montana statewide trails MSDI"],
"Nevada":["Nevada State Parks trails","Nevada Division of State Parks trails","Nevada recreational trails statewide"],
"New Mexico":["New Mexico state parks trails EMNRD","New Mexico statewide trails","New Mexico trails map outdoor recreation division"],
"New York":["NYS OPRHP state park trails","New York State Parks trails","NYS statewide greenway trails plan"],
"Oklahoma":["Oklahoma state parks trails","OTRD trails Oklahoma Tourism"],
"Oregon":["Oregon statewide trails OPRD","Oregon trails statewide inventory","Oregon regional significant trails"],
"Rhode Island":["RIDEM trails","Rhode Island trails statewide"],
"South Carolina":["SC trails SCPRT","South Carolina state parks trails","SC statewide trails inventory"],
"South Dakota":["South Dakota GFP trails","South Dakota state park trails","Custer State Park trails"],
"Virginia":["Virginia DCR trails","Virginia state park trails","Virginia outdoors plan trails statewide"],
"Washington":["RCO WA state trails database","Washington DNR trails WADNR recreation","WA State Trails 2017"],
"West Virginia":["West Virginia master trails","WV trails inventory WVU","West Virginia state park trails"],
"Wyoming":["Wyoming state trails","Wyoming state parks trails","Wyoming statewide trails SPCR"],
"Wisconsin":["Wisconsin DNR hiking trails","Wisconsin state park trails"],
"Nebraska":["Nebraska Game and Parks trails"],
"Vermont":["Vermont forests parks recreation trails"],
"Michigan":["Michigan trails statewide inventory"],
"Hawaii":["Hawaii state trails NAH"],
"Connecticut":["CTDEEP trails statewide multi-use","Connecticut state park trails DEEP"],
"Massachusetts":["MassGIS trails statewide","MAPC trailmap"],
}
S = "https://www.arcgis.com/sharing/rest/search"
known = set(l.strip() for l in open("known.txt"))
for st, qs in Q.items():
    print("##", st); seen = set()
    for q in qs:
        try: rs = jget(S, {"q": f'{q} (type:"Feature Service" OR type:"Map Service")', "num": 25})["results"]
        except Exception as e: print("fail", e); continue
        k = 0
        for r in rs:
            t = r["title"]; key = (r.get("url") or r["id"]).lower()
            if key in seen or r["id"] in known or not re.search("trail|route|cotrex|recreat", t, re.I) or re.search(r"county|city|snow|blm|nps|paddl|water trail|usfs|forest service", t + (r.get("url") or ""), re.I): continue
            seen.add(key); k += 1
            print("|".join([t[:55], r["owner"][:26], day(r["modified"])[:7], str(r["numViews"]), str(len(text(r.get("licenseInfo")))), r["id"], (r.get("url") or "").replace("https://", "").replace("/arcgis/rest/services/", "/~/")[:105]]))
            if k >= 6: break
