#!/usr/bin/env python3
"""Generate and validate synthetic AVC clips for the Firefox RDD queue."""
from __future__ import annotations

import argparse
from fractions import Fraction
from hashlib import file_digest
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


CASES = {
    "single": {"fps": 1, "frames": 1, "sizes": {0: (640, 360)}},
    "bframes": {"fps": 25, "frames": 125, "sizes": {0: (640, 360)}},
    "seek": {"fps": 25, "frames": 200, "sizes": {0: (640, 360)}},
    "resize": {"fps": 25, "frames": 100, "sizes": {0: (320, 192), 50: (640, 368)}},
}
SEEK_TARGETS = (5.2, 1.2, 3.2)


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", *args], check=True)


def ffprobe(path, entries):
    raw = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0",
        "-show_entries", entries, "-of", "json", path,
    ])
    return json.loads(raw)


def encode(path, rate, count, size, gop, bframes=0, inband=False):
    width, height = size
    codec_options = []
    if inband:
        codec_options = ["-x264-params", "repeat-headers=1", "-tag:v", "avc3"]
    if bframes:
        codec_options = ["-x264-params", "b-pyramid=none"]
    ffmpeg(
        "-f", "lavfi", "-i", f"testsrc2=size={width}x{height}:rate={rate}",
        "-frames:v", str(count), "-c:v", "libx264", "-threads", "2",
        "-profile:v", "main" if bframes else "baseline", "-pix_fmt", "yuv420p",
        "-refs", "3" if bframes else "1", "-bf", str(bframes), "-b_strategy", "0",
        "-g", str(gop), "-sc_threshold", "0", *codec_options,
        "-movflags", "+faststart", path,
    )


def validate(path, case):
    expected = CASES[case]
    stream, = ffprobe(path, "stream=codec_name,codec_tag_string,time_base")["streams"]
    frames = ffprobe(path, "frame=pts,width,height,pict_type,key_frame")["frames"]
    if stream["codec_name"] != "h264" or len(frames) != expected["frames"]:
        raise ValueError(f"{case}: unexpected codec or decoded frame count")
    sizes = {}
    expected_size = None
    pts_us = []
    keyframe_pts_us = []
    for index, frame in enumerate(frames):
        if index in expected["sizes"]:
            expected_size = expected["sizes"][index]
            sizes[index] = expected_size
            if not frame["key_frame"]:
                raise ValueError(f"{case}: dimension boundary at frame {index} is not an IDR")
        timestamp = int(frame["pts"]) * Fraction(stream["time_base"])
        if timestamp != Fraction(index, expected["fps"]):
            raise ValueError(f"{case}: invalid timestamp at frame {index}")
        if (frame["width"], frame["height"]) != expected_size:
            raise ValueError(f"{case}: wrong dimensions at frame {index}")
        pts_us.append(int(timestamp * 1_000_000))
        if frame["key_frame"]:
            keyframe_pts_us.append(pts_us[-1])
    b_count = sum(frame["pict_type"] == "B" for frame in frames)
    if case == "bframes":
        packets = ffprobe(path, "packet=pts,dts")["packets"]
        presentation = [int(packet["pts"]) for packet in packets]
        if not b_count or presentation == sorted(presentation):
            raise ValueError("bframes: stream must have reordered AVC pictures")
    elif b_count:
        raise ValueError(f"{case}: unexpected B pictures")
    if case == "resize" and stream["codec_tag_string"] != "avc3":
        raise ValueError("resize: MP4 must carry in-band configuration changes")
    ffmpeg("-xerror", "-i", path, "-f", "null", "-")
    with path.open("rb") as data:
        sha = file_digest(data, "sha256").hexdigest()
    return {
        "file": path.name,
        "sha256": sha,
        "fps": expected["fps"],
        "pts_us": pts_us,
        "size_at_frame": sizes,
        "keyframe_pts_us": keyframe_pts_us,
        "b_frames": b_count,
        **({"seek_targets_seconds": SEEK_TARGETS} if case == "seek" else {}),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="new output directory")
    args = parser.parse_args()
    args.output.mkdir()
    encode(args.output / "single.mp4", 1, 1, (640, 360), 1)
    encode(args.output / "bframes.mp4", 25, 125, (640, 360), 125, bframes=2)
    encode(args.output / "seek.mp4", 25, 200, (640, 360), 25)
    with TemporaryDirectory(dir=args.output) as work:
        work = Path(work)
        encode(work / "small.mp4", 25, 50, (320, 192), 25, inband=True)
        encode(work / "large.mp4", 25, 50, (640, 368), 25, inband=True)
        concat = work / "clips.ffconcat"
        concat.write_text("file 'small.mp4'\nfile 'large.mp4'\n", encoding="utf-8")
        ffmpeg("-f", "concat", "-i", concat, "-c", "copy", "-tag:v", "avc3",
               "-movflags", "+faststart", args.output / "resize.mp4")
    fixtures = {case: validate(args.output / f"{case}.mp4", case) for case in CASES}
    (args.output / "manifest.json").write_text(json.dumps(fixtures, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
