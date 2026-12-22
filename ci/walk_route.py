"""Print simulator waypoints for a test walk: the first ~900 m of a trail, with a ~120 m
detour off the trail at the halfway point. usage: python3 walk_route.py BUNDLE.json "Trail name" """
import json
import math
import sys


def dist(a, b):
    R = 6371008.8
    la1, la2 = math.radians(a[1]), math.radians(b[1])
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin(math.radians(b[0] - a[0]) / 2) ** 2
    return 2 * R * math.asin(math.sqrt(h))


def main(path, name, total=1200.0, step=20.0, detour=100.0, at=(1 / 6, 1 / 2, 5 / 6)):
    """Walks the first `total` m of the trail with a `detour` m side trip off it at each fraction in `at`."""
    b = json.load(open(path))
    t = next(t for t in b["trails"] if t["name"] == name)
    c = t["coords"]
    pts, acc = [c[0]], 0.0
    for i in range(len(c) - 1):
        d = dist(c[i], c[i + 1])
        n = max(1, int(d // step))
        for k in range(1, n + 1):
            p = [c[i][0] + (c[i + 1][0] - c[i][0]) * k / n, c[i][1] + (c[i + 1][1] - c[i][1]) * k / n]
            acc += d / n
            pts.append(p)
            if acc >= total:
                break
        if acc >= total:
            break
    route = []
    cuts = sorted({max(1, min(len(pts) - 1, int(len(pts) * f))) for f in at})
    last = 0
    for mid in cuts:
        a, bb = pts[mid - 1], pts[mid]
        lat = math.radians(a[1])
        ex, ny = (bb[0] - a[0]) * math.cos(lat), bb[1] - a[1]
        L = math.hypot(ex, ny) or 1
        px, py = -ny / L, ex / L
        out_pt = [bb[0] + px * detour / (111320 * math.cos(lat)), bb[1] + py * detour / 111320]
        half = [bb[0] + px * detour / 2 / (111320 * math.cos(lat)), bb[1] + py * detour / 2 / 111320]
        route += pts[last:mid + 1] + [half, out_pt, out_pt, half]
        last = mid
    route += pts[last:]
    print(" ".join(f"{p[1]:.6f},{p[0]:.6f}" for p in route))
    print(f"{len(route)} waypoints, about {acc + 2 * detour * len(cuts):.0f} m, detours at {[round(f * acc) for f in at]} m",
          file=sys.stderr)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
