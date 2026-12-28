"""An agency's answer that leaves a park out is topped up from USGS's copy, without doubling lines it has."""
from switchback_data import sources


def _f(coords, name):
    return {"type": "Feature", "geometry": {"type": "LineString", "coordinates": coords}, "properties": {"TRLNAME": name}}


def test_a_park_left_out_of_the_answer_comes_from_the_copy():
    answer = [_f([[-112.0, 36.0], [-112.0, 36.01]], "Answered Trail")]
    copy = [_f([[-112.0001, 36.0], [-112.0001, 36.01]], "Answered Trail"),     # ~9 m off the answered line
            _f([[-112.1, 36.0], [-112.1, 36.01]], "Left Out Trail")]
    out = sources.missing_from(answer, copy)
    assert [f["properties"]["TRLNAME"] for f in out] == ["Left Out Trail"]


def test_an_empty_answer_takes_the_whole_copy():
    copy = [_f([[-112.1, 36.0], [-112.1, 36.01]], "A")]
    assert sources.missing_from([], copy) == copy
