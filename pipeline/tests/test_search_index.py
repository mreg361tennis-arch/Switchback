"""Search index: one entry per trail, same name far apart stays separate, park and town found, no roads."""
import json
from switchback_data import search_index as si

XML = """<?xml version='1.0' encoding='UTF-8'?>
<osm version="0.6">
 <node id="1" version="1" lat="34.000" lon="-111.000"/><node id="2" version="1" lat="34.000" lon="-110.990"/>
 <node id="3" version="1" lat="34.000" lon="-110.985"/><node id="4" version="1" lat="34.000" lon="-110.975"/>
 <node id="5" version="1" lat="35.000" lon="-111.000"/><node id="6" version="1" lat="35.000" lon="-110.990"/>
 <node id="7" version="1" lat="34.100" lon="-111.000"/><node id="8" version="1" lat="34.100" lon="-110.990"/>
 <node id="20" version="1" lat="33.95" lon="-111.05"/><node id="21" version="1" lat="34.05" lon="-111.05"/>
 <node id="22" version="1" lat="34.05" lon="-110.95"/><node id="23" version="1" lat="33.95" lon="-110.95"/>
 <node id="30" version="1" lat="34.02" lon="-111.02"><tag k="place" v="town"/><tag k="name" v="Pine"/></node>
 <node id="40" version="1" lat="34.0005" lon="-110.995"><tag k="natural" v="peak"/><tag k="name" v="Ridge Peak"/><tag k="alt_name" v="Old Baldy"/></node>
 <node id="41" version="1" lat="34.5" lon="-110.5"><tag k="natural" v="peak"/><tag k="name" v="Lonely Peak"/></node>
 <node id="42" version="1" lat="34.0010" lon="-110.987"/><node id="43" version="1" lat="34.0012" lon="-110.983"/>
 <way id="100" version="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="path"/><tag k="name" v="Ridge Trail"/></way>
 <way id="101" version="1"><nd ref="3"/><nd ref="4"/><tag k="highway" v="path"/><tag k="name" v="Ridge Trail"/></way>
 <way id="102" version="1"><nd ref="5"/><nd ref="6"/><tag k="highway" v="path"/><tag k="name" v="Ridge Trail"/></way>
 <way id="103" version="1"><nd ref="7"/><nd ref="8"/><tag k="highway" v="track"/><tag k="name" v="Forest Road 300"/><tag k="motor_vehicle" v="yes"/></way>
 <way id="200" version="1"><nd ref="20"/><nd ref="21"/><nd ref="22"/><nd ref="23"/><nd ref="20"/>
  <tag k="boundary" v="protected_area"/><tag k="name" v="Pine Wilderness"/></way>
 <way id="300" version="1"><nd ref="42"/><nd ref="43"/><tag k="natural" v="gorge"/><tag k="name" v="The Narrows"/></way>
</osm>"""


def test_index(tmp_path):
    p = tmp_path / "t.osm"; p.write_text(XML); out = tmp_path / "o.json"
    si.run(str(p), "Arizona", str(out))
    es = json.load(open(out))
    ridge = sorted([e for e in es if e["name"] == "Ridge Trail"], key=lambda e: e["at"][1])
    assert len(ridge) == 2                                  # two pieces 450 m apart join; the one 110 km away stays apart
    assert ridge[0]["park"] == "Pine Wilderness" and ridge[0]["town"] == "Pine" and ridge[0]["region"] == "Arizona"
    assert ridge[1]["park"] == ""
    assert 1800 < ridge[0]["len"] < 1900                 # 2 x 0.01 deg of longitude at 34 N
    assert not any("Forest Road" in e["name"] for e in es)  # a track open to vehicles is a road


def test_places_near_trails(tmp_path):
    p = tmp_path / "t.osm"; p.write_text(XML); out = tmp_path / "o.json"
    si.run(str(p), "Arizona", str(out))
    es = {e["name"]: e for e in json.load(open(out))}
    assert es["Ridge Peak"]["kind"] == "place:Peak" and "Old Baldy" in es["Ridge Peak"]["alt"]
    assert es["The Narrows"]["kind"] == "place:Canyon"
    assert "Lonely Peak" not in es                         # no trail within about 300 m
