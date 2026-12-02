#!/usr/bin/env python3
"""Reject an almost-black Anland capture of the stock Ubuntu Plasma desktop."""

import argparse
import subprocess
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    args = parser.parse_args()

    # Exclude screen edges and use area averages so a cursor or debug overlay
    # on a black desktop cannot satisfy the visibility check.
    width, height = 80, 60
    result = subprocess.run(
        [
            "ffmpeg", "-nostdin", "-v", "error", "-i", str(args.image),
            "-vf", f"crop=iw*0.8:ih*0.8,scale={width}:{height}:flags=area,format=rgb24",
            "-frames:v", "1", "-f", "rawvideo", "-",
        ],
        check=True,
        stdout=subprocess.PIPE,
    )
    rgb = result.stdout
    cells = width * height
    if len(rgb) != cells * 3:
        parser.exit(2, f"{args.image}: expected one complete RGB frame\n")
    visible = sum(max(rgb[offset:offset + 3]) > 24 for offset in range(0, len(rgb), 3))
    print(f"{args.image.name}\t{visible}\t{cells}", flush=True)
    if visible * 20 < cells:
        parser.exit(1, f"{args.image}: less than 5% of the central desktop is visible\n")


if __name__ == "__main__":
    main()
