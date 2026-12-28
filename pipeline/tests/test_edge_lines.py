"""Trails from a neighbouring square join this square's network only where no line of ours already runs."""
from switchback_data import network


def _t(name, coords, scale=1.0):
    return {"name": name, "start": coords[0], "coords": coords, "len_scale": scale}


def test_an_overlapping_long_route_adds_only_what_ours_leave_out():
    ours = [[(-112.0, 36.0), (-112.0, 36.01)]]                      # about 1.1 km north
    long_route = _t("Long Route", [(-112.0, 35.99), (-112.0, 36.01)], 1.07)   # runs over ours, plus 1.1 km south
    local = _t("Side Trail", [(-112.0, 36.005), (-111.99, 36.005)])       # leaves ours eastward
    out = network.edge_lines([long_route, local], ours)
    names = [n for n, _, _ in out]
    assert names.count("Side Trail") == 1 and names.count("Long Route") == 1
    lr = next(c for n, c, _ in out if n == "Long Route")
    assert max(lat for _, lat in lr) < 36.0                           # only the part south of ours
    assert next(sc for n, _, sc in out if n == "Long Route") == 1.07  # keeps its slope length


def test_nothing_to_add_when_ours_cover_it():
    ours = [[(-112.0, 36.0), (-112.0, 36.01)]]
    assert network.edge_lines([_t("Same", [(-112.0, 36.0), (-112.0, 36.01)])], ours) == []
