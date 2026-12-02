#!/usr/bin/env python3
"""Calculate run, pooled and paired BufferQueue A/B latency percentiles."""

import argparse
import csv
import math
import statistics
import sys
from collections import defaultdict
from pathlib import Path

PAIRS = (1, 2, 3)


def latency_rows(path, workload):
    is_touch = workload == "touch"
    columns = ("queue_ns", "acquire_ns", "latch_ns", "present_ns", "inject_ns" if is_touch else "frame")
    with path.open() as stream:
        frames = [
            {key: int(row[key]) for key in columns}
            for row in csv.DictReader(stream, delimiter="\t")
        ]
    if (is_touch and len(frames) != 8) or (not is_touch and len(frames) < 100):
        raise ValueError(f"{path}: unexpected matched frame count {len(frames)}")

    intervals = {
        "queue_to_latch": ("queue_ns", "latch_ns"),
        "acquire_to_latch": ("acquire_ns", "latch_ns"),
        "latch_to_present": ("latch_ns", "present_ns"),
        "queue_to_present": ("queue_ns", "present_ns"),
    }
    if is_touch:
        intervals["synthetic_to_present"] = ("inject_ns", "present_ns")
    samples = {label: [frame[end] - frame[start] for frame in frames]
               for label, (start, end) in intervals.items()}
    if workload == "continuous":
        samples["present_interval"] = [
            current["present_ns"] - previous["present_ns"]
            for previous, current in zip(frames, frames[1:])
        ]
        missing = frames[-1]["frame"] - frames[0]["frame"] + 1 - len(frames)
    else:
        missing = 0
    return samples, missing


def percentiles(samples):
    ordered = sorted(samples)
    return tuple(f"{value / 1_000_000:.6f}" for value in (
        statistics.median(ordered),
        ordered[math.ceil(len(ordered) * .95) - 1],
        ordered[math.ceil(len(ordered) * .99) - 1],
    ))


def summarize(root, writer):
    pooled = defaultdict(list)
    pair_medians = defaultdict(dict)
    record_count = defaultdict(int)
    for pair in PAIRS:
        for depth in (2, 1):
            for workload in ("continuous", "touch"):
                directory = root / f"pair{pair}-plus{depth}" / workload
                samples, missing = latency_rows(directory / "matched.tsv", workload)
                record_count[workload, depth] += missing
                for metric, values in samples.items():
                    writer.writerow(("run", pair, depth, workload, metric, len(values), missing,
                                     *percentiles(values)))
                    pooled[workload, depth, metric].extend(values)
                    pair_medians[workload, metric, pair][depth] = statistics.median(values)

    for (workload, depth, metric), values in pooled.items():
        writer.writerow(("pooled", "", depth, workload, metric, len(values),
                         record_count[workload, depth], *percentiles(values)))

    deltas = defaultdict(list)
    for (workload, metric, pair), medians in pair_medians.items():
        delta = medians[2] - medians[1]
        deltas[workload, metric].append(delta)
        writer.writerow(("paired_p50_delta_plus2_minus_plus1", pair, "", workload, metric,
                         "", "", f"{delta / 1_000_000:.6f}", "", ""))
    for (workload, metric), values in deltas.items():
        writer.writerow(("median_of_paired_p50_deltas", "", "", workload, metric, len(values), "",
                         f"{statistics.median(values) / 1_000_000:.6f}", "", ""))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    writer = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
    writer.writerow(("scope", "pair", "extra_buffers", "workload", "metric", "samples",
                     "missing_frame_numbers", "p50_ms", "p95_ms", "p99_ms"))
    try:
        summarize(args.output, writer)
    except (KeyError, OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
