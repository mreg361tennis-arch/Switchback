from switchback_data import network


def test_loop_gets_a_side_trip_to_the_summit():
    # square loop 0-1-2-3-0 (400 m sides) with a 300 m dead-end path from node 2 up to a named peak
    d = 0.0036   # about 400 m in latitude
    nodes = [(-111.8, 34.86), (-111.8, 34.86 + d), (-111.8 + d, 34.86 + d), (-111.8 + d, 34.86), (-111.8 + d * 1.75, 34.86 + d)]
    E = [(0, 0, 400, 0, 1, 400.0), (0, 400, 800, 1, 2, 400.0), (1, 0, 400, 2, 3, 400.0), (1, 400, 800, 3, 0, 400.0),
         (2, 0, 300, 2, 4, 300.0)]
    net = {"nodes": nodes, "edges": E, "n_trails": 3}
    trails = [{"name": "Tea Cup Trail", "start": nodes[0]}, {"name": "Sugar Loaf Loop", "start": nodes[2]},
              {"name": "Sugar Loaf Summit Trail", "start": nodes[2]}]
    loop = {"steps": [(0, True), (1, True), (2, True), (3, True)], "start_node": 0, "name": "Tea Cup to Sugar Loaf Loop",
            "parts": ["Tea Cup Trail", "Sugar Loaf Loop"], "length": 1600.0, "stem": 0.0}
    out = network.add_summit_spurs([loop], trails, net, [((nodes[4][0], nodes[4][1] + 0.0003), "Sugar Loaf Summit")])
    assert len(out) == 1
    v = out[0]
    assert v["name"] == "Tea Cup to Sugar Loaf Loop with Sugar Loaf Summit"
    assert v["steps"] == [(0, True), (1, True), (4, True), (4, False), (2, True), (3, True)]
    assert v["length"] == 2200.0


def test_no_side_trip_without_a_named_summit_at_its_end():
    d = 0.0036
    nodes = [(-111.8, 34.86), (-111.8, 34.86 + d), (-111.8 + d, 34.86 + d), (-111.8 + d, 34.86), (-111.8 + d * 1.75, 34.86 + d)]
    E = [(0, 0, 400, 0, 1, 400.0), (0, 400, 800, 1, 2, 400.0), (1, 0, 400, 2, 3, 400.0), (1, 400, 800, 3, 0, 400.0),
         (2, 0, 300, 2, 4, 300.0)]
    net = {"nodes": nodes, "edges": E, "n_trails": 3}
    trails = [{"name": "A", "start": nodes[0]}, {"name": "B", "start": nodes[2]}, {"name": "C", "start": nodes[2]}]
    loop = {"steps": [(0, True), (1, True), (2, True), (3, True)], "start_node": 0, "name": "A to B Loop",
            "parts": ["A", "B"], "length": 1600.0, "stem": 0.0}
    assert network.add_summit_spurs([loop], trails, net, [((-111.7, 34.9), "Far Peak")]) == []
