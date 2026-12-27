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


def test_trail_pieces_left_out_of_the_walking_line_join_the_network():
    from switchback_data import network
    main = [(-111.95, 33.88), (-111.95, 33.885)]
    branch = [(-111.95, 33.883), (-111.945, 33.883)]          # about 460 m off the main line
    t = {"name": "Dragonfly Trail", "source": "osm", "start": main[0], "coords": main, "display": [main, branch]}
    ps = network.trail_pieces([t])
    assert len(ps) == 1 and ps[0][0] == "Dragonfly Trail"
    assert 400 < sum(network.haversine_m(a, b) for a, b in zip(ps[0][1], ps[0][1][1:])) < 480


def test_road_link_from_a_trailhead_no_path_reaches():
    from switchback_data import network
    trail = [(-111.95, 33.89), (-111.95, 33.895)]
    road = [(-111.96, 33.888), (-111.95, 33.888), (-111.94, 33.888)]   # passes 220 m south of the trail's start
    th = (-111.9515, 33.8881)
    links = network.road_links([trail], [th], [road])
    assert len(links) == 0          # the road never comes within 25 m of the trail
    road2 = [(-111.9515, 33.888), (-111.9515, 33.890), (-111.95, 33.890)]  # runs north, then east onto the trail
    links = network.road_links([trail], [th], [road2])
    assert len(links) == 1
    L = sum(network.haversine_m(a, b) for a, b in zip(links[0], links[0][1:]))
    assert 250 < L < 400
    assert network.haversine_m(links[0][0], th) < 30


def test_road_link_between_two_trailheads_on_one_road():
    from switchback_data import network
    trail = [(-111.90, 33.90), (-111.90, 33.905)]           # far away: no trailhead-to-trail link
    road = [(-111.96, 33.888), (-111.95, 33.888), (-111.94, 33.888)]
    a, b = (-111.952, 33.8881), (-111.9475, 33.8879)         # about 415 m apart, both on the road
    links = network.road_links([trail], [a, b], [road])
    assert len(links) == 1
    L = sum(network.haversine_m(p, q) for p, q in zip(links[0], links[0][1:]))
    assert 380 < L < 450


def test_road_link_ends_on_the_trail_it_meets():
    from switchback_data import network
    trail = [(-111.95, 33.89), (-111.95, 33.895)]
    road = [(-111.9515, 33.8900), (-111.9515, 33.8915), (-111.9502, 33.8915)]   # stops about 18 m short of the trail
    links = network.road_links([trail], [(-111.9515, 33.8901)], [road])
    assert len(links) == 1
    assert abs(links[0][-1][0] - (-111.95)) < 1e-6           # its last point lies on the trail line


def test_long_section_measured_inside_the_area_only():
    # a section that runs far beyond the area: inside it lies on our trail, so it is folded
    ours = {"name": "Ozark Trail", "source": "osm", "coords": [[-91.0, 37.0], [-90.99, 37.0]], "start": [-91.0, 37.0]}
    sec = {"name": "Current River Section Trail", "source": "mosec",
           "coords": [[-91.0, 37.0], [-90.99, 37.0], [-90.9, 37.1], [-90.8, 37.2]], "start": [-91.0, 37.0]}
    keep, folded = fold_covered_extras([ours, sec], ["mosec"])
    assert sec in keep
    keep, folded = fold_covered_extras([ours, sec], ["mosec"], bbox=[-91.01, 36.99, -90.9895, 37.01])
    assert sec not in keep and folded == [("Current River Section Trail", "Ozark Trail")]


def test_extra_names_kept_only_when_real_hiking_names():
    from switchback_data.trails import extra_name_ok
    for n in ["6620e1 Trail", "Lh4005d Trail", "4455aa Trail", "Untitled Path", "Slough Log Rd Trail", "Schoolhouse Hunting Trail"]:
        assert not extra_name_ok(n), n
    for n in ["Katy Trail", "River's Edge Trail", "Child's Mountain Trail", "Fire Wave/ Seven Wonders Loop", "ADA Trail"]:
        assert extra_name_ok(n), n


def test_approved_merge_below_seventy_percent():
    ours = {"name": "Riverside Trail", "source": "osm", "coords": [[-90.2, 38.8], [-90.19, 38.8]], "start": [-90.2, 38.8]}
    edge = {"name": "River's Edge Trail", "source": "usgs",
            "coords": [[-90.2, 38.8], [-90.19, 38.8], [-90.19, 38.806]], "start": [-90.2, 38.8]}
    keep, folded = fold_covered_extras([ours, edge], ["usgs"])
    assert edge not in keep and folded == [("River's Edge Trail", "Riverside Trail")]
    assert "River's Edge Trail" in ours["aka"]
