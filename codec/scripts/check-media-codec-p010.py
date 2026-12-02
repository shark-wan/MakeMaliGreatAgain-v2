#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify the fixture's exact presentation times and visible Android P010 output."""

import argparse
from fractions import Fraction
import hashlib
import json
from pathlib import Path
import re
import struct
import sys


FRAMES = 30
SAMPLE = re.compile(
    r"sample=(input|output) index=(\d+) pts_us=(-?\d+)"
    r"(?: layout=([a-z0-9-]+))? bytes=[1-9]\d*(?: flags=\d+)?"
)


def fixture_metadata(manifest, ndk):
    document = json.loads(manifest.read_text())
    stream, = document["streams"]
    width, height = stream["width"], stream["height"]
    if (width, height) != (128, 128) and not (ndk and (width, height) == (194, 130)):
        raise ValueError("fixture dimensions differ from the P010 reference")
    timescale = Fraction(stream["time_base"]) * 1_000_000
    pts = [int(Fraction(frame["pts"]) * timescale) for frame in document["frames"]]
    if len(pts) != FRAMES or pts != sorted(set(pts)) or pts[0] != 0:
        raise ValueError("fixture does not have 30 unique increasing PTS starting at zero")
    return pts, width, height


def decoded_samples(log, decoder, request, pts, ndk, width, height):
    lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
    selection = "backend=ndk" if ndk else "hardware=true"
    if f"selected_decoder={decoder} {selection}" not in lines:
        raise ValueError("missing selected decoder")
    if not any(line.startswith(f"request={request} ") for line in lines):
        raise ValueError("missing decoder color request")
    if f"P010_PROBE_RESULT=complete frames={FRAMES} eos=1" not in lines:
        raise ValueError("missing completed decode and EOS")
    if ndk:
        geometry = [line for line in lines if line.startswith("fixture ")]
        # The original 128x128 NDK probe did not log its fixed geometry.
        if (geometry or (width, height) != (128, 128)) and geometry != [
                f"fixture width={width} height={height}"]:
            raise ValueError("probe fixture dimensions differ from the P010 reference")

    samples = {"input": [], "output": []}
    for line in lines:
        if not line.startswith("sample="):
            continue
        match = SAMPLE.fullmatch(line)
        if match is None:
            raise ValueError(f"malformed sample record: {line}")
        direction, index, timestamp, layout = match.groups()
        samples[direction].append((int(index), int(timestamp), layout))

    for direction, records in samples.items():
        if len(records) != FRAMES:
            raise ValueError(f"{direction} has {len(records)} samples, expected {FRAMES}")
        for index, (record, timestamp) in enumerate(zip(records, pts), 1):
            actual_index, actual_pts, layout = record
            if (actual_index, actual_pts) != (index, timestamp):
                raise ValueError(f"{direction} sample {index} expected PTS {timestamp}, "
                                 f"got sample {actual_index} PTS {actual_pts}")
            if (direction == "output") != (layout is not None):
                raise ValueError(f"{direction} sample {index} has invalid layout record")
    return [layout for _, _, layout in samples["output"]]


def check_pixels(expected, actual, luma_samples):
    if actual == expected:
        return "pass"

    samples_per_frame = luma_samples * 3 // 2
    mismatches = {"Y": 0, "U": 0, "V": 0}
    padding_words = 0
    low_bits_words = 0
    high_bit_differences = 0
    for index, ((wanted,), (got,)) in enumerate(
            zip(struct.iter_unpack("<H", expected), struct.iter_unpack("<H", actual))):
        padding_words += bool(got & 0x3f)
        low_bits_words += bool(got & 0xc0)
        high_bit_differences += (wanted >> 8) != (got >> 8)
        if wanted != got:
            frame, sample = divmod(index, samples_per_frame)
            plane = "Y" if sample < luma_samples else ("V" if sample % 2 else "U")
            if sum(mismatches.values()) == 0:
                print(f"first_mismatch frame={frame + 1} plane={plane} "
                      f"expected_word={wanted:#06x} actual_word={got:#06x}")
            mismatches[plane] += 1
    print("mismatched_words " + " ".join(f"{k}={v}" for k, v in mismatches.items()))
    print(f"nonzero_padding_words={padding_words} low_two_bits_nonzero_words={low_bits_words} "
          f"high_eight_bits_mismatch_words={high_bit_differences}")
    if padding_words == low_bits_words == high_bit_differences == 0:
        return "p010-truncated-to-eight-bits"
    return "p010-pixel-mismatch"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pts", type=Path)
    parser.add_argument("reference", type=Path)
    parser.add_argument("log", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("decoder")
    parser.add_argument("request", choices=("p010", "default"))
    parser.add_argument("--ndk", action="store_true", help="verify the named NDK decoder probe")
    args = parser.parse_args()

    try:
        pts, width, height = fixture_metadata(args.pts, args.ndk)
        luma_samples = width * height
        frame_bytes = luma_samples * 3
        layouts = decoded_samples(args.log, args.decoder, args.request, pts, args.ndk, width, height)
        expected = args.reference.read_bytes()
        actual = args.output.read_bytes()
        if len(expected) != FRAMES * frame_bytes:
            raise ValueError("wrong P010 reference size")
        packed = layouts.count("p010")
        if len(actual) != packed * frame_bytes:
            raise ValueError(f"wrong output size for {packed} P010 frames: {len(actual)} bytes")

        print(f"timestamps=pass frames={FRAMES} first_pts_us={pts[0]} last_pts_us={pts[-1]}")
        print("layouts " + " ".join(f"{layout}={layouts.count(layout)}" for layout in sorted(set(layouts))))
        if packed == FRAMES:
            print(f"reference_sha256={hashlib.sha256(expected).hexdigest()}")
            print(f"output_sha256={hashlib.sha256(actual).hexdigest()}")
            result = check_pixels(expected, actual, luma_samples)
        elif layouts.count("8-bit") == FRAMES:
            result = "8-bit-fallback"
        else:
            result = "unverified-layout"
    except (OSError, ValueError, KeyError, TypeError, ZeroDivisionError) as error:
        print(f"verification_error={error}")
        result = "error"
    print(f"verification={result}")
    return 0 if result == "pass" else 1


if __name__ == "__main__":
    sys.exit(main())
