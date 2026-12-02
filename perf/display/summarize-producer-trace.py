#!/usr/bin/env python3
"""Match KWin observations to SurfaceFlinger frames by the exact sync_file signal time."""

import argparse
import csv
import math
import statistics
import sys
from collections import defaultdict
from pathlib import Path


PRODUCER_COLUMNS = ("sequence", "begin_ns", "send_ns", "return_ns", "socket_inode",
                    "acquire_ns", "dropped", "status")
SURFACEFLINGER_COLUMNS = ("frame", "buffer_id", "queue_ns", "acquire_ns", "latch_ns",
                         "present_ns")


def read_rows(path, columns):
    with path.open(newline="") as source:
        reader = csv.DictReader(source, delimiter="\t")
        if tuple(reader.fieldnames or ()) != columns:
            raise ValueError(f"{path}: unexpected header")
        for line, row in enumerate(reader, start=2):
            if None in row or any(value is None for value in row.values()):
                raise ValueError(f"{path}:{line}: incomplete or malformed row")
            yield {key: value if key == "status" else int(value) for key, value in row.items()}


def match(producer_rows, surfaceflinger_rows):
    fences = defaultdict(list)
    for producer in producer_rows:
        if producer["status"] == "ok":
            fences[producer["acquire_ns"]].append(producer)

    rows = []
    seen_acquires = set()
    for frame in surfaceflinger_rows:
        acquire = frame["acquire_ns"]
        if acquire in seen_acquires:
            raise ValueError(f"duplicate SurfaceFlinger acquire timestamp {acquire}")
        seen_acquires.add(acquire)
        candidates = fences[acquire]
        if len(candidates) != 1:
            raise ValueError(f"SurfaceFlinger frame {frame['frame']} has {len(candidates)} "
                             f"successful KWin observations for acquire {acquire}")
        producer = candidates[0]
        queue, latch, present = (frame[f"{name}_ns"] for name in ("queue", "latch", "present"))
        start, send, returned = (producer[f"{name}_ns"] for name in ("begin", "send", "return"))
        if (not 0 < start <= send <= queue <= latch <= present or returned < send or
                not 0 < acquire <= present or frame["frame"] <= 0 or frame["buffer_id"] <= 0 or
                producer["sequence"] <= 0 or producer["socket_inode"] <= 0):
            raise ValueError(f"invalid timing or identity for SurfaceFlinger frame {frame['frame']}")
        if producer["dropped"] != 0:
            raise ValueError(f"lost KWin observations before capture of frame {frame['frame']}")
        if rows:
            previous_frame, previous_producer = rows[-1]
            if (frame["frame"] != previous_frame["frame"] + 1 or
                    present <= previous_frame["present_ns"] or
                    producer["sequence"] != previous_producer["sequence"] + 1 or
                    start < previous_producer["return_ns"] or
                    producer["socket_inode"] != previous_producer["socket_inode"]):
                raise ValueError(f"sequence gap or fence socket change at frame {frame['frame']}")
        rows.append((frame, producer))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("producer", type=Path, help="KWin observation TSV")
    parser.add_argument("surfaceflinger", type=Path, help="same-session matched SurfaceFlinger TSV")
    parser.add_argument("--min-frames", type=int, default=100)
    args = parser.parse_args()
    if args.min_frames < 2:
        parser.error("--min-frames must be at least 2")

    try:
        rows = match(read_rows(args.producer, PRODUCER_COLUMNS),
                     read_rows(args.surfaceflinger, SURFACEFLINGER_COLUMNS))
        if len(rows) < args.min_frames:
            raise ValueError(f"only {len(rows)} exact matches (need {args.min_frames})")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")

    producer_output = ("sequence", "begin_ns", "send_ns", "return_ns", "socket_inode")
    writer = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
    writer.writerow(SURFACEFLINGER_COLUMNS + producer_output)
    for frame, producer in rows:
        writer.writerow([frame[key] for key in SURFACEFLINGER_COLUMNS] +
                        [producer[key] for key in producer_output])

    print(f"matched {len(rows)} consecutive KWin and SurfaceFlinger frames", file=sys.stderr)
    timestamps = [frame | producer for frame, producer in rows]
    for start, end in (("begin_ns", "send_ns"), ("send_ns", "return_ns"),
                       ("send_ns", "queue_ns"), ("begin_ns", "queue_ns"),
                       ("queue_ns", "acquire_ns"), ("acquire_ns", "latch_ns"),
                       ("begin_ns", "latch_ns"), ("begin_ns", "present_ns")):
        values = sorted(row[end] - row[start] for row in timestamps)
        p95 = values[math.ceil(len(values) * 0.95) - 1]
        print(f"{start[:-3]}_to_{end[:-3]}_ns p50={statistics.median(values)} p95={p95}",
              file=sys.stderr)


if __name__ == "__main__":
    main()
