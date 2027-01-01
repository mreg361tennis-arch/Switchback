# Switchback

A personal, offline-first hiking app for iPhone (sideloaded), built from public data.
Phase 1 covers the Sedona and Flagstaff area.

- `pipeline/`: weekly data build (OpenStreetMap, NPS and USFS trails, USGS terrain) that turns trail
  segments into named trails with stats, and publishes map files to GitHub Pages.
- `ios/`: the SwiftUI app (MapLibre Native).

Map data © OpenStreetMap contributors (ODbL), Protomaps. Terrain: 3DEP, SRTM and GMTED2010 data
courtesy of the U.S. Geological Survey, via AWS Terrain Tiles. Trails: NPS and USDA Forest Service.

## Data safety rules (January 2027)

- Official layers (Forest Service, Park Service) are fetched whole or not at all: the ids are listed first, every id must come back, or the square fails and the live one is kept.
- USGS's copy of an agency's trails never replaces or joins that agency's own lines; it only adds a line the agency's answer doesn't have, by place and by name.
- Each square is compared with the live one; a square that comes out worse (official trails gone, fewer official or listed lines) stops and the live square stays.
- A name alone never removes a line as a road: OpenStreetMap lines go by their access tags, official lines by their motor-use fields.
