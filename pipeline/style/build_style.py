"""Build style.json: OpenFreeMap's Liberty style (global OpenMapTiles base map) with a muted
outdoor palette, hillshade from AWS Terrain Tiles and our own contour lines.

usage: python style/build_style.py OUT.json SITE_URL REGIONS_BBOXES_JSON
"""
import json
import sys
import urllib.request

OFM_STYLE = "https://tiles.openfreemap.org/styles/liberty"
UA = {"User-Agent": "switchback-style-build (github.com/mreg361tennis-arch/Switchback)"}

# muted, AllTrails-like colors for land cover
RECOLOR = {
    "background": {"background-color": "#eceee2"},
    "park": {"fill-color": "#d5e6c6"},
    "landcover_wood": {"fill-color": "#cde0bd"},
    "landcover_grass": {"fill-color": "#dfe9cf"},
    "landuse_residential": {"fill-color": "#e6e5df"},
}


def main(out, site, bboxes_json):
    site = site.rstrip("/")
    req = urllib.request.Request(OFM_STYLE, headers=UA)
    style = json.load(urllib.request.urlopen(req, timeout=60))
    layers = []
    for l in style["layers"]:
        if l.get("type") == "fill-extrusion":
            # 3D buildings stay in the style but start hidden; the app has a switch for them
            l.setdefault("layout", {})["visibility"] = "none"
        paint = l.setdefault("paint", {})
        for key, vals in RECOLOR.items():
            if l["id"] == key:
                paint.update(vals)
        layers.append(l)

    bboxes = json.loads(bboxes_json)
    style["sources"]["terrain"] = {
        "type": "raster-dem",
        "tiles": ["https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"],
        "encoding": "terrarium", "tileSize": 256, "maxzoom": 12,  # zoom 12 (~31 m) keeps downloads a quarter of zoom 13
        "attribution": "Terrain: USGS 3DEP, SRTM, GMTED2010 (AWS Terrain Tiles)",
    }
    style["sources"]["contours"] = {
        "type": "vector",
        "tiles": [f"{site}/tiles/contours/{{z}}/{{x}}/{{y}}.mvt"],
        "minzoom": 11, "maxzoom": 14,
        "bounds": [min(b[0] for b in bboxes), min(b[1] for b in bboxes),
                   max(b[2] for b in bboxes), max(b[3] for b in bboxes)],
        "attribution": "Contours: USGS 3DEP",
    }
    font = None
    for l in layers:
        f = l.get("layout", {}).get("text-font")
        if isinstance(f, list) and all(isinstance(x, str) for x in f):
            font = f
            if "Regular" in " ".join(f):
                break
    hillshade = {"id": "sb-hillshade", "type": "hillshade", "source": "terrain",
                 "paint": {"hillshade-exaggeration": 0.45,
                           "hillshade-shadow-color": "rgba(70,70,50,0.55)",
                           "hillshade-highlight-color": "rgba(255,255,245,0.35)",
                           "hillshade-accent-color": "rgba(60,60,40,0.15)"}}
    contour = {"id": "sb-contours", "type": "line", "source": "contours", "source-layer": "contours",
               "minzoom": 11,
               "paint": {"line-color": "#a08c6a",
                         "line-opacity": ["interpolate", ["linear"], ["zoom"], 11, 0.25, 14, 0.45],
                         "line-width": ["case", ["==", ["get", "index"], 1], 1.0, 0.5]}}
    label = {"id": "sb-contour-labels", "type": "symbol", "source": "contours", "source-layer": "contours",
             "minzoom": 13, "filter": ["==", ["get", "index"], 1],
             "layout": {"symbol-placement": "line",
                        "text-field": ["concat", ["to-string", ["get", "ele_ft"]], " ft"],
                        "text-font": font or ["Noto Sans Regular"], "text-size": 10},
             "paint": {"text-color": "#8a7550", "text-halo-color": "#eceee2", "text-halo-width": 1.2}}
    # terrain goes above land cover, below water, roads and labels
    at = next((i for i, l in enumerate(layers) if l.get("source-layer") == "water"), None)
    if at is None:
        at = next((i for i, l in enumerate(layers) if l.get("source-layer") == "transportation"), 1)
    layers = layers[:at] + [hillshade, contour] + layers[at:] + [label]
    style["layers"] = layers
    style["name"] = "Switchback Outdoors (based on OpenFreeMap Liberty)"
    json.dump(style, open(out, "w"), separators=(",", ":"))
    # Download packs: the base map, terrain shading and contours as separate styles, so each can be
    # downloaded or deleted on its own. The map itself always shows style.json; offline it finds the
    # same tiles by address in whichever packs are on the phone.
    import copy, os
    d = os.path.dirname(out) or "."
    base = copy.deepcopy(style)
    base["sources"] = {k: v for k, v in base["sources"].items() if k not in ("terrain", "contours")}
    base["layers"] = [l for l in base["layers"] if l.get("source") not in ("terrain", "contours")]
    base["name"] = "Switchback download: base map"
    json.dump(base, open(os.path.join(d, "style-base.json"), "w"), separators=(",", ":"))
    for key, lays in (("terrain", [hillshade]), ("contours", [contour, label])):
        part = {"version": 8, "name": f"Switchback download: {key}", "sources": {key: style["sources"][key]},
                "layers": lays}
        if key == "contours":
            part["glyphs"] = style.get("glyphs")
        json.dump(part, open(os.path.join(d, f"style-{key}.json"), "w"), separators=(",", ":"))
    print(f"style: {len(layers)} layers; sources: {list(style['sources'])}; font {font}; "
          f"glyphs {style.get('glyphs')}; sprite {style.get('sprite')}")
    print("layer ids:", [l["id"] for l in layers][:80])


if __name__ == "__main__":
    main(*sys.argv[1:])
