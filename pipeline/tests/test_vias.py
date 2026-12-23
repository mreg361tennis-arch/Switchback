from switchback_data import vias

LAT, LON = 1 / 110_540, 1 / 91_300


def at(east, north):
    return (-111.8 + east * LON, 34.82 + north * LAT)


def test_routes_to_a_landmark_come_from_different_sides_and_are_named_by_the_approach():
    # landmark at node 0; its own trail goes 500 m south to a junction (1) and 900 m east to a trailhead (3);
    # Baldwin runs 2000 m west from the junction to a road end (2); a car park (4) sits 200 m past that end
    nodes = [at(0, 0), at(0, -500), at(-2000, -500), at(900, 0), at(-2200, -500)]
    E = [(0, 0, 500, 0, 1, 500.0), (1, 0, 2000, 1, 2, 2000.0), (0, 500, 1400, 0, 3, 900.0), (2, 0, 200, 2, 4, 200.0)]
    net = {"nodes": [list(n) for n in nodes], "edges": E, "n_trails": 3}
    trails = [{"name": "Cathedral Rock Trail", "start": nodes[1], "coords": [nodes[1], nodes[0]]},
              {"name": "Baldwin Trail", "start": nodes[1], "coords": [nodes[1], nodes[2]]},
              {"name": "Templeton Trail", "start": nodes[2], "coords": [nodes[2], nodes[4]]}]
    starts = {3: ("trailhead", "Cathedral Rock Trailhead"), 2: ("road", ""), 4: ("parking", "")}
    out = vias.find(trails, net, [(nodes[0], "Cathedral Rock", "peak")], starts, {"peak": 300}, log=lambda *a: None)
    names = [v["name"] for v in out]
    assert names[0] == "Cathedral Rock from Cathedral Rock Trailhead"
    assert len(out) == 2                      # the two western starts are 200 m apart: one is enough
    assert out[1]["name"] == "Cathedral Rock via Baldwin"
    assert out[1]["parts"][:2] in (["Templeton Trail", "Baldwin Trail"], ["Baldwin Trail", "Cathedral Rock Trail"])


def test_a_trail_from_its_own_start_is_not_suggested_again():
    nodes = [at(0, 0), at(0, -1500)]
    net = {"nodes": [list(n) for n in nodes], "edges": [(0, 0, 1500, 0, 1, 1500.0)], "n_trails": 1}
    trails = [{"name": "Devils Bridge Trail", "start": nodes[1], "coords": [nodes[1], nodes[0]]}]
    out = vias.find(trails, net, [(nodes[0], "Devils Bridge", "arch")], {1: ("trailhead", "Devils Bridge Trailhead")},
                    {"arch": 300}, log=lambda *a: None)
    assert out == []


def test_a_crossing_counts_as_wet_only_where_no_bridge_is_mapped():
    from switchback_data import network
    a, b = at(0, -300), at(0, 300)
    net = network.build([{"name": "Templeton Trail", "start": a, "coords": [a, b]}])
    creek = [("Oak Creek", [at(-500, 0), at(500, 0)])]
    assert list(vias.wet_edges(net, creek, [], []).values()) == [("Oak Creek", False)]
    assert vias.wet_edges(net, creek, [[at(0, -10), at(0, 10)]], []) == {}
    assert list(vias.wet_edges(net, creek, [], [at(0, 0)]).values()) == [("Oak Creek", True)]
