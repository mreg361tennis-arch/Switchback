from switchback_data.trails import fold_covered_extras


def _t(name, src, coords):
    return {"name": name, "source": src, "coords": coords}


def test_layer_line_on_our_trail_becomes_other_name():
    ours = _t("Rim Trail", "osm", [(-111.0, 35.0), (-111.0, 35.01)])
    same = _t("FS 12 Trail", "usgs", [(-111.00005, 35.0005), (-111.00005, 35.0095)])
    new = _t("Canyon Trail", "usgs", [(-111.02, 35.0), (-111.02, 35.01)])
    kept, folded = fold_covered_extras([ours, same, new], ["usgs"])
    assert [t["name"] for t in kept] == ["Rim Trail", "Canyon Trail"]
    assert ours["aka"] == ["FS 12 Trail"]
    assert folded == [("FS 12 Trail", "Rim Trail")]


def test_partly_covered_line_stays():
    ours = _t("Rim Trail", "osm", [(-111.0, 35.0), (-111.0, 35.005)])
    longer = _t("Long Trail", "mosec", [(-111.0, 35.0), (-111.0, 35.012)])
    kept, folded = fold_covered_extras([ours, longer], ["mosec"])
    assert len(kept) == 2 and not folded and "aka" not in ours


def test_no_extra_layers_changes_nothing():
    ours = _t("Rim Trail", "osm", [(-111.0, 35.0), (-111.0, 35.01)])
    kept, folded = fold_covered_extras([ours], [])
    assert kept == [ours] and folded == []


def test_lone_loop_keeps_its_edges_in_the_network():
    from switchback_data import network
    ring = [(-90.65, 38.55), (-90.64, 38.55), (-90.64, 38.56), (-90.65, 38.56), (-90.65, 38.55)]
    net = network.build([{"name": "Loop", "start": ring[0], "coords": ring}])
    assert len([e for e in net["edges"] if e[0] == 0]) == 2
    assert 3900 < sum(e[5] for e in net["edges"]) < 4050
