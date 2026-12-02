#!/usr/bin/env python3
"""Join MediaCodec, Mesa and Firefox timing for one CFR AVC I/P clip."""

import argparse
from collections import defaultdict
from importlib import import_module
import json
from pathlib import Path
import re


rdd = import_module("inspect-firefox-rdd-vaapi")
SESSION = re.compile(r"\[(\d+)\]\s*$")
DESCRIPTOR = re.compile(r"VA-API descriptor pts_us=(\d+) export_us=([\d.]+) .*sync_status=0$")


def read_events(path, marker):
    with path.open(encoding="utf-8", errors="replace") as log:
        for line in log:
            before, found, fields = line.partition(marker + " ")
            if found:
                if not line.endswith("\n"):
                    raise ValueError(f"{path}: incomplete {marker} record")
                yield before, dict(field.split("=", 1) for field in fields.split())


def add_unique(records, key, value):
    if key in records:
        raise ValueError(f"duplicate timing event for {key}")
    records[key] = value


def collect_daemon(path, marker):
    records = {}
    for prefix, fields in read_events(path, marker):
        session = SESSION.search(prefix)
        if session is None:
            raise ValueError(f"{path}: missing MediaCodec session")
        key = (int(session[1]), int(fields["unit"]))
        add_unique(records, key, fields)
    return records


def collect_browser(paths):
    frames = {}
    pids = set()
    for path in paths:
        with path.open(encoding="utf-8", errors="replace") as log:
            for line in log:
                event = rdd.RDD_LOG.search(line)
                if not event or event["module"] != "MmgaVaapiTiming":
                    continue
                if match := DESCRIPTOR.fullmatch(event["message"]):
                    if not line.endswith("\n"):
                        raise ValueError(f"{path}: incomplete Firefox descriptor record")
                    pids.add(event["pid"])
                    add_unique(frames, int(match[1]), float(match[2]))
    if len(pids) != 1:
        raise ValueError(f"expected one Firefox RDD, got {sorted(pids)}")
    return frames


def inspect(codec_log, mesa_stderr, firefox_logs, frame_count, fps, queue_overlap=False):
    inputs = collect_daemon(codec_log, "mmga-decode-input")
    outputs = collect_daemon(codec_log, "mmga-decode-output")
    exports = {}
    for _, fields in read_events(mesa_stderr, "mmga-decode-export"):
        add_unique(exports, int(fields["unit"]), fields)
    firefox = collect_browser(firefox_logs)

    units = set(range(1, frame_count + 1))
    expected_pts = [index * 1_000_000 // fps for index in range(frame_count)]
    sessions = {session for session, _ in outputs}
    if len(sessions) != 1 or set(exports) != units or list(firefox) != expected_pts:
        raise ValueError("expected one decoder session and a complete export/PTS sequence")
    session, = sessions
    keys = {(session, unit) for unit in units}
    if set(outputs) != keys or set(inputs) != keys:
        raise ValueError("MediaCodec input/output units do not match the clip")

    intervals = defaultdict(list)
    frames = []
    for unit in range(1, frame_count + 1):
        inp, out, exp = inputs[session, unit], outputs[session, unit], exports[unit]
        queue_start, queue_done = (int(inp[field]) for field in ("queue_start_ns", "queue_done_ns"))
        dequeued, delivered = (int(out[field]) for field in ("dequeue_ns", "delivered_ns"))
        (export_start, received, ready, copy_start, copy_done, sync_done, export_done) = (
            int(exp[field]) for field in (
                "export_start_ns", "received_ns", "ready_ns", "copy_start_ns",
                "copy_done_ns", "sync_done_ns", "export_done_ns",
            )
        )
        if (out["transport"] != "shm" or not queue_start <= queue_done
                or not queue_start <= dequeued <= delivered
                or not dequeued <= received <= ready <= copy_start
                or not export_start <= copy_start <= copy_done <= sync_done <= export_done):
            raise ValueError(f"unit {unit}: inconsistent timing or non-staged SHM decode")

        # A stage may already be complete when the browser enters the VA call.
        wait_start, wait_receive, wait_ready = (
            max(export_start, event) for event in (dequeued, received, ready)
        )
        pts_us = (unit - 1) * 1_000_000 // fps
        intervals_ns = {
            "codec_queue": queue_done - queue_start,
            "codec_to_dequeue": dequeued - queue_start,
            "daemon_publish": delivered - dequeued,
            "publish_to_receive": received - delivered,
            "export_wait_for_codec": wait_start - export_start,
            "export_wait_for_shm": wait_receive - wait_start,
            "export_wait_for_staging": wait_ready - wait_receive,
            "export_wait_to_copy": copy_start - wait_ready,
            "export_copy": copy_done - copy_start,
            "export_fence_tail": sync_done - copy_done,
            "export_descriptor": export_done - sync_done,
            "export_total": export_done - export_start,
        }
        times_us = {key: value / 1000 for key, value in intervals_ns.items()}
        times_us["firefox_export"] = firefox[pts_us]
        for key, timing in times_us.items():
            intervals[key].append(timing)
        frames.append({"unit": unit, "pts_us": pts_us, "surface": exp["surface"], **times_us})

    report = {
        "session": session,
        "summary_us": {key: rdd.duration_summary(values) for key, values in intervals.items()},
        "frames_us": frames,
    }
    if queue_overlap:
        pairs = {
            "codec_dequeue_minus_next_queue": [],
            "mesa_export_done_minus_next_queue": [],
        }
        for unit in range(1, frame_count):
            next_queue = int(inputs[session, unit + 1]["queue_start_ns"])
            dequeue = int(outputs[session, unit]["dequeue_ns"])
            export_done = int(exports[unit]["export_done_ns"])
            pairs["codec_dequeue_minus_next_queue"].append((dequeue - next_queue) / 1000)
            pairs["mesa_export_done_minus_next_queue"].append((export_done - next_queue) / 1000)
        report["queue_overlap"] = {
            key: {
                "next_queue_before": sum(value > 0 for value in values),
                "interval_us": rdd.duration_summary(values) if values else {},
            }
            for key, values in pairs.items()
        }
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("codec_log", type=Path)
    parser.add_argument("firefox_stderr", type=Path)
    parser.add_argument("firefox_moz_log", type=Path, nargs="+")
    parser.add_argument("--frames", type=int, default=300)
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--queue-overlap", action="store_true",
                        help="compare next MediaCodec queue with current dequeue and Mesa export")
    args = parser.parse_args()
    if args.frames < 1 or not 1 <= args.fps <= 1_000_000:
        parser.error("frames and fps must be positive, with at least 1 us per frame")
    try:
        report = inspect(args.codec_log, args.firefox_stderr, args.firefox_moz_log,
                         args.frames, args.fps, args.queue_overlap)
    except (OSError, ValueError, KeyError) as error:
        parser.error(str(error))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
