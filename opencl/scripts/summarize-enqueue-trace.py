#!/usr/bin/env python3
"""Match trace-on clvk enqueues to vector-add wall batches."""

import argparse
import csv
import math
import statistics
import sys
from pathlib import Path


WARMUP = 5
STAGES = (
    "validation", "command", "data_dependencies", "queue_lock",
    "command_buffer_begin", "pool_lock", "descriptors", "specialization",
    "pipeline", "vulkan_recording", "barrier", "queued_timestamp",
    "batch_end", "early_flush",
)
ACTIONS = ("descriptor_reuse", "pipeline_hit", "query_pool")
DESCRIPTOR_STAGES = ("descriptor_alloc", "descriptor_update")
TRACE_COLUMNS = (
    "begin_ns", "wall_ns", "thread_cpu_ns", "event_requested",
    *STAGES, *DESCRIPTOR_STAGES, *ACTIONS,
)


def load(path):
    threads = set()
    traces = []
    batches = []
    headers = 0
    reports = 0
    width = 1
    lines = path.read_text().splitlines()
    if "VECTOR_ADD_RESULT=PASS" not in lines:
        raise ValueError("vector-add did not pass")
    for line in lines:
        key, sep, value = line.partition("=")
        if not sep:
            continue
        if key == "MMGA_ENQUEUE_COLUMNS":
            tid, *columns = value.split(",")
            if tuple(columns) != TRACE_COLUMNS:
                raise ValueError("unexpected trace columns")
            threads.add(int(tid))
            headers += 1
        elif key == "MMGA_ENQUEUE":
            tid, *fields = map(int, value.split(","))
            if len(fields) != len(TRACE_COLUMNS) or min(fields) < 0:
                raise ValueError("invalid trace interval")
            threads.add(tid)
            traces.append(dict(zip(TRACE_COLUMNS, fields)))
        elif key == "MMGA_ENQUEUE_DROPPED":
            tid, dropped = map(int, value.split(","))
            if dropped:
                raise ValueError(f"trace dropped {dropped} rows")
            threads.add(tid)
            reports += 1
        elif key == "PROFILE_BATCH_SIZE":
            width = int(value)
        elif key == "PROFILE_SAMPLE":
            index, enqueue, flush, wait = map(int, value.split(","))
            if index != len(batches) or min(enqueue, flush, wait) < 0:
                raise ValueError("invalid wall sample")
            batches.append(enqueue)
    if headers != 1 or reports != 1 or len(threads) != 1:
        raise ValueError("expected one complete trace thread")
    if not batches or width not in (1, 8) or len(traces) != (WARMUP + len(batches)) * width:
        raise ValueError("trace count disagrees with probe samples and warmup")
    if any(a["begin_ns"] + a["wall_ns"] > b["begin_ns"] for a, b in zip(traces, traces[1:])):
        raise ValueError("trace calls overlap or are out of order")
    for index, trace in enumerate(traces):
        if trace["event_requested"] != int(index % width == width - 1):
            raise ValueError("trace event sequence disagrees with batch width")
        if trace["query_pool"]:
            raise ValueError("a wall-only sample created a device query pool")
        if sum(trace[stage] for stage in DESCRIPTOR_STAGES) > trace["descriptors"]:
            raise ValueError("descriptor substage intervals exceed descriptor setup")
    measured = traces[WARMUP * width:]
    return width, batches, [measured[i:i + width] for i in range(0, len(measured), width)]


def summarize(path):
    width, batches, traces = load(path)
    distributions = {"app_enqueue": batches}
    for metric in ("wall_ns", "thread_cpu_ns", *STAGES, *DESCRIPTOR_STAGES):
        distributions[metric] = [sum(call[metric] for call in batch) for batch in traces]
    residuals = [
        wall - sum(distributions[stage][i] for stage in STAGES)
        for i, wall in enumerate(distributions["wall_ns"])
    ]
    if min(residuals) < 0 or any(inner > outer for inner, outer in zip(distributions["wall_ns"], batches)):
        raise ValueError("stages or API intervals exceed their enclosing batch")
    distributions["unattributed"] = residuals
    counts = [sum(call[action] for batch in traces for call in batch) for action in ACTIONS]
    for metric, values in distributions.items():
        yield (path.name, width, len(batches), metric, statistics.median(values),
               sorted(values)[math.ceil(len(values) * 0.95) - 1], *counts)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("logs", nargs="+", type=Path)
    args = parser.parse_args()
    rows = []
    for path in args.logs:
        try:
            rows.extend(summarize(path))
        except (OSError, ValueError) as error:
            parser.exit(1, f"{path}: {error}\n")
    writer = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
    writer.writerow(("log", "dispatches", "samples", "metric", "p50_ns", "p95_ns", *ACTIONS))
    writer.writerows(rows)


if __name__ == "__main__":
    main()
