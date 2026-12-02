#!/usr/bin/env python3
"""Validate and summarize matched OPD2407 OpenCL vector-add profiles."""

import argparse
import math
import re
import statistics
import struct
from pathlib import Path


ELEMENT_COUNT = 65536
BATCH_SIZE = 8
WALL_COLUMNS = "sample,enqueue_ns,flush_ns,wait_ns"
SAMPLE = re.compile(r"([0-9]+),([0-9]+),([0-9]+),([0-9]+)(?:,([0-9]+))?")


def load_run(path, expected_output, sample_count, *, clvk, event_timing, batch_size):
    fields = {}
    samples = []
    keys = {
        "OPENCL_PLATFORM", "OPENCL_DEVICE", "OPENCL_DEVICE_TYPE",
        "VECTOR_ADD_ITEMS", "VECTOR_ADD_RESULT", "PROFILE_COLUMNS", "PROFILE_BATCH_SIZE",
    }
    for line in path.read_text().splitlines():
        key, _, value = line.partition("=")
        if key in keys:
            if key in fields:
                raise ValueError(f"{path}: duplicate {key}")
            fields[key] = value
        if key == "PROFILE_SAMPLE":
            match = SAMPLE.fullmatch(value)
            if not match or (match[5] is not None) != event_timing:
                raise ValueError(f"{path}: invalid sample row: {line!r}")
            index, enqueue, flush, wait = map(int, match.groups()[:4])
            if index != len(samples) or (event_timing and int(match[5]) == 0):
                raise ValueError(f"{path}: invalid sample index or zero event time: {line!r}")
            event = (int(match[5]),) if event_timing else ()
            samples.append((enqueue, flush, wait, *event, enqueue + flush + wait))

    platform = fields.get("OPENCL_PLATFORM", "")
    if not platform or (platform.lower() == "clvk") != clvk:
        raise ValueError(f"{path}: unexpected OpenCL platform: {platform!r}")
    if (not fields.get("OPENCL_DEVICE", "").startswith("Mali-G615")
            or fields.get("OPENCL_DEVICE_TYPE") != "GPU"):
        raise ValueError(f"{path}: expected Mali-G615 GPU")
    expected_columns = WALL_COLUMNS + (",event_start_to_end_ns" if event_timing else "")
    if fields.get("PROFILE_BATCH_SIZE", "1") != str(batch_size):
        raise ValueError(f"{path}: expected {batch_size} dispatch(es) per sample")
    if (fields.get("PROFILE_COLUMNS") != expected_columns
            or fields.get("VECTOR_ADD_ITEMS") != str(ELEMENT_COUNT)
            or fields.get("VECTOR_ADD_RESULT") != "PASS"
            or len(samples) != sample_count):
        raise ValueError(f"{path}: incomplete or unsuccessful profile; got {len(samples)} samples")
    output_path = path.with_suffix(".bin")
    if output_path.read_bytes() != expected_output:
        raise ValueError(f"{output_path}: vector-add output differs from reference")
    return platform, list(zip(*samples))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=100)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--wall", action="store_true", help="require wall-only runs")
    mode.add_argument("--wall-batch", action="store_true", help="require eight dispatches per wall sample")
    mode.add_argument("--profile-batch", action="store_true",
                      help="require eight dispatches and time only the last event")
    parser.add_argument("--clvk-ab", action="store_true",
                        help="require clvk on both sides (baseline, candidate)")
    parser.add_argument("--pair", nargs=2, action="append", type=Path, required=True,
                        metavar=("ANDROID_LOG", "CLVK_LOG"))
    args = parser.parse_args()
    event_timing = not (args.wall or args.wall_batch)
    batched = args.wall_batch or args.profile_batch
    batch_size = BATCH_SIZE if batched else 1
    if not 1 <= args.samples <= 1000:
        parser.error("--samples must be between 1 and 1000")
    expected_output = struct.pack(f"<{ELEMENT_COUNT}I",
                                  *(index * 42 + 10 for index in range(ELEMENT_COUNT)))

    rows = []
    inputs = set()
    first_side, second_side = ("baseline", "candidate") if args.clvk_ab else ("android", "clvk")
    try:
        for pair, (baseline_path, candidate_path) in enumerate(args.pair, start=1):
            sides = ((baseline_path, first_side, args.clvk_ab), (candidate_path, second_side, True))
            for path, side, is_clvk in sides:
                if path.suffix != ".log" or path.resolve() in inputs:
                    raise ValueError(f"{path}: expected a unique .log file per run")
                inputs.add(path.resolve())
                platform, metrics = load_run(path, expected_output, args.samples,
                                             clvk=is_clvk, event_timing=event_timing,
                                             batch_size=batch_size)
                timings = []
                for values in metrics:
                    timings.extend((statistics.median(values),
                                    sorted(values)[math.ceil(len(values) * 0.95) - 1]))
                rows.append([pair, side, platform, args.samples, *timings])
    except (OSError, ValueError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")

    metrics = ("enqueue", "flush", "wait", *(("event",) if event_timing else ()), "cpu_total")
    columns = [f"{metric}_{stat}_ns" for metric in metrics for stat in ("p50", "p95")]
    leading = ["pair", "side", "platform", "samples"]
    if batched:
        leading.append("dispatches_per_sample")
        columns = [f"last_{column}" if column.startswith("event_") else f"batch_{column}"
                   for column in columns]
    print(*leading, *columns, sep="\t")
    for row in rows:
        if batched:
            row.insert(4, batch_size)
        print(*row, sep="\t")


if __name__ == "__main__":
    main()
