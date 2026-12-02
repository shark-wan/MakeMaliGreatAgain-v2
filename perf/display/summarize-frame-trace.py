#!/usr/bin/env python3
"""Join Perfetto graphics frame events with exact SurfaceFlinger ring timestamps."""

import argparse
import csv
import math
import statistics
import subprocess
import sys
from collections import defaultdict
from pathlib import Path


PRESENT_STAGES = ("Queue", "Latch", "PresentFenceSignaled")
QUERY = """
INCLUDE PERFETTO MODULE time.conversion;
SELECT track.name AS buffer_track,
       EXTRACT_ARG(slice.arg_set_id, 'frame_number') AS frame,
       slice.name AS stage,
       TO_MONOTONIC(slice.ts + slice.dur) AS monotonic_ns
FROM slice JOIN track ON slice.track_id = track.id
WHERE track.type = 'graphics_frame_event'
  AND track.name GLOB 'Buffer: *'
  AND EXTRACT_ARG(slice.arg_set_id, 'layer_name') = '{layer}'
  AND slice.name IN ('Queue', 'AcquireFenceSignaled', 'Latch', 'PresentFenceSignaled')
  AND slice.dur >= 0;
"""


def read_trace(processor, trace, layer):
    query = QUERY.format(layer=layer.replace("'", "''"))
    result = subprocess.run([processor, "query", "--quiet", "--format", "csv",
                             str(trace), query], capture_output=True, text=True, check=True)
    frames = defaultdict(dict)
    for row in csv.DictReader(result.stdout.splitlines()):
        frame = int(row["frame"])
        stamp = int(row["monotonic_ns"])
        if frame <= 0 or stamp <= 0:
            raise ValueError("invalid frame number or timestamp in target layer")
        buffer_id = int(row["buffer_track"].split(" ", 2)[1])
        stages = frames[frame, buffer_id]
        stage = row["stage"]
        if stage in stages:
            raise ValueError(f"duplicate {stage} for frame {frame}, buffer {buffer_id}")
        stages[stage] = stamp
    if len(frames) != len({frame for frame, _ in frames}):
        raise ValueError("frame numbers recur across buffers in the target layer")
    return frames


def match_ring(frames, ring, allow_present_only=False):
    presented = {}
    for (frame, buffer_id), stages in frames.items():
        if not all(name in stages for name in PRESENT_STAGES):
            continue
        queue, latch, present = (stages[name] for name in PRESENT_STAGES)
        acquire = stages.get("AcquireFenceSignaled")
        if not allow_present_only and acquire is None:
            continue
        if (not queue <= latch <= present or (acquire is not None and acquire > present)
                or present in presented):
            raise ValueError(f"invalid or ambiguous presentation for frame {frame}")
        presented[present] = (frame, buffer_id, queue, acquire, latch, present)

    rows = []
    for line in ring.read_text().splitlines()[1:]:
        if not line.strip():
            continue
        desired, actual, ready = map(int, line.split())
        if not 0 < actual < (1 << 63) - 1 or not 0 < ready <= actual:
            continue
        if ready == desired and not allow_present_only:
            continue
        matched = presented.get(actual)
        if matched is None or (ready != desired and ready != matched[3]):
            raise ValueError(f"no exact trace match for ring row {desired}/{actual}/{ready}")
        if rows and (rows[-1][0] >= matched[0] or rows[-1][5] >= actual):
            raise ValueError("ring contains a repeated or out-of-order frame")
        rows.append(matched)
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("processor", help="path to the Perfetto trace_processor executable")
    parser.add_argument("trace", type=Path)
    parser.add_argument("layer", help="exact target layer name")
    parser.add_argument("ring", type=Path, help="same-session SurfaceFlinger --latency ring")
    parser.add_argument("--min-frames", type=int, default=100)
    parser.add_argument("--allow-present-only", action="store_true",
                        help="match by actual present when the ring repeats desired in place of acquire")
    args = parser.parse_args()
    if args.min_frames < 2:
        parser.error("--min-frames must be at least 2")

    try:
        frames = read_trace(args.processor, args.trace, args.layer)
        rows = match_ring(frames, args.ring, args.allow_present_only)
        if len(rows) < args.min_frames:
            raise ValueError(f"only {len(rows)} exact matches (need {args.min_frames})")
    except subprocess.CalledProcessError as error:
        parser.exit(1, f"{error.stderr}\n")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")

    writer = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
    writer.writerow(["frame", "buffer_id", "queue_ns", "acquire_ns", "latch_ns", "present_ns"])
    writer.writerows(rows)
    print(f"matched {len(rows)} ring frames from {len(frames)} trace frames", file=sys.stderr)
    for label, start, end in (("queue_to_latch", 2, 4), ("latch_to_present", 4, 5),
                              ("queue_to_present", 2, 5), ("acquire_to_present", 3, 5)):
        values = sorted(row[end] - row[start] for row in rows if row[start] is not None)
        if not values:
            print(f"{label}_ns unavailable", file=sys.stderr)
            continue
        p95 = values[math.ceil(len(values) * 0.95) - 1]
        print(f"{label}_ns p50={statistics.median(values)} p95={p95}", file=sys.stderr)


if __name__ == "__main__":
    main()
