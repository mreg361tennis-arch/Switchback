from switchback_data.gov_trailheads import check


def test_baldwin_agency_point_off_the_trail_is_rejected_and_the_right_one_starts_at_our_car_park():
    trails = [{"name": "Baldwin Trail", "source": "osm", "coords": [(-111.8081, 34.8223), (-111.80, 34.83)]}]
    pts = [((-111.77136, 34.81861), "Baldwin Trailhead", "usfs"),   # the Forest Service's own point, 2.6 km off
           ((-111.80772, 34.82206), "Baldwin Trailhead", "ridb")]
    kept, why = check(pts, trails, [], [(-111.80822, 34.82175)], [])
    assert [k[1] for k in kept] == ["Baldwin Trailhead"]
    assert abs(kept[0][0][0] + 111.80822) < 1e-6 and abs(kept[0][0][1] - 34.82175) < 1e-6
    assert why["no trail of ours within 150 m"] == 1


def test_a_point_by_a_trail_of_another_name_is_rejected():
    trails = [{"name": "Templeton Trail", "source": "osm", "coords": [(-111.8081, 34.8223), (-111.80, 34.83)]}]
    kept, why = check([((-111.80772, 34.82206), "Baldwin Trailhead", "ridb")], trails, [], [(-111.80822, 34.82175)], [])
    assert not kept and why["trails near it carry another name"] == 1
