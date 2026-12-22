// Builds style.json: Protomaps basemap layers with a muted outdoor palette,
// plus hillshade (AWS terrain tiles) and contour lines (our own tiles).
// usage: node build_style.mjs OUT.json SITE_BASE_URL
import { writeFileSync } from "fs";
import { layers, namedFlavor } from "@protomaps/basemaps";

const [out, site] = process.argv.slice(2);
if (!out || !site) throw new Error("usage: node build_style.mjs OUT.json SITE_BASE_URL");
const base = site.replace(/\/$/, "");

const light = namedFlavor("light");
const flavor = {
  ...light,
  background: "#e9ebdf",
  earth: "#eceee2",
  park_a: "#d9e6cc",
  park_b: "#c3dbb0",
  wood_a: "#d6e5c8",
  wood_b: "#bcd8a6",
  scrub_a: "#e2e8d2",
  scrub_b: "#d2e0bb",
  sand: "#ece6d4",
  water: "#a8d3e6",
  buildings: "#dedcd6",
  minor_a: "#f6f6f1",
  minor_b: "#ffffff",
  other: "#e6e4dc",
  minor_service: "#f2f1ec",
  boundaries: "#9aa58f",
  landcover: {
    ...light.landcover,
    grassland: "rgba(222, 234, 205, 1)",
    barren: "rgba(240, 232, 214, 1)",
    scrub: "rgba(228, 234, 210, 1)",
    forest: "rgba(203, 224, 190, 1)",
    urban_area: "rgba(226, 226, 220, 1)",
  },
};

const baseLayers = layers("base", flavor, { lang: "en" });

const hillshade = {
  id: "hillshade",
  type: "hillshade",
  source: "terrain",
  paint: {
    "hillshade-exaggeration": 0.45,
    "hillshade-shadow-color": "rgba(70, 70, 50, 0.55)",
    "hillshade-highlight-color": "rgba(255, 255, 245, 0.35)",
    "hillshade-accent-color": "rgba(60, 60, 40, 0.15)",
  },
};
const contours = [
  {
    id: "contours",
    type: "line",
    source: "contours",
    "source-layer": "contours",
    minzoom: 11,
    paint: {
      "line-color": "#a08c6a",
      "line-opacity": ["interpolate", ["linear"], ["zoom"], 11, 0.25, 14, 0.45],
      "line-width": ["case", ["==", ["get", "index"], 1], 1.0, 0.5],
    },
  },
  {
    id: "contour-labels",
    type: "symbol",
    source: "contours",
    "source-layer": "contours",
    minzoom: 13,
    filter: ["==", ["get", "index"], 1],
    layout: {
      "symbol-placement": "line",
      "text-field": ["concat", ["to-string", ["get", "ele_ft"]], " ft"],
      "text-font": ["Noto Sans Regular"],
      "text-size": 10,
    },
    paint: { "text-color": "#8a7550", "text-halo-color": "#eceee2", "text-halo-width": 1.2 },
  },
];

// put terrain under water, roads and labels
const waterIdx = baseLayers.findIndex((l) => l.id === "water");
const at = waterIdx >= 0 ? waterIdx : 3;
const all = [...baseLayers.slice(0, at), hillshade, ...contours.slice(0, 1), ...baseLayers.slice(at), contours[1]];

const style = {
  version: 8,
  name: "Switchback Outdoors",
  sources: {
    base: {
      type: "vector",
      tiles: [`${base}/tiles/base/{z}/{x}/{y}.mvt`],
      minzoom: 0,
      maxzoom: 15,
      attribution: "© OpenStreetMap contributors, Protomaps",
    },
    contours: {
      type: "vector",
      tiles: [`${base}/tiles/contours/{z}/{x}/{y}.mvt`],
      minzoom: 11,
      maxzoom: 14,
      attribution: "Contours from USGS 3DEP",
    },
    terrain: {
      type: "raster-dem",
      tiles: ["https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"],
      encoding: "terrarium",
      tileSize: 256,
      maxzoom: 13,
      attribution: "Terrain: USGS 3DEP, SRTM, GMTED2010 via AWS Terrain Tiles",
    },
  },
  glyphs: `${base}/fonts/{fontstack}/{range}.pbf`,
  sprite: `${base}/sprites/light`,
  layers: all,
};

const fonts = new Set();
for (const l of all) {
  const f = l.layout && l.layout["text-font"];
  if (Array.isArray(f) && f.every((x) => typeof x === "string")) fonts.add(f.join(","));
}
writeFileSync(out, JSON.stringify(style));
writeFileSync(out.replace(/\.json$/, ".fonts.json"), JSON.stringify([...fonts]));
console.log(`style: ${all.length} layers, fonts: ${[...fonts].join(" | ")}`);
