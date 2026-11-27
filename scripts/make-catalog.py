#!/usr/bin/env python3
"""Convert the HYG star database into Starfield's compact star catalog.

Usage:
    scripts/make-catalog.py path/to/hygdata_v41.csv

Download the CSV from https://github.com/astronexus/HYG-Database
(hyg/CURRENT/hygdata_v41.csv). Writes Resources/Catalog/stars.bin and
Resources/Catalog/names.json. The output is derived from HYG and is licensed
CC BY-SA 4.0, like the source (see Resources/Catalog/LICENSE.md).

stars.bin layout (little-endian):
    header: b"STRS", uint32 version (1), uint32 count
    per star: float32 x, y, z (parsecs, equatorial: x toward RA 0h, z toward
              the north celestial pole), float32 absolute visual magnitude,
              float32 B-V color index
"""
import csv
import json
import os
import struct
import sys

MAX_DISTANCE_PC = 1000          # HYG uses 100000 for "unknown"
DEFAULT_COLOR_INDEX = 0.65      # roughly Sun-like, for stars without one
DESTINATION_MAX_MAGNITUDE = 4.0 # named stars bright enough to be worth visiting


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(root, "Resources", "Catalog")
    os.makedirs(out_dir, exist_ok=True)

    stars = []
    names = []
    with open(sys.argv[1], newline="") as source:
        for row in csv.DictReader(source):
            distance = float(row["dist"])
            if distance >= MAX_DISTANCE_PC:
                continue
            ci = float(row["ci"]) if row["ci"] else DEFAULT_COLOR_INDEX
            index = len(stars)
            stars.append((float(row["x"]), float(row["y"]), float(row["z"]),
                          float(row["absmag"]), ci))
            name = row["proper"].strip()
            if name:
                names.append({
                    "index": index,
                    "name": name,
                    "constellation": row["con"],
                    "magnitude": round(float(row["mag"]), 2),
                    "spectrum": row["spect"],
                    "destination": float(row["mag"]) < DESTINATION_MAX_MAGNITUDE and index != 0,
                })

    with open(os.path.join(out_dir, "stars.bin"), "wb") as out:
        out.write(b"STRS")
        out.write(struct.pack("<II", 1, len(stars)))
        for star in stars:
            out.write(struct.pack("<5f", *star))

    with open(os.path.join(out_dir, "names.json"), "w") as out:
        json.dump(names, out, indent=0, ensure_ascii=False)
        out.write("\n")

    destinations = sum(1 for n in names if n["destination"])
    print(f"{len(stars)} stars, {len(names)} named, {destinations} destinations -> {out_dir}")


if __name__ == "__main__":
    main()
