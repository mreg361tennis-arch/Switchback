import math

from switchback_data import keep_ids


def line(x0, y0, pts):
    """Metres east/north from a point near Sedona to lon/lat."""
    lat0 = 34.87
    return [[-111.76 + (x0 + x) / (111_320.0 * math.cos(math.radians(lat0))), lat0 + (y0 + y) / 110_540.0] for x, y in pts]


def rec(i, src, coords, name="X"):
    L = sum(math.dist((a[0] * 91_300, a[1] * 110_540), (b[0] * 91_300, b[1] * 110_540)) for a, b in zip(coords, coords[1:]))
    return {"id": i, "source": src, "key": name.lower(), "name": name, "coords": coords, "start": coords[0], "length_m": L}


SQUARE = [(0, 0), (800, 0), (800, 800), (0, 800), (0, 0)]


def test_same_loop_keeps_its_id_after_a_renumbering():
    old = [rec("loop-a", "combo", line(0, 0, SQUARE)), rec("loop-b", "combo", line(3000, 0, SQUARE))]
    new = [rec("loop-z", "combo", line(5, 5, SQUARE)), rec("loop-a", "combo", line(3004, 0, SQUARE))]
    aliases = {}
    keep_ids.apply(new, old, aliases)
    assert [t["id"] for t in new] == ["loop-a", "loop-b"]


def test_the_other_way_round_is_another_listing():
    old = [rec("loop-a", "combo", line(0, 0, SQUARE))]
    new = [rec("loop-x", "combo", line(0, 0, list(reversed(SQUARE))))]
    keep_ids.apply(new, old, {})
    assert new[0]["id"] == "loop-x"


def test_an_old_id_never_opens_a_different_hike():
    old = [rec("loop-a", "combo", line(0, 0, SQUARE))]
    # the network changed: the id loop-a now comes out for a loop somewhere else
    new = [rec("loop-a", "combo", line(9000, 0, SQUARE))]
    keep_ids.apply(new, old, {})
    assert new[0]["id"] != "loop-a"


def test_references_follow_the_rename():
    old = [rec("loop-a", "combo", line(0, 0, SQUARE))]
    spur = rec("loop-s", "combo", line(0, 0, SQUARE[:3] + [(0, 0)]))
    spur["combo"] = {"spur_of": "loop-q"}
    new = [rec("loop-q", "combo", line(2, 2, SQUARE)), spur]
    aliases = {"loop-old": "loop-q"}
    net = {"edges": [["loop-q", 0, 1, 0, 1, 1]]}
    keep_ids.apply(new, old, aliases, network_out=net, old_aliases={"loop-older": "loop-a"})
    assert new[0]["id"] == "loop-a" and spur["combo"]["spur_of"] == "loop-a"
    assert aliases["loop-old"] == "loop-a" and aliases["loop-older"] == "loop-a"
    assert net["edges"][0][0] == "loop-a"


def test_a_trail_keeps_its_id_only_under_its_name():
    path = [(0, 0), (1500, 200)]
    old = [rec("t1", "osm", line(0, 0, path), "Brins Mesa")]
    new = [rec("t9", "osm", line(3, 0, path), "Brins Mesa"), rec("t1", "osm", line(0, 0, path), "Other")]
    keep_ids.apply(new, old, {})
    assert new[0]["id"] == "t1" and new[1]["id"] != "t1"


def test_a_longer_route_is_another_listing():
    old = [rec("via-a", "via", line(0, 0, [(0, 0), (2000, 0)]))]
    new = [rec("via-b", "via", line(0, 0, [(0, 0), (2000, 0), (2000, 900)]))]
    keep_ids.apply(new, old, {})
    assert new[0]["id"] == "via-b"
