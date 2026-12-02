#!/usr/bin/env python3
"""Compare MediaCodec PTS and GPU chart samples to a software decode."""

import argparse
from fractions import Fraction
import json
from pathlib import Path
import re


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_samples(data, frames, width, height, log):
    y_size = width * height
    c_size = y_size // 4
    stride = y_size + 2 * c_size
    require(len(data) == stride * frames, "invalid packed yuv420p length")
    rows = re.findall(r"^YV12_IMPORT frame=(\d+) quadrant=(\d+) yuv=(\d+),(\d+),(\d+) ",
                      log, re.MULTILINE)
    require(len(rows) == 4 * frames, "wrong number of GPU samples")
    exact = max_delta = 0
    for i, row in enumerate(rows):
        frame, quadrant, *sample = map(int, row)
        require((frame - 1, quadrant) == divmod(i, 4), "GPU samples out of order")
        x = 1 + 2 * (quadrant % 2)
        y = 1 + 2 * (quadrant // 2)
        y_index = (width * x // 4) + (height * y // 4) * width
        c_index = (width * x // 8) + (height * y // 8) * (width // 2)
        start = (frame - 1) * stride
        expected = (data[start + y_index], data[start + y_size + c_index],
                    data[start + y_size + c_size + c_index])
        delta = max(abs(actual - ref) for actual, ref in zip(sample, expected))
        require(delta <= 2, f"frame {frame} quadrant {quadrant} got {sample}, expected {expected}")
        exact += delta == 0
        max_delta = max(max_delta, delta)
    return exact, max_delta


def verify(reference, data, android, linux):
    stream, = reference["streams"]
    width, height = stream["width"], stream["height"]
    require(width > 0 and height > 0 and width % 2 == 0 and height % 2 == 0,
            "packed yuv420p requires positive even dimensions")
    clock = Fraction(stream["time_base"])
    pts = [int(frame["pts"] * clock * 1_000_000) for frame in reference["frames"]]
    require(pts and pts == sorted(set(pts)), "missing, repeated or unordered reference PTS")
    pattern = r"^frame=(\d+) pts_us=(\d+) flags=0x[0-9a-f]+ slot=\d+$"
    actual = [(int(frame), int(us)) for frame, us in re.findall(pattern, android, re.MULTILINE)]
    require(actual == list(enumerate(pts, start=1)), "MediaCodec PTS differ from software decode")
    exact, max_delta = check_samples(data, len(pts), width, height, linux)
    print(f"YV12_REFERENCE_RESULT=PASS visible={width}x{height} frames={len(pts)} "
          f"pts_us={pts[0]}..{pts[-1]} samples={4 * len(pts)} exact={exact} max_delta={max_delta}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ffprobe_json", type=Path)
    parser.add_argument("packed_yuv420p", type=Path)
    parser.add_argument("android_log", type=Path)
    parser.add_argument("linux_log", type=Path)
    args = parser.parse_args()
    try:
        verify(json.loads(args.ffprobe_json.read_text()), args.packed_yuv420p.read_bytes(),
               args.android_log.read_text(), args.linux_log.read_text())
    except (KeyError, OSError, ValueError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
