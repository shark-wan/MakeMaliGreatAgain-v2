#!/usr/bin/env python3
"""Count target-layer SurfaceFlinger readiness markers in matched frame windows."""

import argparse
from bisect import bisect_left
from collections import Counter
import csv
from pathlib import Path
import subprocess


QUERY = """
INCLUDE PERFETTO MODULE time.conversion;
SELECT TO_MONOTONIC(s.ts) AS monotonic_ns, s.name, t.tid, p.pid
FROM slice s JOIN thread_track tt ON tt.id = s.track_id
JOIN thread t USING (utid) JOIN process p USING (upid)
WHERE s.name GLOB 'hasPendingBuffer *'
   OR s.name GLOB '*NotReadyBarrier*'
   OR s.name GLOB '*fence unsignaled*'
   OR s.name GLOB '*desiredPresentTime*'
   OR s.name GLOB '*frameIsEarly*'
   OR s.name GLOB '*VsyncValid*'
ORDER BY s.ts;
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("processor")
    parser.add_argument("trace", type=Path)
    parser.add_argument("layer", help="exact SurfaceFlinger buffer layer name")
    parser.add_argument("surfaceflinger_pid", type=int)
    parser.add_argument("backlog", type=Path, help="same-run summarize-frame-backlog.py TSV")
    args = parser.parse_args()

    try:
        result = subprocess.run(
            [args.processor, "query", "--quiet", "--format", "csv", str(args.trace), QUERY],
            capture_output=True, text=True, check=True,
        )
        markers = []
        marker_types = Counter()
        for event in csv.DictReader(result.stdout.splitlines()):
            if event["pid"] != str(args.surfaceflinger_pid):
                continue
            timestamp = int(event["monotonic_ns"])
            marker_types[event["name"].split()[0]] += 1
            if event["tid"] == event["pid"] and event["name"] == f"hasPendingBuffer {args.layer}":
                markers.append(timestamp)

        with args.backlog.open() as stream:
            frames = list(csv.DictReader(stream, delimiter="\t"))
        if not frames:
            raise ValueError("empty backlog TSV")
        first, last = int(frames[0]["queue_ns"]), int(frames[-1]["present_ns"])
        if not first < last or not markers or not first <= markers[-1] or not markers[0] < last:
            raise ValueError("no target-layer markers overlap the selected frame window")

        print(f"target hasPendingBuffer events in trace\t{len(markers)}")
        print(f"target hasPendingBuffer events in frame window\t"
              f"{bisect_left(markers, last) - bisect_left(markers, first)}")
        for name, count in sorted(marker_types.items()):
            print(f"SurfaceFlinger {name} markers in trace\t{count}")

        counts = Counter()
        for frame in frames:
            start, end = int(frame["available_ns"]), int(frame["latch_ns"])
            previous = start + int(frame["available_to_predecessor_latch_ns"])
            if not start <= previous <= end:
                raise ValueError(f"invalid latch timestamps for frame {frame['frame']}")
            initial_count = bisect_left(markers, start)
            counts[int(frame["ready_predecessors"]),
                   bisect_left(markers, previous) - initial_count,
                   bisect_left(markers, end) - initial_count] += 1
        print("ready_predecessors\tmarkers_before_previous_latch\tmarkers_before_latch\tframes")
        for group, count in sorted(counts.items()):
            print("\t".join(map(str, (*group, count))))
    except subprocess.CalledProcessError as error:
        parser.exit(1, error.stderr)
    except (OSError, KeyError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
