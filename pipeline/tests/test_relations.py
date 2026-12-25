from switchback_data import relations
from switchback_data.osm import _Relations, relation_records


def _rel(rid, kind, name, members, **kw):
    r = {"id": rid, "type": kind, "name": name, "ref": "", "aka": [], "from": "", "to": "", "via": "",
         "roundtrip": "", "network": "", "osmc": "", "members": members}
    r.update(kw)
    return r


def test_nested_routes_are_opened_in_order():
    h = _Relations.__new__(_Relations)
    h.rels = {1: _rel(1, "superroute", "Big Loop", [("r", 2, ""), ("w", 30, ""), ("r", 3, "")]),
              2: _rel(2, "route", "Stage A", [("w", 10, ""), ("w", 11, "alternative"), ("w", 12, "")]),
              3: _rel(3, "route", "Stage B", [("w", 40, ""), ("r", 1, "")])}   # a loop back to 1 stops there
    flat = h.flatten()
    assert flat[1] == [10, 12, 30, 40]
    assert flat[2] == [10, 12]
    assert h.way_routes[10] == ["Stage A"]          # a superroute's name isn't a trail name


def test_records_keep_members_and_ends():
    rels = {5: _rel(5, "route", "Brins Mesa Loop", [("w", 1, ""), ("w", 2, "")], **{"from": "Soldier Pass Trailhead", "to": "Brins Mesa"})}
    lines = {1: [(0.0, 0.0), (0.001, 0.0)], 2: [(0.003, 0.0), (0.001, 0.0)]}   # second way drawn backwards
    recs = relation_records(rels, {5: [1, 2]}, lines, {1: "Soldier Pass Trail", 2: "Brins Mesa Trail"})
    assert recs[0]["members"] == ["Soldier Pass Trail", "Brins Mesa Trail"]
    out = relations.records(recs, lambda c: True)
    assert out[0]["line"][-1] == [0.003, 0.0] and out[0]["gapM"] == 0
    assert 300 < out[0]["lengthM"] < 360
    ends = relations.end_places(out)
    assert ends == [((0.0, 0.0), "Soldier Pass Trailhead", "named"), ((0.003, 0.0), "Brins Mesa", "named")]


def test_first_way_turned_round_when_drawn_backwards():
    line, gap = relations.stitch([[(0.001, 0.0), (0.0, 0.0)], [(0.001, 0.0), (0.002, 0.0)]])
    assert line[0] == (0.0, 0.0) and line[-1] == (0.002, 0.0) and gap == 0


def test_way_names_go_in_aka():
    trails = [{"name": "Tea Cup Trail", "source": "osm"}, {"name": "X", "source": "combo"}]
    assert relations.add_way_names(trails, {"Tea Cup Trail": {"Teacup Trail"}, "X": {"Y"}}) == 1
    assert trails[0]["aka"] == ["Teacup Trail"] and "aka" not in trails[1]


def test_crossing_into_a_park():
    from shapely.geometry import Polygon
    from switchback_data import parkinfo
    park = {"name": "Red Rock State Park", "id": "p1", "geom": Polygon([(0.01, -0.01), (0.03, -0.01), (0.03, 0.01), (0.01, 0.01)])}
    t = {"coords": [(0.0, 0.0), (0.02, 0.0)], "one_way_m": 2000}
    c = parkinfo.crossings(t, [park])
    assert len(c) == 1 and c[0]["park"] == "Red Rock State Park" and abs(c[0]["along"] - 1000) < 5
    inside = {"coords": [(0.02, 0.0), (0.025, 0.0)], "one_way_m": 500}
    assert parkinfo.crossings(inside, [park]) == []


def test_fee_text_is_cleaned():
    from switchback_data import parkinfo
    assert parkinfo._short("<p>Day use  $5</p>") == "Day use $5"


def test_land_manager_at_trail_start():
    from shapely.geometry import Polygon
    from switchback_data import padus
    big = {"geom": Polygon([(0, 0), (1, 0), (1, 1), (0, 1)]), "manager": "Forest Service", "type": "Federal",
           "designation": "National Forest", "unit": "Test NF", "access": "Open"}
    small = {"geom": Polygon([(0.1, 0.1), (0.2, 0.1), (0.2, 0.2), (0.1, 0.2)]), "manager": "National Park Service",
             "type": "Federal", "designation": "National Monument", "unit": "Test NM", "access": "Open"}
    ts = [{"start": (0.15, 0.15)}, {"start": (0.5, 0.5)}, {"start": (2, 2)}]
    padus.assign(ts, [big, small])
    assert ts[0]["land"]["manager"] == "National Park Service"
    assert ts[1]["land"]["unit"] == "Test NF"
    assert ts[2]["land"] == {"unknown": True, "source": padus.SOURCE}
