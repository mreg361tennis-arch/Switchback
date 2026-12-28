from switchback_data.trails import Candidate, choose, close_named_loops, _pieces, name_key


def cand(name, source, segs):
    return _pieces(name_key(name), name, source, segs, {})[0]


def test_loop_closed_by_piece_carrying_its_name():
    # a 2 km horseshoe whose ends stand 170 m apart; the gap is mapped under a longer name
    loop = cand("Shut-Ins Trail", "osm", [[[-90.8400, 37.5300], [-90.8400, 37.5380], [-90.8460, 37.5380], [-90.8460, 37.5300], [-90.8419, 37.5300]]])
    gap = cand("Ozark Trail - Taum Sauk Section and Shut-Ins Trail", "osm", [[[-90.8419, 37.5300], [-90.8400, 37.5300]]])
    other = cand("Scour Trail", "osm", [[[-90.8419, 37.5300], [-90.8400, 37.5300]]])
    out, closed = close_named_loops([loop], [loop, gap, other])
    assert closed and closed[0][1] == gap.name
    from switchback_data.stitch import route_for_piece
    assert route_for_piece(out[0].piece).closed


def test_no_loop_from_a_piece_without_its_name():
    loop = cand("Shut-Ins Trail", "osm", [[[-90.8400, 37.5300], [-90.8400, 37.5380], [-90.8460, 37.5380], [-90.8460, 37.5300], [-90.8419, 37.5300]]])
    other = cand("Scour Trail", "osm", [[[-90.8419, 37.5300], [-90.8400, 37.5300]]])
    out, closed = close_named_loops([loop], [loop, other])
    assert not closed


def test_usgs_does_not_replace_our_line_of_the_same_name():
    ours = cand("Grotpeter Trail", "osm", [[[-90.54, 38.55], [-90.54, 38.5805]]])          # ~3.4 km
    usgs = cand("Grotpeter Trail", "usgs", [[[-90.54, 38.55], [-90.54, 38.5953]]])        # ~5.0 km, ours is 67%
    assert choose([ours, usgs])[0].source == "osm"
    nps = cand("Grotpeter Trail", "nps", [[[-90.54, 38.55], [-90.54, 38.5953]]])
    assert choose([cand("Grotpeter Trail", "osm", [[[-90.54, 38.55], [-90.54, 38.5805]]]), nps])[0].source == "nps"


def test_loop_with_a_side_spur_is_closed_too():
    # Johnson's Shut-Ins: the trail has side spurs, so more than two loose ends
    loop = cand("Shut-Ins Trail", "osm", [[[-90.8400, 37.5300], [-90.8400, 37.5380], [-90.8460, 37.5380], [-90.8460, 37.5300], [-90.8419, 37.5300]],
                                          [[-90.8400, 37.5340], [-90.8380, 37.5340]]])
    gap = cand("Ozark Trail - Taum Sauk Section and Shut-Ins Trail", "osm", [[[-90.8419, 37.5300], [-90.8400, 37.5300]]])
    out, closed = close_named_loops([loop], [loop, gap])
    assert closed


def test_no_loop_closed_by_a_campsite_path_or_another_named_piece():
    loop = cand("Walk In Campsites", "osm", [[[-90.8400, 37.5300], [-90.8400, 37.5380], [-90.8460, 37.5380], [-90.8460, 37.5300], [-90.8419, 37.5300]]])
    gap = cand("Cb Walk in Campsites 1 to 4", "osm", [[[-90.8419, 37.5300], [-90.8400, 37.5300]]])
    assert not close_named_loops([loop], [loop, gap])[1]
    loop2 = cand("Heritage Discovery Trail", "osm", [[[-90.8400, 37.5300], [-90.8400, 37.5380], [-90.8460, 37.5380], [-90.8460, 37.5300], [-90.8419, 37.5300]]])
    gap2 = cand("Heritage Discovery Loop Trail", "osm", [[[-90.8419, 37.5300], [-90.8400, 37.5300]]])
    assert not close_named_loops([loop2], [loop2, gap2])[1]


def test_usgs_line_kept_only_to_name_the_longer_line_it_lies_on():
    from switchback_data.trails import fold_covered_extras, drop_unlisted_extras
    short = {"name": "Mina Sauk Falls Trail", "source": "osm", "coords": [[-90.72, 37.57], [-90.715, 37.57]], "start": [-90.72, 37.57]}
    long_ = {"name": "Ozark Trail - Taum Sauk Section and Mina Sauk Falls Trail", "source": "osm",
             "coords": [[-90.72, 37.57], [-90.715, 37.57], [-90.70, 37.57]], "start": [-90.72, 37.57]}
    usgs = {"name": "Mina Sauk Falls Trail", "source": "usgs", "official": {"fold_only": True},
            "coords": [[-90.72, 37.57], [-90.715, 37.57], [-90.70, 37.57]], "start": [-90.72, 37.57]}
    keep, folded = fold_covered_extras([short, long_, usgs], ["usgs"])
    keep, _ = drop_unlisted_extras(keep, ["usgs"])
    assert short in keep and usgs not in keep and "Mina Sauk Falls Trail" in long_.get("aka", [])


def test_slope_factor_counts_the_climb_and_never_shortens():
    from switchback_data.stats import slope_factor
    d = [i * 10.0 for i in range(101)]
    assert abs(slope_factor(d, [0.15 * x for x in d]) - (1 + 0.15 ** 2) ** 0.5) < 1e-9   # steady 15%: 1.011
    assert slope_factor(d, [0.0] * len(d)) == 1.0
    assert slope_factor([], []) == 1.0
