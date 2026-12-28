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
