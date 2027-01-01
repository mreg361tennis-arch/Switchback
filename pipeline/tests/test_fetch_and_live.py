"""Jan 1 2027: an official layer is fetched by id and checked whole, and a square that came out worse than the
live one is kept back."""
import pytest
from switchback_data import sources as S, build


def fake_service(ids, drop_first_try=()):
    calls = {"n": 0}
    def get(url, params):
        if params.get("returnIdsOnly"):
            return {"objectIdFieldName": "objectid", "objectIds": list(reversed(ids))}
        calls["n"] += 1
        want = [int(i) for i in params["objectIds"].split(",")]
        if calls["n"] == 1:
            want = [i for i in want if i not in drop_first_try]
        return {"features": [{"type": "Feature", "id": i, "properties": {"n": i}, "geometry": None} for i in want]}
    return get


def test_every_id_in_a_fixed_order(monkeypatch):
    monkeypatch.setattr(S, "_arcgis_get", fake_service([5, 1, 3]))
    assert [f["id"] for f in S.arcgis_query("u", (0, 0, 1, 1), "n")] == [1, 3, 5]


def test_a_short_answer_is_asked_again(monkeypatch):
    monkeypatch.setattr(S, "_arcgis_get", fake_service(list(range(1, 9)), drop_first_try={2, 7}))
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    assert [f["id"] for f in S.arcgis_query("u", (0, 0, 1, 1), "n", page=3)] == list(range(1, 9))


def test_a_short_answer_after_retries_is_an_error(monkeypatch):
    def get(url, params):
        if params.get("returnIdsOnly"):
            return {"objectIdFieldName": "objectid", "objectIds": [1, 2, 3]}
        return {"features": [{"id": 1, "properties": {}}]}
    monkeypatch.setattr(S, "_arcgis_get", get)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    with pytest.raises(RuntimeError, match="only 1 of 3"):
        S.arcgis_query("u", (0, 0, 1, 1), "n")


def t(name, src, km, **kw):
    return dict(name=name, source=src, one_way_m=km * 1000, **kw)


def test_a_square_with_official_trails_gone_is_worse():
    live = [t("A Trail", "usfs", 3), t("B Trail", "usfs", 4), t("C Trail", "usfs", 2), t("D Trail", "usfs", 5),
            t("E Trail", "nps", 2)] + [t(f"O{i}", "osm", 1) for i in range(30)]
    new = [t("E Trail", "nps", 2)] + [t(f"O{i}", "osm", 1) for i in range(30)]
    assert any("official trails gone" in w for w in build.compare_with_live("x", new, live=live))
    # names merged away count as kept, but the Forest Service count still fell from 4 to 0
    assert build.compare_with_live("x", new, live=live, also_names={"A Trail", "B Trail", "C Trail", "D Trail"}) == ["usfs lines 4 -> 0", "listed trails 35 -> 31"]


def test_ordinary_week_is_not_worse():
    live = [t(f"U{i}", "usfs", 2) for i in range(20)] + [t(f"O{i}", "osm", 1) for i in range(40)]
    new = [t(f"U{i}", "usfs", 2) for i in range(19)] + [t(f"O{i}", "osm", 1) for i in range(42)]
    assert build.compare_with_live("x", new, live=live) == []


def test_a_source_down_a_tenth_is_worse():
    live = [t(f"U{i}", "usfs", 0.5) for i in range(50)]
    new = [t(f"U{i}", "usfs", 0.5) for i in range(40)]
    assert build.compare_with_live("x", new, live=live) == ["usfs lines 50 -> 40", "listed trails 50 -> 40"]


def test_the_copy_never_adds_a_name_the_agency_has():
    fs = [{"type": "Feature", "properties": {"trail_name": "KENTUCKY CAMP"},
           "geometry": {"type": "LineString", "coordinates": [[-110.75, 31.72], [-110.72, 31.81]]}}]
    copy = [{"type": "Feature", "properties": {"trail_name": "KENTUCKY CAMP"},
             "geometry": {"type": "LineString", "coordinates": [[-110.74, 31.745], [-110.775, 31.762]]}},
            {"type": "Feature", "properties": {"trail_name": "OPHIR"},
             "geometry": {"type": "LineString", "coordinates": [[-110.775, 31.762], [-110.80, 31.78]]}}]
    assert [f["properties"]["trail_name"] for f in S.missing_from(fs, copy)] == ["KENTUCKY CAMP", "OPHIR"]
    assert [f["properties"]["trail_name"] for f in S.missing_from(fs, copy, name_field="trail_name")] == ["OPHIR"]
