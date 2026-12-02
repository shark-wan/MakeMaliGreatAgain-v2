#!/usr/bin/env python3
"""Join OPD2407 graphics probe windows with the ftrace frequency evidence."""

import argparse
import json
import re
from collections import Counter, defaultdict
from pathlib import Path

POWER = "gpu_frequency"
GED = "GPU_DVFS__Frequency"
POLICY = "GPU_DVFS__Policy__Frame_based__Frequency"
EVENT_FIELDS = {
    POWER: ("state", "gpu_id"),
    GED: ("virtual_stack", "real_stack", "real_top"),
    POLICY: ("target", "floor", "target_opp"),
}
EVENT_LINE = re.compile(
    r"\s(\d+)\.(\d{1,9}):\s+(?:(?:power|ged):)?("
    + "|".join(EVENT_FIELDS)
    + r"):\s+(.*)"
)
BUFFER_COUNTS = re.compile(r"^# entries-in-buffer/entries-written:\s*(\d+)/(\d+)", re.M)
LOSS_COUNTERS = {"overrun", "commit overrun", "dropped events"}


def read_frames(path):
    lines = path.read_text().splitlines()
    if "PERF-GRAPHICS-PASS" not in lines:
        raise ValueError(f"{path}: no successful graphics result")
    config = next(line for line in lines if line.startswith("PERF-GRAPHICS-CONFIG "))
    expected = int(re.search(r"\bframes=(\d+)", config)[1])
    frames = []
    for line in lines:
        if not line.startswith("PERF-GRAPHICS-FRAME "):
            continue
        _, index, *fields = line.split()
        values = dict(field.split("=", 1) for field in fields)
        submit, fence = (int(values[field]) for field in ("submit_mono_ns", "fence_mono_ns"))
        if (int(index) != len(frames) or values["verified"] != "1" or fence <= submit
                or fence - submit != int(values["wall_ns"])
                or (frames and submit < frames[-1][1])):
            raise ValueError(f"{path}: invalid frame {index}")
        frames.append((submit, fence))
    if not frames or len(frames) != expected:
        raise ValueError(f"{path}: missing measured frames")
    return frames


def read_events(trace, stats):
    contents = trace.read_text()
    counts = BUFFER_COUNTS.search(contents)
    if counts is None:
        raise ValueError(f"{trace}: missing the trace buffer counts")
    buffered, written = map(int, counts.groups())
    if written < buffered:
        raise ValueError(f"{trace}: inconsistent trace buffer counts")
    cpu_counters = {}
    for line in stats.read_text().splitlines():
        name, _, value = line.strip().partition(":")
        if name in LOSS_COUNTERS:
            cpu_counters.setdefault(name, []).append(int(value))
    if set(cpu_counters) != LOSS_COUNTERS or len({len(v) for v in cpu_counters.values()}) != 1:
        raise ValueError(f"{stats}: incomplete per-CPU loss counters")
    loss = {name: sum(values) for name, values in sorted(cpu_counters.items())}
    events = []
    for line in contents.splitlines():
        match = EVENT_LINE.search(line)
        if match is None:
            continue
        seconds, fraction, event, fields = match.groups()
        values = {key: int(value) for key, value in re.findall(r"(\w+)=(-?\d+)", fields)}
        if set(values) != set(EVENT_FIELDS[event]):
            raise ValueError(f"{trace}: unexpected fields for {event}")
        time_ns = int(seconds) * 10**9 + int(fraction.ljust(9, "0"))
        events.append((time_ns, event, values))
    if len(events) != buffered:
        raise ValueError(f"{trace}: decoded {len(events)} of {buffered} buffered entries")
    if any(a[0] > b[0] for a, b in zip(events, events[1:])):
        raise ValueError(f"{trace}: trace is out of monotonic order")
    return events, written - buffered, loss


def residency(frames, transitions):
    """Measure time in each known Kbase state inside submit-to-fence intervals."""
    changes = iter(transitions)
    next_change = next(changes, None)
    state = None
    duration = Counter()
    for submit, fence in frames:
        start = submit
        while next_change is not None and next_change[0] < fence:
            timestamp, new_state = next_change
            if timestamp > start:
                duration[state] += timestamp - start
                start = timestamp
            state = new_state
            next_change = next(changes, None)
        duration[state] += fence - start
    unknown = duration.pop(None, 0)
    return {"unknown_ns": unknown, "idle_ns": duration.pop(0, 0),
            "frequency_khz_ns": dict(sorted(duration.items()))}


def analyze(directory):
    identity = json.loads((directory / "identity.json").read_text())
    formats = (directory / "frequency-events.txt").read_text().splitlines()
    if (identity["model"] != "OPD2407" or not formats or "[mono]" not in formats[0]):
        raise ValueError("the input must be an OPD2407 run with trace_clock mono")
    logs = sorted(directory.glob("*.frequency.trace"))
    if not logs:
        raise ValueError("no frequency traces")
    trials = []
    for trace in logs:
        trial = trace.name.removesuffix(".frequency.trace")
        frames = read_frames(directory / f"{trial}.log")
        events, overwritten, loss = read_events(trace, directory / f"{trial}.frequency.stats")
        complete_trace = not any(loss.values()) and overwritten == 0
        transitions = defaultdict(list)
        trace_event_counts = dict.fromkeys(EVENT_FIELDS, 0)
        window_event_counts = dict.fromkeys(EVENT_FIELDS, 0)
        frame = 0
        for timestamp, event, values in events:
            trace_event_counts[event] += 1
            if event == POWER:
                transitions[values["gpu_id"]].append((timestamp, values["state"]))
            while frame < len(frames) and timestamp >= frames[frame][1]:
                frame += 1
            if frame < len(frames) and timestamp >= frames[frame][0]:
                window_event_counts[event] += 1
        trials.append({
            "trial": trial,
            "frames": len(frames),
            "first_submit_mono_ns": frames[0][0],
            "last_fence_mono_ns": frames[-1][1],
            "total_submit_to_fence_ns": sum(fence - submit for submit, fence in frames),
            "trace_entries_overwritten": overwritten,
            "trace_cpu_loss_counters": loss,
            "trace_event_counts": trace_event_counts,
            "submit_to_fence_event_counts": window_event_counts if complete_trace else None,
            "kbase_state_by_clock_index": {
                clock: residency(frames, changes) for clock, changes in sorted(transitions.items())
            } if complete_trace else None,
        })
    return trials


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path, help="run-vulkan-ab.py output directory")
    args = parser.parse_args()
    try:
        print(json.dumps(analyze(args.run), indent=2))
    except (AttributeError, KeyError, OSError, StopIteration, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
