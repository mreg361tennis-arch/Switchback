import numpy as np

from switchback_data import scenic


class FakeGrid:
    """A cone-shaped hill 300 m high at (-111.8, 34.9), flat plain around it."""
    def at(self, lon, lat):
        dx = (np.asarray(lon) + 111.8) * 91_000
        dy = (np.asarray(lat) - 34.9) * 110_540
        r = np.hypot(dx, dy)
        return (1500 + np.clip(300 - r * 0.15, 0, None)).astype(np.float32)


def test_hilltop_sees_more_than_the_plain_next_to_a_hill():
    pts = np.array([[-111.8, 34.9], [-111.8 + 2600 / 91_000, 34.9]])   # top, and the plain 2.6 km away
    v = scenic.view_scores(FakeGrid(), pts)
    assert v[0] > v[1]


def test_landmarks_count_less_each_and_less_on_long_routes():
    one = scenic.landmark_score([[0, "cave", "Soldier Pass Cave"]], 3000)
    two = scenic.landmark_score([[0, "cave", "Soldier Pass Cave"], [0, "pool", "Seven Sacred Pools"]], 3000)
    assert one < two < 2 * one
    assert scenic.landmark_score([[0, "cave", "X"]], 20000) < one
