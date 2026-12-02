#!/usr/bin/env python3
"""Count older SurfaceFlinger frames queued before a target's fence is ready."""

import argparse
import csv
import importlib
import math
from pathlib import Path
import statistics
import subprocess
import sys
from collections import Counter


trace = importlib.import_module("summarize-frame-trace")


def reconstruct(events, matches, ring):
    stages = {frame: row for (frame, _), row in events.items()}
    desired = {int(actual): int(requested) for line in ring.read_text().splitlines()[1:]
               if line.strip() for requested, actual, _ in [line.split()]}
    last, first = matches[-1][0], min(stages)
    if first >= matches[0][0]:
        raise ValueError("trace needs a warm-up lead-in to observe earlier queued frames")
    previous_queue, previous_latch = 0, 0
    for frame in range(first, last + 1):
        event = stages.get(frame, {})
        if not {"Queue", "AcquireFenceSignaled", "Latch"} <= event.keys():
            raise ValueError(f"incomplete queue/acquire/latch history for frame {frame}")
        queue, latch = event["Queue"], event["Latch"]
        if not (previous_queue <= queue <= latch and previous_latch < latch):
            raise ValueError(f"out-of-order queue/latch history for frame {frame}")
        previous_queue, previous_latch = queue, latch

    rows = []
    for frame, _, queue, acquire, latch, present in matches:
        ready = max(queue, acquire)
        if ready > latch:
            raise ValueError(f"frame {frame} was latched before its fence was ready")
        oldest_pending = []
        for older in range(frame - 1, first - 1, -1):
            event = stages[older]
            if event["Latch"] <= ready:
                break
            if event["Queue"] <= ready:
                oldest_pending.append(event)
        if oldest_pending and oldest_pending[-1] is stages[first]:
            raise ValueError(f"trace begins inside queue backlog for frame {frame}")

        previous = stages[frame - 1]["Latch"]
        predecessor_wait = max(0, previous - ready)
        if desired[present] <= 0:
            raise ValueError(f"invalid desired timestamp for frame {frame}")
        rows.append((frame, desired[present], queue, acquire, ready, latch, present,
                     len(oldest_pending),
                     sum(event["AcquireFenceSignaled"] <= ready for event in oldest_pending),
                     predecessor_wait, latch - max(ready, previous)))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("processor")
    parser.add_argument("trace", type=Path)
    parser.add_argument("layer")
    parser.add_argument("ring", type=Path)
    args = parser.parse_args()

    try:
        events = trace.read_trace(args.processor, args.trace, args.layer)
        matches = trace.match_ring(events, args.ring)
        if len(matches) < 100:
            raise ValueError(f"only {len(matches)} matched frames")
        if any(current[0] != prior[0] + 1 for prior, current in zip(matches, matches[1:])):
            raise ValueError("ring-matched frame numbers are not consecutive")
        rows = reconstruct(events, matches, args.ring)
    except subprocess.CalledProcessError as error:
        parser.exit(1, f"{error.stderr}\n")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")

    writer = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
    writer.writerow(("frame", "desired_ns", "queue_ns", "acquire_ns", "available_ns", "latch_ns",
                     "present_ns", "queued_predecessors", "ready_predecessors",
                     "available_to_predecessor_latch_ns", "after_predecessor_or_available_ns"))
    writer.writerows(rows)
    print(f"matched {len(rows)} frames", file=sys.stderr)
    for name, index in (("queued_predecessors", 7), ("ready_predecessors", 8)):
        counts = Counter(row[index] for row in rows)
        print(f"{name} {dict(sorted(counts.items()))}", file=sys.stderr)
    for name, values in (
        ("desired_to_queue", [row[2] - row[1] for row in rows]),
        ("available_to_latch", [row[5] - row[4] for row in rows]),
        ("available_to_predecessor_latch", [row[9] for row in rows]),
        ("after_predecessor_or_available", [row[10] for row in rows]),
    ):
        ordered = sorted(values)
        p95 = ordered[math.ceil(len(ordered) * 0.95) - 1]
        print(f"{name}_ns p50={statistics.median(ordered)} p95={p95}", file=sys.stderr)


if __name__ == "__main__":
    main()
