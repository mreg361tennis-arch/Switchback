from switchback_data import trails as T
from switchback_data.osm import open_to_vehicles


def v(p, n):
    return T.hiking_verdict("nps", p, n)


def test_official_lines_that_are_not_hikes():
    assert v({"trailtype": "Water Trail"}, "Black Canyon National Water Trail") == "water or snow route"
    assert v({}, "Mohave National Water Trail") == "water or snow route"
    # a road name alone never removes a line; the fields must open it to motor vehicles (Jan 1 2027)
    assert v({"trailtype": "Terra Trail"}, "Boundary Road") is None
    assert v({"trailtype": "Terra Trail", "ohvover50inches": "Y"}, "Boundary Road") == "road open to motor vehicles"
    assert v({"trailtype": "Terra Trail", "motorcycle": "Yes"}, "County Road Trail") == "road open to motor vehicles"
    assert v({"hikerpedestrian": "Yes"}, "concrete sidewalk") == "walkway, dock or campground paths"
    assert v({}, "Wahweap Boat Tour Dock") == "walkway, dock or campground paths"
    assert v({}, "Wahweap Campground Trails") == "walkway, dock or campground paths"
    assert v({"TRLUSE": "Motorized"}, "Some Trail").startswith("use:")
    assert T.hiking_verdict("usfs", {"trail_type": "TERRA"}, "Alto Pit OHV 1") == "motorized route"


def test_real_hikes_are_kept():
    assert v({"TRLUSE": "Hiker/Pedestrian|Pack and Saddle"}, "Hugh Norris Trail") is None
    assert v({"TRLUSE": "Unknown"}, "Current River Trail") is None
    assert v({"trailtype": "Terra Trail", "hikerpedestrian": "Yes"}, "Goldstrike Canyon") is None
    assert v({"trailtype": "Terra Trail"}, "Historic Railroad Trail") is None
    assert v({"trailtype": "Terra Trail", "hikerpedestrian": "Yes"}, "Escalante") is None
    assert v({"trailtype": "Terra Trail", "hikerpedestrian": "Yes"}, "Golden Gate Rd Multi-use Trail") is None
    assert v({"trailtype": "Terra Trail"}, "Campground Perimeter Trail") is None


def test_no_trail_added_after_trails():
    assert T.display_name("Faraway Ranch Trails") == "Faraway Ranch Trails"
    assert T.display_name("DEVILS BRIDGE") == "Devils Bridge Trail"


def test_a_line_on_a_road_open_to_vehicles_is_not_listed():
    road = [(-112.0, 36.0), (-111.99, 36.0)]
    on = {"name": "Boundary Trail", "source": "nps", "coords": [(-112.0, 36.00005), (-111.99, 36.00005)], "official": {}}
    hiker = dict(on, name="Rim Walk", official={"hiker": True})
    off = {"name": "Canyon Trail", "source": "nps", "coords": [(-112.0, 36.01), (-111.99, 36.01)], "official": {}}
    osm = dict(on, name="Osm Track", source="osm")
    keep, out = T.on_vehicle_roads([on, hiker, off, osm], [road], {"nps", "usfs"})
    assert [t["name"] for t in keep] == ["Rim Walk", "Canyon Trail", "Osm Track"]
    assert out[0][1] == "Boundary Trail"


def test_osm_motorized_trails_are_not_hikes():
    from switchback_data.osm import open_to_vehicles
    assert open_to_vehicles({"highway": "path", "name": "Maverick OHV Trail", "motor_vehicle": "no"})
    assert open_to_vehicles({"highway": "path", "name": "Sutton Bluff ATV Trail 8"})
    assert open_to_vehicles({"highway": "path", "name": "Ridge Trail", "motorcycle": "designated"})
    assert not open_to_vehicles({"highway": "path", "name": "Ridge Trail"})
    assert not open_to_vehicles({"highway": "path", "name": "Old Jeep Trail"}, in_hiking_route=True)
    assert not open_to_vehicles({"highway": "path", "name": "Old Jeep Trail", "foot": "designated"})


def test_village_paths_are_not_hikes():
    for n in ("Wahweap Concrete Trail", "Wahweap Swim Beach Access Trail", "Trailer Village Trail", "McKee Amphitheater",
              "North Rim Amphitheater Trail", "Wahweap Trailer Village/Campground Trail"):
        assert v({"hikerpedestrian": "Yes"}, n) == "walkway, dock or campground paths", n
    assert v({"hikerpedestrian": "Yes"}, "Wahweap Lodge To Coves Trail") is None
    assert v({"hikerpedestrian": "Yes"}, "Kaibab Greenway Trail") is None


def test_name_alone_never_removes_an_official_line():
    """Jan 1 2027: HIGH ROAD and CROSS ROAD (Forest Service, closed to motor vehicles) and a jeep trail went by
    name alone. The line's own fields decide."""
    fs = lambda **k: {"trail_type": "TERRA", **k}
    assert T.hiking_verdict("usfs", fs(terra_motorized="N", hiker_pedestrian_accpt_disc="01/01-12/31",
                                       fourwd_restricted="01/01-12/31"), "HIGH ROAD") is None
    assert T.hiking_verdict("usfs", fs(terra_motorized="N/A", hiker_pedestrian_managed="N/A"), "CROSS ROAD") is None
    assert T.hiking_verdict("usfs", fs(terra_motorized="Y", atv_managed="01/01-12/31"), "OLD BODIE MINE ROAD") == "road open to motor vehicles"
    assert T.hiking_verdict("usfs", fs(terra_motorized="N"), "OLD JEEP TRAIL") is None
    assert T.hiking_verdict("usfs", fs(fourwd_managed="01/01-12/31"), "JEEP TRAIL") == "jeep road open to motor vehicles"
    assert T.hiking_verdict("usfs", fs(), "SMITH OHV TRAIL") == "motorized route"


def test_old_jeep_trail_closed_to_motor_vehicles_stays():
    assert not open_to_vehicles({"highway": "path", "name": "Old Jeep Trail", "motor_vehicle": "no"})
    assert not open_to_vehicles({"highway": "path", "name": "Old Jeep Trail"})
    assert open_to_vehicles({"highway": "path", "name": "Maverick OHV Trail", "motor_vehicle": "no"})
    assert open_to_vehicles({"highway": "path", "name": "Rim Trail", "atv": "designated"})
    assert not open_to_vehicles({"highway": "path", "name": "Hoot Owl Trail #745", "motorcycle": "yes"})

