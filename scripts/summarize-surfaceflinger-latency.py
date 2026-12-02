#!/usr/bin/env python3
"""Summarize raw SurfaceFlinger --latency dumps, one capture per layer."""

import argparse
import math
import statistics
from pathlib import Path


PENDING = (1 << 63) - 1


def percentiles(samples):
    if not samples:
        return "NA", "NA"
    ordered = sorted(samples)
    return statistics.median(ordered), ordered[math.ceil(len(ordered) * 0.95) - 1]


def load_capture(path, minimum):
    lines = [line.split() for line in path.read_text().splitlines() if line.strip()]
    if not lines or len(lines[0]) != 1:
        raise ValueError(f"{path}: missing refresh period")
    period = int(lines[0][0])
    if not 0 < period < PENDING:
        raise ValueError(f"{path}: invalid refresh period")

    presents = []
    ready_delays = []
    desired_offsets = []
    duplicates = 0
    unresolved = 0
    invalid_ready = 0
    ready_equals_desired = 0
    for line in lines[1:]:
        if len(line) != 3:
            raise ValueError(f"{path}: expected desired, actual and ready timestamps")
        desired, actual, ready = map(int, line)
        if not 0 < actual < PENDING:
            unresolved += 1
            continue
        if presents and actual <= presents[-1]:
            if actual < presents[-1]:
                raise ValueError(f"{path}: actual present timestamps are out of order")
            duplicates += 1
            continue
        presents.append(actual)
        if not 0 < ready <= actual:
            invalid_ready += 1
        elif ready == desired:
            ready_equals_desired += 1
        else:
            ready_delays.append(actual - ready)
        if 0 < desired < PENDING:
            desired_offsets.append(actual - desired)

    if len(presents) < minimum:
        raise ValueError(f"{path}: only {len(presents)} distinct presented frames (need {minimum})")
    intervals = [newer - older for older, newer in zip(presents, presents[1:])]
    return (period, len(presents), duplicates, unresolved, invalid_ready, ready_equals_desired,
            len(ready_delays), len(desired_offsets),
            *percentiles(intervals), *percentiles(ready_delays), *percentiles(desired_offsets))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path, nargs="+")
    parser.add_argument("--min-frames", type=int, default=20)
    args = parser.parse_args()
    if args.min_frames < 2:
        parser.error("--min-frames must be at least 2")
    try:
        rows = [load_capture(path, args.min_frames) for path in args.capture]
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    print("capture", "pacesetter_period_ns", "distinct_presents", "duplicate_presents",
          "unresolved_presents", "missing_or_invalid_ready", "ready_equals_desired",
          "ready_samples", "desired_samples",
          "interval_p50_ns", "interval_p95_ns", "ready_to_present_p50_ns",
          "ready_to_present_p95_ns", "present_minus_desired_p50_ns",
          "present_minus_desired_p95_ns", sep="\t")
    for path, row in zip(args.capture, rows):
        print(path, *row, sep="\t")


if __name__ == "__main__":
    main()
