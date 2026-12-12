#!/usr/bin/env python3
"""Match input-probe updates to SurfaceFlinger frames on the same monotonic clock."""

import argparse
import bisect
import csv
from operator import itemgetter
from pathlib import Path
import runpy
import subprocess
import sys
from collections import defaultdict

DISPLAY = Path(__file__).resolve().parent.parent
FRAME_TRACE = runpy.run_path(str(DISPLAY / "summarize-frame-trace.py"))
PRODUCER_TRACE = runpy.run_path(str(DISPLAY / "summarize-producer-trace.py"))
WINDOW_NS = 250_000_000
OUTPUT_COLUMNS = (
    "tap", "route", "inject_ns", "receive_ns", "commit_ns", "kwin_sequence", "kwin_begin_ns",
    "kwin_ack_ns", "sf_frame", "queue_ns", "acquire_ns", "latch_ns",
    "present_ns", "present_source",
)


def rows(path, types):
    for line in path.read_text().splitlines():
        fields = line.split("\t")
        if fields[0] in types:
            yield fields


def ring_by_acquire(path):
    acquired = defaultdict(set)
    lines = path.read_text().splitlines()
    if not lines or not 16_650_000 <= int(lines[0]) <= 16_690_000:
        raise ValueError(f"{path}: missing 60 Hz SurfaceFlinger period")
    for line in lines[1:]:
        if not line.strip():
            continue
        desired, actual, ready = map(int, line.split())
        if 0 < ready <= actual < (1 << 63) - 1 and ready != desired:
            acquired[ready].add(actual)
    return acquired


def finish_frame(candidate, candidates_by_acquire, ring):
    (number, _), stages = candidate
    queue = stages["Queue"]
    acquire = stages["AcquireFenceSignaled"]
    latch = stages["Latch"]
    presents = ring[acquire]
    if len(presents) != 1 or len(candidates_by_acquire[acquire]) != 1:
        raise ValueError(f"frame {number}: ambiguous or missing acquire match in trace and ring")
    present = next(iter(presents))
    traced_present = stages.get("PresentFenceSignaled")
    if not queue <= latch <= present or not acquire <= present:
        raise ValueError(f"frame {number}: invalid SurfaceFlinger timestamp ordering")
    if traced_present is not None and traced_present != present:
        raise ValueError(f"frame {number}: trace and ring present timestamps disagree")
    return (number, queue, acquire, latch, present, "trace+ring" if traced_present else "ring")


def queues_between(ordered, start, stop):
    """Select queues in [start, stop) without scanning the trace for each tap."""
    key = itemgetter(0)
    left = bisect.bisect_left(ordered, start, key=key)
    right = bisect.bisect_left(ordered, stop, lo=left, key=key)
    return [(identity, stages) for _, identity, stages in ordered[left:right]]


def unique_ack_frame(commit, ack, ordered, by_acquire, ring):
    candidates = queues_between(ordered, commit, ack + 1)
    if len(candidates) != 1:
        raise ValueError(f"{len(candidates)} SurfaceFlinger queues between commit and acknowledgement")
    if not {"AcquireFenceSignaled", *FRAME_TRACE["PRESENT_STAGES"]} <= candidates[0][1].keys():
        raise ValueError("SurfaceFlinger trace lacks a frame stage")
    return finish_frame(candidates[0], by_acquire, ring)


def analyze(processor, arm, path, allow_prior_producer_loss=False, unique_ack=False, discarded=None):
    if discarded is None:
        discarded = []
    layer = (path / "layer.txt").read_text().strip()
    frames = FRAME_TRACE["read_trace"](processor, path / "trace.pftrace", layer)
    ordered = []
    if arm == "native" or unique_ack:
        ordered = sorted((stages["Queue"], identity, stages)
                         for identity, stages in frames.items() if "Queue" in stages)
    by_acquire = defaultdict(list)
    for identity, stages in frames.items():
        if "AcquireFenceSignaled" in stages:
            by_acquire[stages["AcquireFenceSignaled"]].append((identity, stages))

    injections = [list(map(int, line.split("\t")))
                  for line in (path / "injected.tsv").read_text().splitlines()]
    client = path / "client.log"
    if arm == "native":
        commits = [(int(seq), "touch", int(event), int(receive), int(commit))
                   for _, seq, event, receive, commit in rows(client, {"tap"})]
        acknowledgements = {}
        producer = []
    else:
        commits = [(int(seq), route, int(event), int(receive), int(commit))
                   for _, seq, route, event, receive, commit in rows(client, {"commit"})
                   if int(seq) != 0]
        ack_rows = [
            (int(seq), int(stamp))
            for _, seq, stamp, _, _ in rows(client, {"ack"})
            if int(seq) != 0
        ]
        acknowledgements = dict(ack_rows)
        producer = [] if unique_ack else list(PRODUCER_TRACE["read_rows"](
            path / "producer.tsv", PRODUCER_TRACE["PRODUCER_COLUMNS"]))
        starts = [row["begin_ns"] for row in producer]
        if starts != sorted(set(starts)):
            raise ValueError("duplicate or out-of-order KWin begin timestamps")
        if len(acknowledgements) != len(ack_rows) or (not unique_ack and len(ack_rows) != len(injections)):
            raise ValueError("every injected tap must get one KWin acknowledgement")

    expected = list(range(1, len(injections) + 1))
    if not expected or [item[0] for item in commits] != expected:
        raise ValueError("input count or sequence differs from client commits")
    if arm == "anland":
        if unique_ack and acknowledgements.keys() - set(expected):
            raise ValueError("KWin acknowledgements include sequences without client commits")
        if not unique_ack and sorted(acknowledgements) != expected:
            raise ValueError("KWin acknowledgement sequences differ from client commits")

    previous_present = 0
    for injection, (tap, route, event_ms, receive, commit) in zip(injections, commits, strict=True):
        inject, down_ms, up, _ = injection
        if not previous_present < inject <= receive <= commit < inject + WINDOW_NS or up < inject:
            raise ValueError(f"tap {tap}: overlapping or invalid input timeline")
        ring = ring_by_acquire(path / f"ring-{tap}.txt")
        sequence = begin = ack = None
        if arm == "native":
            if event_ms != down_ms:
                raise ValueError(f"tap {tap}: Android did not deliver the injected event time")
            candidates = queues_between(ordered, commit, inject + WINDOW_NS)
        elif unique_ack:
            ack = acknowledgements.get(tap)
            try:
                if ack is None:
                    raise ValueError("missing KWin acknowledgement")
                if route != "touch" or not commit <= ack < inject + WINDOW_NS:
                    raise ValueError("expected a touch commit and acknowledgement within the input window")
                frame = unique_ack_frame(commit, ack, ordered, by_acquire, ring)
                present = frame[-2]
                if not ack <= present < inject + WINDOW_NS:
                    raise ValueError("actual present is outside the acknowledgement window")
            except ValueError as error:
                discarded.append((tap, str(error)))
                continue
            previous_present = present
            yield (tap, route, inject, receive, commit, sequence, begin, ack, *frame)
            continue
        else:
            # Anland's single pending output frame is acknowledged before the next handoff.
            # The feedback is KWin's monotonic completion time. SF still supplies actual present.
            ack = acknowledgements[tap]
            index = bisect.bisect_right(starts, ack) - 1
            if not 0 <= index < len(producer) - 1:
                raise ValueError(f"tap {tap}: KWin acknowledgement is outside the traced window")
            handoff = producer[index]
            following = producer[index + 1]
            sequence = handoff["sequence"]
            begin = handoff["begin_ns"]
            # A prior loss in a longer session can precede this tap by many
            # frames. Require a recorded handoff from before the commit and a
            # contiguous, loss-free producer sequence through the next frame.
            prior = bisect.bisect_left(starts, commit) - 1
            window = producer[prior:index + 2] if prior >= 0 else []
            has_loss = bool(handoff["dropped"] or following["dropped"])
            if has_loss and allow_prior_producer_loss:
                has_loss = not window or any(
                    right["sequence"] != left["sequence"] + 1 or right["dropped"] != left["dropped"]
                    for left, right in zip(window, window[1:])
                )
            if (not commit <= begin <= handoff["send_ns"] <= handoff["return_ns"] <= ack
                    or following["sequence"] != sequence + 1
                    or following["socket_inode"] != handoff["socket_inode"]
                    or handoff["status"] != "ok" or has_loss):
                raise ValueError(f"tap {tap}: KWin handoff is incomplete or ambiguous")
            candidates = by_acquire[handoff["acquire_ns"]]
        if len(candidates) != 1 or not all(
                key in candidates[0][1] for key in ("Queue", "AcquireFenceSignaled", "Latch")):
            raise ValueError(f"tap {tap}: expected one complete SurfaceFlinger update")
        frame = finish_frame(candidates[0], by_acquire, ring)
        present = frame[-2]
        if not commit <= frame[1] <= present < inject + WINDOW_NS:
            raise ValueError(f"tap {tap}: SurfaceFlinger response is outside the input window")
        previous_present = present
        yield (tap, route, inject, receive, commit, sequence, begin, ack, *frame)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("processor")
    parser.add_argument("arm", choices=("native", "anland"))
    parser.add_argument("run", type=Path)
    parser.add_argument("--allow-prior-producer-loss", action="store_true")
    parser.add_argument("--unique-ack", action="store_true",
                        help="match a unique SurfaceFlinger queue between an Anland commit and its acknowledgement")
    args = parser.parse_args()
    if args.unique_ack and (args.arm != "anland" or args.allow_prior_producer_loss):
        parser.error("--unique-ack applies to Anland without a producer trace")

    discarded = []
    try:
        results = list(analyze(args.processor, args.arm, args.run, args.allow_prior_producer_loss,
                               args.unique_ack, discarded))
    except subprocess.CalledProcessError as error:
        parser.exit(1, f"{error.stderr}\n")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    if args.unique_ack:
        for tap, reason in discarded:
            print(f"discarded tap {tap}: {reason}", file=sys.stderr)
        print(f"accepted={len(results)} discarded={len(discarded)}", file=sys.stderr)
    writer = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
    writer.writerow(OUTPUT_COLUMNS)
    writer.writerows(results)
    return 0 if results else 1


if __name__ == "__main__":
    raise SystemExit(main())
