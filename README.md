# Switchback

A personal, offline-first hiking app for iPhone (sideloaded), built from public data.
Phase 1 covers the Sedona and Flagstaff area.

- `pipeline/`: weekly data build (OpenStreetMap, NPS and USFS trails, USGS terrain) that turns trail
  segments into named trails with stats, and publishes map files to GitHub Pages.
- `ios/`: the SwiftUI app (MapLibre Native).

Map data © OpenStreetMap contributors (ODbL), Protomaps. Terrain: 3DEP, SRTM and GMTED2010 data
courtesy of the U.S. Geological Survey, via AWS Terrain Tiles. Trails: NPS and USDA Forest Service.
