import math
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from switchback_data.elevation import decode_terrarium, gain_loss, smooth
from switchback_data.geo import haversine_m, line_length_m, point_line_distance_m, resample, simplify_m
from switchback_data.stats import difficulty, shenandoah_rating, summarize
from switchback_data.stitch import build_pieces, route_for_piece
from switchback_data.trails import display_name, name_key, choose, Candidate

import numpy as np

LAT = 35.0
M = 1 / 111_320.0  # degrees of latitude per meter (approx)


def east(m):
    return m / (111_320.0 * math.cos(math.radians(LAT)))


def P(x_m, y_m, lon0=-111.5):
    return (lon0 + east(x_m), LAT + y_m * M)


def test_haversine_known():
    # 1 degree of latitude ~ 111.2 km
    d = haversine_m((0, 0), (0, 1))
    assert abs(d - 111_195) < 50


def test_resample_and_length():
    line = [P(0, 0), P(1000, 0)]
    pts, d = resample(line, 10)
    assert len(pts) == 101
    assert abs(d[-1] - line_length_m(line)) < 1e-6


def test_point_line_distance():
    line = [P(0, 0), P(1000, 0)]
    assert abs(point_line_distance_m(P(500, 50), line) - 50) < 1.0
    assert abs(point_line_distance_m(P(-30, 40), line) - 50) < 1.0


def test_simplify_keeps_corner():
    line = [P(0, 0), P(50, 0.1), P(100, 0), P(100, 100)]
    s = simplify_m(line, 1.0)
    assert len(s) == 3


def test_terrarium_decode():
    rgb = np.array([[[128, 0, 0]]], dtype=np.uint8)  # 128*256 - 32768 = 0
    assert decode_terrarium(rgb)[0, 0] == 0
    rgb = np.array([[[129, 44, 128]]], dtype=np.uint8)
    assert abs(decode_terrarium(rgb)[0, 0] - (256 + 44 + 0.5)) < 1e-9


def test_gain_loss_hysteresis():
    noisy = [100, 101, 100, 101, 100, 101]  # noise below threshold
    assert gain_loss(noisy, 2.0) == (0.0, 0.0)
    climb = [100, 110, 120, 115, 130]
    g, l = gain_loss(climb, 2.0)
    assert g == 35 and l == 5


def test_shenandoah():
    # 1000 ft x 2 x 5 mi = 10000 -> 100
    assert abs(shenandoah_rating(1000, 5) - 100) < 1e-9
    assert difficulty(0, 1000) == "easy"
    assert difficulty(800 / 3.28084, 5 * 1609.344) == "moderate"  # sqrt(8000)=89
    assert difficulty(3000 / 3.28084, 8 * 1609.344) == "hard"


def test_summarize_out_and_back_doubles():
    s = summarize(1000, 50, 10, "out_and_back")
    assert s["length_m"] == 2000 and s["gain_m"] == 60 and s["one_way_m"] == 1000
    s = summarize(1000, 50, 50, "loop")
    assert s["length_m"] == 1000 and s["gain_m"] == 50


def test_names():
    assert name_key("Devil's Bridge Trail") == name_key("DEVILS BRIDGE") == "devils bridge"
    assert name_key("Soldier Pass Trail #66") == "soldier pass"
    assert name_key("Island Trail") == "island"
    assert display_name("DEVILS BRIDGE") == "Devils Bridge Trail"
    assert display_name("Fay Canyon Trail") == "Fay Canyon Trail"
    assert display_name("RIM OF THE CANYON") == "Rim of the Canyon Trail"


def test_stitch_split_line_with_gap():
    a = [P(0, 0), P(300, 0)]
    b = [P(305, 0), P(600, 0)]          # within snap
    c = [P(640, 0), P(900, 0)]          # 40 m gap -> bridged
    pieces = build_pieces([b, a, c])
    assert len(pieces) == 1
    r = route_for_piece(pieces[0])
    assert r.kind == "out_and_back"
    assert abs(line_length_m(r.coords) - 900) < 5


def test_stitch_far_pieces_stay_separate():
    a = [P(0, 0), P(300, 0)]
    b = [P(2000, 0), P(2300, 0)]
    assert len(build_pieces([a, b])) == 2


def test_loop():
    sq = [P(0, 0), P(200, 0), P(200, 200), P(0, 200), P(0, 0)]
    pieces = build_pieces([sq[:3], sq[2:]])
    r = route_for_piece(pieces[0])
    assert r.closed and r.kind == "loop"
    assert abs(line_length_m(r.coords) - 800) < 5


def test_lollipop_walks_stem_twice_and_starts_at_trailhead():
    stem = [P(0, -300), P(0, 0)]
    loop = [P(0, 0), P(200, 0), P(200, 200), P(0, 200), P(0, 0)]
    pieces = build_pieces([stem, loop[:3], loop[2:]])
    r = route_for_piece(pieces[0], start_hints=[P(0, -320)])
    assert r.kind == "lollipop" and r.closed
    assert abs(line_length_m(r.coords) - (800 + 600)) < 5
    assert haversine_m(r.coords[0], P(0, -300)) < 1


def test_branching_takes_longest_and_orients_to_trailhead():
    trunk = [P(0, 0), P(0, 500)]
    b1 = [P(0, 500), P(-300, 800)]
    b2 = [P(0, 500), P(100, 550)]
    pieces = build_pieces([trunk, b1, b2])
    r = route_for_piece(pieces[0], start_hints=[P(0, -20)])
    assert r.kind == "out_and_back"
    assert haversine_m(r.coords[0], P(0, 0)) < 1
    assert line_length_m(r.coords) > 900


def test_choose_prefers_osm_when_complete():
    osm = build_pieces([[P(0, 0), P(1000, 0)]])[0]
    off = build_pieces([[P(0, 10), P(1100, 10)]])[0]
    cands = [Candidate("x", "X Trail", "osm", osm, {}), Candidate("x", "X Trail", "usfs", off, {"trail_no": "1"})]
    out = choose(cands)
    assert len(out) == 1 and out[0].source == "osm" and out[0].meta.get("trail_no") == "1"


def test_choose_prefers_official_when_osm_partial():
    osm = build_pieces([[P(0, 0), P(300, 0)]])[0]
    off = build_pieces([[P(0, 10), P(1100, 10)]])[0]
    out = choose([Candidate("x", "X Trail", "osm", osm, {}), Candidate("x", "X", "nps", off, {})])
    assert out[0].source == "nps" and out[0].name == "X Trail"


def test_lollipop_drawn_as_one_way():
    # one OSM way: down the stem, around the loop, ending back on its own stem
    way = [P(0, -300), P(0, -100), P(0, 0), P(200, 0), P(200, 200), P(0, 200), P(0, 0)]
    pieces = build_pieces([way])
    r = route_for_piece(pieces[0], start_hints=[P(0, -310)])
    assert r.kind == "lollipop" and r.closed
    assert abs(line_length_m(r.coords) - (2 * 300 + 800)) < 5


def test_t_junction_spur():
    main = [P(0, 0), P(500, 0), P(1000, 0)]
    spur = [P(500, 0), P(500, 300)]
    pieces = build_pieces([main, spur])
    assert len(pieces) == 1 and len(pieces[0].edges) == 3


def test_median_filter_removes_spike():
    from switchback_data.elevation import median_filter
    assert median_filter([10, 10, 50, 10, 10], 3) == [10, 10, 10, 10, 10]


def test_locality():
    from switchback_data.trails import locality
    places = [(P(0, 0), "Sedona", "town"), (P(30000, 30000), "Flagstaff", "city")]
    assert locality(P(1000, 500), places) == "near Sedona"
    s = locality(P(0, 16000), places)
    assert s == "10 mi N of Sedona", s


def test_steep_short_trail_is_not_easy_and_tobler_time():
    from switchback_data.stats import summarize, tobler_minutes
    # Island-like: down 56 m over 250 m, flat 800 m loop, back up 56 m over 250 m
    d = [i * 10.0 for i in range(131)]
    e = [2040 - min(i, 25) * 56 / 25 + max(0, i - 105) * 56 / 25 for i in range(131)]
    s = summarize(1300, 56, 56, "loop", d, e)
    assert s["difficulty"] == "moderate", s
    assert s["max_grade"] > 0.2
    assert 20 < s["minutes"] < 40, s
    # flat 5 km at Tobler's ~5 km/h on the flat
    assert abs(tobler_minutes([0, 5000], [100, 100]) - 59.6) < 1


def _ll(points_m, lat0=35.0, lon0=-111.8):
    kx = 111_320.0 * math.cos(math.radians(lat0)); ky = 110_540.0
    return [(lon0 + x / kx, lat0 + y / ky) for x, y in points_m]


def test_junctions_turns_and_names():
    from switchback_data import junctions as jn
    proj = jn.Projector(35.0)
    # route goes east 250 m, then turns north (left) for 250 m; Rim Trail carries on east
    route = _ll([(0, 0), (250, 0), (250, 250)])
    rim = proj(_ll([(250, 0), (500, 0)]))
    # Tea Cup Trail crosses the northbound leg at y=150
    tea = proj(_ll([(150, 150), (350, 150)]))
    js = jn.junctions_for(route, [("Rim Trail", rim), ("Tea Cup Trail", tea)], proj)
    assert len(js) == 2, js
    (a1, t1, n1), (a2, t2, n2) = js
    assert abs(a1 - 250) < 15 and t1 < -60 and n1 == "Rim Trail"
    assert abs(a2 - 400) < 15 and abs(t2) < 20 and n2 == "Tea Cup Trail"


def test_junctions_lollipop_meets_itself():
    from switchback_data import junctions as jn
    proj = jn.Projector(35.0)
    # 200 m stem north, then a square loop of 4 x 200 m, then back down the stem
    pts = [(0, 0), (0, 200), (100, 200), (100, 400), (-100, 400), (-100, 200), (0, 200), (0, 0)]
    js = jn.junctions_for(_ll(pts), [], proj)
    alongs = [j[0] for j in js]
    turns = {round(j[0], -2): j[1] for j in js}
    assert turns[200] > 60 and turns[1000] > 60, js  # right into the loop, right again onto the stem
    assert any(abs(a - 200) < 20 for a in alongs), js            # entering the loop
    assert any(abs(a - 1000) < 20 for a in alongs), js           # leaving it for the stem


def test_dedupe_merges_misspelled_copy_but_keeps_partial_overlap():
    from switchback_data import dedupe
    lat = 34.88
    k = 111_320 * math.cos(math.radians(lat))
    line = [(-111.78 + i * 50 / k, lat + (i % 3) * 5 / 110_540) for i in range(40)]
    a = {"id": "a", "name": "Soldier Pass Trail", "start": list(line[0]), "coords": line, "official": {"official_source": "usfs"}}
    b = {"id": "b", "name": "Solider Pass Trail", "start": list(line[0]), "coords": [(x + 3 / k, y) for x, y in line], "official": {}}
    spur = {"id": "c", "name": "Soldier Pass Spur", "start": list(line[0]), "coords": line[:15], "official": {}}
    other = {"id": "d", "name": "Soldier Pass Road", "start": [-111.7, 34.9], "coords": [(-111.7, 34.9), (-111.69, 34.9)], "official": {}}
    kept, aliases, merged = dedupe.dedupe([b, a, spur, other])
    names = sorted(t["name"] for t in kept)
    assert names == ["Soldier Pass Road", "Soldier Pass Spur", "Soldier Pass Trail"]
    assert aliases == {"b": "a"}
    assert next(t for t in kept if t["id"] == "a")["aka"] == ["Solider Pass Trail"]


def _t(name, coords):
    from switchback_data.geo import line_length_m
    return {"name": name, "id": name.lower().replace(" ", "-"), "coords": coords, "start": coords[0],
            "length_m": line_length_m(coords)}


def test_network_loop_from_two_trails_named_with_to():
    from switchback_data import network
    lat = 34.88
    a = _t("Ridge Trail", [(-111.80, lat), (-111.788, lat), (-111.788, lat + 0.009)])
    b = _t("Canyon Trail", [(-111.788, lat + 0.009), (-111.80, lat + 0.009), (-111.80, lat + 0.0001)])
    net = network.build([a, b], [])
    loops = network.find_loops([a, b], net, trailheads=[(-111.80, lat)])
    assert loops, "no loop found"
    lp = loops[0]
    assert lp["name"] in ("Ridge to Canyon Loop", "Canyon to Ridge Loop")
    assert 3500 < lp["length"] < 4500
    assert lp["stem"] < 50


def test_unnamed_link_closes_loop_and_is_not_named():
    from switchback_data import network
    lat = 34.88
    a = _t("Ridge Trail", [(-111.80, lat), (-111.788, lat), (-111.788, lat + 0.009)])
    b = _t("Canyon Trail", [(-111.788, lat + 0.009), (-111.80, lat + 0.009), (-111.80, lat + 0.003)])
    gap = [(-111.80, lat + 0.003), (-111.80, lat + 0.0001)]          # ~320 m unnamed path
    links = network.useful_connectors([a, b], [gap])
    assert len(links) == 1
    net = network.build([a, b], links)
    loops = network.find_loops([a, b], net)
    assert loops and "Loop" in loops[0]["name"] and loops[0]["name"].count(" to ") == 1
def test_landmarks_and_parking():
    from switchback_data import extras
    # route due east 1 km at Sedona latitude
    lat = 34.87
    lon0 = -111.80
    dlon = 1000 / (111_320 * math.cos(math.radians(lat)))
    route = [(lon0, lat), (lon0 + dlon / 2, lat), (lon0 + dlon, lat)]
    off = 50 / 110_540  # 50 m north
    far = 600 / 110_540
    cands = [((lon0 + dlon * 0.75, lat + off), "Overlook", "viewpoint"),
             ((lon0 + dlon * 0.25, lat + off), None, "spring"),
             ((lon0 + dlon * 0.5, lat + far), "Far Peak", "peak"),
             ((lon0 + dlon * 0.252, lat + off), None, "spring")]  # duplicate spring
    trails = [{"start": [lon0, lat], "coords": route, "_raw": route}]
    extras.add_landmarks(trails, cands)
    got = trails[0]["landmarks"]
    assert [r[1] for r in got] == ["spring", "viewpoint"]
    assert abs(got[0][0] - 250) < 5 and abs(got[1][0] - 750) < 5
    extras.add_parking(trails, [((lon0 - 0.003, lat), "Lot A"), ((lon0 - 0.02, lat), "Lot B")])
    assert trails[0]["parking"]["name"] == "Lot A" and 250 < trails[0]["parking"]["dist_m"] < 300
    extras.add_parking(trails, [((lon0 - 0.02, lat), "Lot B")])
    assert trails[0]["parking"] is None


def test_roads_open_to_vehicles_are_not_trails():
    from switchback_data.osm import open_to_vehicles
    assert open_to_vehicles({"highway": "track", "name": "Schnebly Hill Road (High Profile Vehicles Only)"})
    assert open_to_vehicles({"highway": "track", "name": "FR 9004K"})
    assert not open_to_vehicles({"highway": "track", "name": "Old Jim Thompson Road", "motor_vehicle": "no"})
    assert not open_to_vehicles({"highway": "track", "name": "Rocky Road Trail"})   # borderline: kept
    assert open_to_vehicles({"highway": "track", "name": "Broken Arrow Trail", "4wd_only": "yes"})
    assert open_to_vehicles({"highway": "track", "name": "Diamondback Gulch Trail", "motor_vehicle": "yes"})
    # "jeep" alone doesn't make a road (Jan 1 2027): a track named trail with no tags either way stays, borderline
    assert not open_to_vehicles({"highway": "track", "name": "Jeep Trail 9"})
    assert open_to_vehicles({"highway": "track", "name": "Jeep Trail 9", "4wd_only": "yes"})
    assert not open_to_vehicles({"highway": "track", "name": "Some Road"}, in_hiking_route=True)
    assert not open_to_vehicles({"highway": "path", "name": "Soldier Pass Trail"})
    assert not open_to_vehicles({"highway": "track", "name": "Lower Road", "foot": "designated"})


def test_loop_with_spurs_is_walked_as_a_loop():
    # a 2 km loop with two short spurs, started from the end of one spur (the trailhead)
    lat0, lon0 = 38.6, -90.7
    k = 111_320 * math.cos(math.radians(lat0))
    P = lambda x, y: (lon0 + x / k, lat0 + y / 110_540)
    loop = [P(0, 0), P(500, 0), P(500, 500), P(0, 500), P(0, 0)]
    spur1 = [P(0, 0), P(-150, 0)]            # from the trailhead
    spur2 = [P(500, 500), P(600, 620)]        # to a viewpoint
    pieces = build_pieces([loop, spur1, spur2])
    assert len(pieces) == 1
    r = route_for_piece(pieces[0], start_hints=[P(-150, 0)])
    assert r.kind in ("loop", "lollipop") and r.closed
    L = line_length_m(r.coords)
    assert 2000 + 2 * 150 - 30 < L < 2000 + 2 * 150 + 30
    assert haversine_m(r.coords[0], P(-150, 0)) < 20


def test_area_kind_campgrounds_and_mesas():
    from switchback_data.osm import area_kind, landmark_kind
    assert area_kind({"name": "Havasupai Gardens Campground", "tourism": "camp_site"}) == "camp"
    assert area_kind({"name": "Horseshoe Mesa", "natural": "plateau"}) == "plateau"
    assert area_kind({"tourism": "camp_site"}) is None          # unnamed: not a place
    assert landmark_kind({"name": "Horseshoe Mesa", "natural": "plateau"}) is None   # never a trail landmark


def test_gnis_parse_keeps_hike_places():
    from switchback_data.gnis import parse
    txt = ("\ufefffeature_id|feature_name|feature_class|prim_lat_dec|prim_long_dec\n"
           "1|Havasupai Gardens|Flat|36.0789394|-112.126628\n"
           "2|Horseshoe Mesa|Summit|36.0240409|-111.975769\n"
           "3|Some Town|Populated Place|36.0|-112.0\n"
           "4|Nowhere|Summit||\n"
           "5|Old Mill (historical)|Summit|36.0|-112.0\n"
           "6|Alfa Fia Tank|Reservoir|36.0|-112.0\n")
    got = parse(txt)
    assert [p[0] for p in got] == ["Havasupai Gardens", "Horseshoe Mesa", "Alfa Fia Tank"]
    assert got[0][4] == "1"
    from switchback_data.gnis import kind_for
    assert kind_for("Reservoir", "Alfa Fia Tank") == "tank" and kind_for("Reservoir", "Nims Lake") == "lake"
    assert kind_for("Valley", "Rhyolite Canyon") == "canyon"


def test_closed_areas_a_named_trail_runs_into_are_dropped_tribal_kept():
    from switchback_data.padus import keep_open_trails
    sq = [[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]
    far = [[5, 5], [6, 5], [6, 6], [5, 6], [5, 5]]
    areas = [{"name": "River Access", "kind": "closed", "rings": [sq]},
             {"name": "Reservation", "kind": "tribal", "rings": [sq]},
             {"name": "Private Ranch", "kind": "closed", "rings": [far]}]
    trails = [{"name": "Hamburg Trail", "source": "osm", "coords": [[-0.5, 0.5], [0.5, 0.5]]}]
    assert [a["name"] for a in keep_open_trails(areas, trails)] == ["Reservation", "Private Ranch"]


def test_road_named_lines_go_by_tags_and_length():
    from switchback_data import osm
    # an untagged track with a road's name is a road, even with "Trail" earlier in the name
    assert osm.open_to_vehicles({"highway": "track", "name": "Honeymoon Trail Road"})
    assert not osm.open_to_vehicles({"highway": "track", "name": "Bear Canyon Trail"})
    # a closed old road stays a trail; an open one is a road
    assert osm.road_line({"highway": "track", "name": "Adams Well Road", "motor_vehicle": "no"}, False, 2000) is None
    assert osm.road_line({"highway": "path", "name": "Old Chloride Road", "ohv": "yes"}, False, 1000) == "road open to vehicles"
    # a hiking route that walks a road-named track: listed under the route, not as a trail of its own
    assert osm.road_line({"highway": "track", "name": "Aravaipa Canyon Road"}, True, 7900) == "road walk on a hiking route"
    # a short path named for a street is a link between streets; a long one with no motor tags stays
    assert osm.road_line({"highway": "footway", "name": "Aries Court"}, False, 98) == "short link between streets"
    assert osm.road_line({"highway": "path", "name": "Pine Canyon Road"}, False, 2300) is None
    # the name alone never decides: no road word, nothing happens
    assert osm.road_line({"highway": "path", "name": "Jeep Trail"}, False, 50) is None


def test_a_path_beside_a_road_is_not_listed():
    from switchback_data import osm
    d = osm.OsmData()
    road = [(-111.0, 34.0), (-111.0, 34.01)]
    side = [(-111.00012, 34.0), (-111.00012, 34.01)]      # about 11 m east of the road, all the way
    away = [(-111.002, 34.0), (-111.002, 34.01)]          # about 180 m away
    d.vehicle_ways.append(road)
    side2 = [(-110.99988, 34.0), (-110.99988, 34.01)]     # on the other side, as close
    for n, c in (("North 56th Street", side), ("Riverfront Trail", side2), ("Canyon Trail", away)):
        d.named_ways[n].append(c); d.way_info[n].append(({}, 1100)); d.roadside_candidates.append(([n], c))
    osm.drop_roadside(d)
    # a sidewalk named for its street goes; a named trail beside the road stays, and one away from it too
    assert "North 56th Street" not in d.named_ways
    assert "Riverfront Trail" in d.named_ways and "Canyon Trail" in d.named_ways
    assert [n for n, _ in d.roadside] == ["North 56th Street"]


def test_a_path_named_as_a_path_is_not_a_road_by_its_ending():
    from switchback_data import osm
    assert not osm.road_named({"highway": "cycleway", "name": "lago cycle path-two way"})
    assert osm.road_named({"highway": "path", "name": "Arizona Trail Road"})
    assert osm.road_named({"highway": "path", "name": "Old Path Road"})
    assert osm.road_named({"highway": "track", "name": "Honeymoon Trail Road"})
    assert osm.road_named({"highway": "footway", "name": "North 56th Street"})


def test_numbered_roads_codes_and_kind_names():
    from switchback_data import osm
    for n in ("Forest Road 783", "County Road 274", "FR 783", "FS 606", "CR 274", "NFSR 3120"):
        assert osm.road_named({"highway": "track", "name": n}), n
    for n in ("Route 66 Trail", "White Connector 1", "101 Trail", "Bluff Spur"):
        assert not osm.road_named({"highway": "path", "name": n}), n
    for n in ("606", "606A", "147C", "10 & 11", "Unnamed Trail", "Connector", "Spur", "Informal Connector",
              "Parking Access", "Area Access Trail"):
        assert osm.not_a_name(n), n
    for n in ("101 Trail", "152 Trail", "White Connector 1", "Bluff Spur", "Lake Access Trail", "Spur Cross Trail"):
        assert not osm.not_a_name(n), n


def test_state_outline_from_poly(tmp_path, monkeypatch):
    from switchback_data import sources
    (tmp_path / "osm").mkdir()
    (tmp_path / "osm" / "testland.poly").write_text("testland\n1\n 0 0\n 2 0\n 2 2\n 0 2\nEND\n!2\n 0.5 0.5\n 1 0.5\n 1 1\nEND\nEND\n")
    s = sources.state_shape(str(tmp_path), "https://example.invalid/testland-latest.osm.pbf")
    from shapely.geometry import Point
    assert s.contains(Point(1.5, 1.5)) and not s.contains(Point(3, 3)) and not s.contains(Point(0.8, 0.6))
