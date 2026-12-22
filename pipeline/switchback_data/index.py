"""Merge per-region meta files into data/regions.json, the list the app reads.

usage: python -m switchback_data.index SITE_DIR
"""
import glob
import json
import os
import sys


def main(site):
    metas = [json.load(open(p)) for p in sorted(glob.glob(os.path.join(site, "data", "regions", "*.meta.json")))]
    json.dump({"schema": 1, "regions": metas}, open(os.path.join(site, "data", "regions.json"), "w"), indent=1)
    print(f"{len(metas)} regions:", [(m["id"], m["trail_count"]) for m in metas])


if __name__ == "__main__":
    main(sys.argv[1])
