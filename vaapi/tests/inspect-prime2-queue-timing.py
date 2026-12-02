#!/usr/bin/env python3
"""Validate and compare 300-frame FFmpeg PRIME2 export runs at queue depths 1 and 2."""

import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import re
from statistics import median


FRAME_COUNT = 300
RUNS = (("verify-1", 1), ("verify-2", 2), ("01-depth-1", 1),
        ("02-depth-2", 2), ("03-depth-2", 2), ("04-depth-1", 1))
SESSION = re.compile(r"\[(\d+)\]\s*$")


def fixture_pts(path):
    events = json.loads(path.read_text())["packets_and_frames"]
    packets = [int(entry["pts"]) for entry in events if entry["type"] == "packet"]
    frames = [entry for entry in events if entry["type"] == "frame"]
    pts = [int(entry["pts"]) for entry in frames]
    if (len(pts) != FRAME_COUNT or len(packets) != FRAME_COUNT or pts != packets or
            any(current <= earlier for earlier, current in zip(pts, pts[1:])) or
            any(int(entry["pts"]) != int(entry["dts"])
                for entry in events if entry["type"] == "packet") or
            any(entry["pict_type"] not in {"I", "P"} for entry in frames)):
        raise ValueError("fixture must provide 300 ordered AVC I/P packets and frames with matching PTS")
    return pts


def read_events(path, markers):
    events = defaultdict(list)
    with path.open(encoding="utf-8", errors="replace") as log:
        for line in log:
            for marker in markers:
                before, found, fields = line.partition(marker + " ")
                if not found:
                    continue
                if not line.endswith("\n"):
                    raise ValueError(f"{path}: incomplete {marker} record")
                items = [field.split("=", 1) for field in fields.split()]
                values = dict(items)
                if len(values) != len(items):
                    raise ValueError(f"{path}: duplicate field in {marker}")
                events[marker].append((before, values))
                break
    return events


def ordered(events, key):
    rows = [row for _, row in events]
    if [int(row[key]) for row in rows] != list(range(1, FRAME_COUNT + 1)):
        raise ValueError(f"incomplete or unordered {key} sequence")
    return rows


def surface(row):
    value = int(row["surface"], 0)
    if not 0 <= value < 0xffffffff:
        raise ValueError(f"invalid VA surface {value:#x}")
    return value


def duration_summary(values):
    values = sorted(values)
    return {"count": len(values), "p50": median(values),
            "p95": values[math.ceil(len(values) * 0.95) - 1]}


def inspect_run(directory, label, depth, pts):
    verify = label.startswith("verify-")
    output = read_events(directory / f"{label}.stdout",
                         ("prime2-run", "prime2-queue", "prime2-export", "prime2-download"))
    driver = read_events(directory / f"{label}.stderr", ("prime2-submit", "mmga-decode-export"))
    codec = read_events(directory / f"{label}.codec.log", ("mmga-decode-input", "mmga-decode-output"))
    sessions = {SESSION.search(prefix).group(1) if SESSION.search(prefix) else None
                for events in codec.values() for prefix, _ in events}
    if len(sessions) != 1 or None in sessions:
        raise ValueError("expected one MediaCodec session")

    runs = output["prime2-run"]
    if len(runs) != 1 or int(runs[0][1]["frames"]) != FRAME_COUNT:
        raise ValueError("expected one complete prime2-run")
    run_start, run_done = (int(runs[0][1][field]) for field in ("start_us", "done_us"))
    frames = ordered(output["prime2-queue"], "frame")
    if [int(row["pts"]) for row in frames] != pts:
        raise ValueError("FFmpeg frame PTS differ from the fixture")
    submissions = [row for _, row in driver["prime2-submit"]]
    if len(submissions) != FRAME_COUNT or len({int(row["context"], 0) for row in submissions}) != 1:
        raise ValueError("expected 300 VA submissions in one decoder context")
    inputs = ordered(codec["mmga-decode-input"], "unit")
    decoded = ordered(codec["mmga-decode-output"], "unit")
    exports = defaultdict(list)
    for _, row in output["prime2-export"]:
        exports[int(row["frame"])].append(row)
    if set(exports) != set(range(1, FRAME_COUNT + 1)):
        raise ValueError("PRIME2 export frame numbers do not match the fixture")
    downloads = ordered(output["prime2-download"], "frame") if verify else []
    if not verify and output["prime2-download"]:
        raise ValueError("export-only run performed a download")
    mesa = ordered(driver["mmga-decode-export"], "unit") if not verify else []

    received = [int(frame["received_us"]) for frame in frames]
    checked = [int(frame["verify_done_us"]) for frame in frames]
    timings = defaultdict(list)
    for i, (frame, submit, inp, out) in enumerate(zip(frames, submissions, inputs, decoded)):
        unit = i + 1
        receive_us, verify_start_us, verify_done_us = (
            int(frame[field]) for field in ("received_us", "verify_start_us", "verify_done_us"))
        submit_start, submit_done = (int(submit[field]) for field in ("start_ns", "done_ns"))
        queue_start, queue_done = (int(inp[field]) for field in ("queue_start_ns", "queue_done_ns"))
        dequeue, delivered = (int(out[field]) for field in ("dequeue_ns", "delivered_ns"))
        if (not 0 < run_start <= receive_us <= verify_start_us <= verify_done_us <= run_done or
                not run_start * 1000 <= submit_start <= submit_done < (receive_us + 1) * 1000 or
                int(submit["status"]) != 0 or out["transport"] != "shm" or
                not submit_start <= queue_start <= queue_done or
                not queue_start <= dequeue < (verify_done_us + 1) * 1000 or delivered < dequeue or
                (i and submit_start < timings["submit_done_ns"][-1])):
            raise ValueError(f"frame {unit}: invalid VA, MediaCodec or probe timing")

        # Depth 2 receives the next reference before checking this one. Once the
        # previous reference has been checked, the following receive can proceed.
        if ((i and (received[i - 1] > receive_us or checked[i - 1] > verify_start_us)) or
                (i + depth < FRAME_COUNT and verify_done_us > received[i + depth]) or
                (depth == 2 and i + 1 < FRAME_COUNT and received[i + 1] > verify_start_us)):
            raise ValueError(f"frame {unit}: receive/export order disagrees with depth {depth}")

        rows = exports[unit]
        if [row["layout"] for row in rows] != (["composed", "separate"] if verify else ["separate"]):
            raise ValueError(f"frame {unit}: unexpected PRIME2 exports")
        boundary_us = verify_start_us
        if verify:
            download = downloads[i]
            boundary_us = int(download["done_us"])
            if not verify_start_us == int(download["start_us"]) <= boundary_us:
                raise ValueError(f"frame {unit}: invalid download timing")
            timings["download_us"].append(boundary_us - verify_start_us)

        for row in rows:
            start, done = (int(row[field]) for field in ("start_us", "done_us"))
            if (int(row["status"]) != 0 or surface(row) != surface(submit) or
                    not boundary_us <= start <= done <= verify_done_us):
                raise ValueError(f"frame {unit}: PRIME2 export timing or surface disagrees with VA submission")
            timings[f"export_{row['layout']}_us"].append(done - start)
            boundary_us = done

        if not verify:
            exp = mesa[i]
            exp_start, staged, ready, copy_start, copy_done, sync_done, exp_done = (
                int(exp[field]) for field in ("export_start_ns", "received_ns", "ready_ns", "copy_start_ns",
                                             "copy_done_ns", "sync_done_ns", "export_done_ns"))
            if (surface(exp) != surface(submit) or not start * 1000 <= exp_start <= exp_done < (done + 1) * 1000 or
                    not dequeue <= staged <= ready <= copy_start or
                    not exp_start <= copy_start <= copy_done <= sync_done <= exp_done):
                raise ValueError(f"frame {unit}: Mesa export does not match probe timing and surface")
            timings["mesa_export_us"].append((exp_done - exp_start) / 1000)
            timings["mesa_wait_for_dequeue_us"].append(max(0, dequeue - exp_start) / 1000)
            timings["mesa_copy_us"].append((copy_done - copy_start) / 1000)

        timings["submit_start_ns"].append(submit_start)
        timings["submit_done_ns"].append(submit_done)
        timings["dequeue_ns"].append(dequeue)
        timings["export_start_us"].append(int(rows[0]["start_us"]))
        timings["export_done_us"].append(boundary_us)
        timings["va_submit_us"].append((submit_done - submit_start) / 1000)
        timings["codec_queue_us"].append((queue_done - queue_start) / 1000)
        timings["codec_to_dequeue_us"].append((dequeue - queue_start) / 1000)
        timings["codec_publish_us"].append((delivered - dequeue) / 1000)
        timings["receive_to_export_done_us"].append(boundary_us - receive_us)
        timings["verify_us"].append(verify_done_us - verify_start_us)

    starts, ends, dequeues = (timings[field] for field in ("submit_start_ns", "submit_done_ns", "dequeue_ns"))
    export_starts, export_ends = (timings[field] for field in ("export_start_us", "export_done_us"))
    previous_dequeue = [(when - previous) / 1000 for when, previous in zip(starts[1:], dequeues)]
    previous_export_start = [(when - previous * 1000) / 1000
                             for when, previous in zip(starts[1:], export_starts)]
    previous_export_done = [(when - previous * 1000) / 1000
                            for when, previous in zip(starts[1:], export_ends)]
    run_span = run_done - run_start
    submit_span = (ends[-1] - starts[0]) / 1000
    export_span = export_ends[-1] - export_ends[0]
    if min(run_span, submit_span, export_span) <= 0:
        raise ValueError("run, VA submission or export span is empty")

    return {
        "depth": depth,
        "frames": FRAME_COUNT,
        "codec_session": int(next(iter(sessions))),
        "run_span_us": run_span,
        "va_submit_span_us": submit_span,
        "export_span_us": export_span,
        "run_fps": FRAME_COUNT * 1_000_000 / run_span,
        "va_submit_span_fps": FRAME_COUNT * 1_000_000 / submit_span,
        "steady_export_fps": (FRAME_COUNT - 1) * 1_000_000 / export_span,
        "first_frame_us": {"receive": received[0] - run_start,
                           "export_done": export_ends[0] - run_start,
                           "verify_done": checked[0] - run_start},
        "p50_p95_us": {key: duration_summary(values) for key, values in timings.items()
                       if key not in {"submit_start_ns", "submit_done_ns", "dequeue_ns",
                                      "export_start_us", "export_done_us"}},
        "adjacent_overlap": {
            "pairs": FRAME_COUNT - 1,
            "submit_starts_before_previous_dequeue": sum(value < 0 for value in previous_dequeue),
            "submit_finishes_before_previous_dequeue": sum(end < previous for end, previous in zip(ends[1:], dequeues)),
            "submit_starts_before_previous_export_start": sum(value < 0 for value in previous_export_start),
            "submit_starts_before_previous_export_done": sum(value < 0 for value in previous_export_done),
            "submit_start_minus_previous_dequeue_us": duration_summary(previous_dequeue),
            "submit_start_minus_previous_export_start_us": duration_summary(previous_export_start),
            "submit_start_minus_previous_export_done_us": duration_summary(previous_export_done),
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run_directory", type=Path)
    parser.add_argument("fixture_ffprobe_json", type=Path)
    args = parser.parse_args()
    label = "fixture"
    try:
        pts = fixture_pts(args.fixture_ffprobe_json)
        report = {}
        for label, depth in RUNS:
            report[label] = inspect_run(args.run_directory, label, depth, pts)
    except (KeyError, OSError, ValueError, TypeError) as error:
        parser.error(f"{label}: {error}")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
