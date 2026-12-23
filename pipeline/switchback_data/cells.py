"""Cut an area (a state, or part of one) into squares, each built and published on its own.

usage: python -m switchback_data.cells areas/arizona.json [...] OUT_DIR BASE_URL
Writes one region file per square to OUT_DIR and prints the list of their paths as JSON (for a build matrix).
"""
import json
import math
import os
import sys

BUFFER_DEG = 0.06   # read about 5 km past each edge, so trails that start inside keep their far ends


def cells(area: dict):
    w, s, e, n = area["bbox"]
    d = float(area.get("cell_deg", 1.0))
    out = []
    for i in range(math.floor(w / d), math.ceil(e / d)):
        for j in range(math.floor(s / d), math.ceil(n / d)):
            x0, y0 = max(w, i * d), max(s, j * d)
            x1, y1 = min(e, (i + 1) * d), min(n, (j + 1) * d)
            if x1 - x0 < 0.02 or y1 - y0 < 0.02:
                continue
            ns = f"n{abs(j * d):g}" if j >= 0 else f"s{abs(j * d):g}"
            ew = f"w{abs(i * d):g}" if i < 0 else f"e{abs(i * d):g}"
            cid = f"{area['id']}-{ns}{ew}".replace(".", "p")
            out.append({
                "id": cid, "name": f"{area['name']} {abs(y0):.2f}{'N' if y0 >= 0 else 'S'} {abs(x0):.2f}{'W' if x0 < 0 else 'E'}",
                "state": area.get("state", ""), "bbox": [round(x0, 4), round(y0, 4), round(x1, 4), round(y1, 4)],
                "extract_bbox": [round(x0 - BUFFER_DEG, 4), round(y0 - BUFFER_DEG, 4), round(x1 + BUFFER_DEG, 4), round(y1 + BUFFER_DEG, 4)],
                "exclude_bboxes": area.get("exclude_bboxes", []), "osm_extract": area["osm_extract"],
                "id_prefix": cid + "-",
                "min_trails": 0,          # a desert or border square can hold none
                "max_drop_share": 0.6,    # small squares: a few dropped routes is a large share
                "area": area["id"], "test_trails": area.get("test_trails", []),
            })
    return out


def main(argv):
    *areas, out_dir, base = argv
    os.makedirs(out_dir, exist_ok=True)
    paths = []
    for p in areas:
        for c in cells(json.load(open(p))):
            c["published_base"] = base
            f = os.path.join(out_dir, c["id"] + ".json")
            json.dump(c, open(f, "w"), indent=1)
            paths.append(f)
    print(json.dumps(paths))


if __name__ == "__main__":
    main(sys.argv[1:])
