#!/usr/bin/env python3
"""Extract Firefox VA-API and kbase sandbox events from existing ARM64 logs."""

import argparse
from collections import Counter, defaultdict
import json
from math import ceil
from pathlib import Path
import re
from statistics import median


RDD_LOG = re.compile(r"\[RDD (?P<pid>\d+):[^\]]*\]: [VDIWE]/(?P<module>\w+) (?P<message>.*)")
IOCTL_DENIAL = re.compile(
    r"seccomp sandbox violation: pid (?P<pid>\d+), tid (?P<tid>\d+), "
    r"syscall 29, args (?P<fd>\d+) (?P<request>\d+) "
)
GBM_DENIAL = re.compile(
    r"SandboxBroker: denied op=open .* path=(?P<path>\S+_gbm\.so) for pid=(?P<pid>\d+)"
)
VAAPI_TIMING_FIELDS = re.compile(
    r"\b(export_us|sync_us|frame_pool_us)=([0-9]+(?:\.[0-9]+)?)(?=\s|$)"
)
VAAPI_TIMING_FAILURE = re.compile(r"\b(?:(export|sync)_status=-?[1-9][0-9]*|success=false)\b")
KBASE_VERSION_CHECKS = {
    0xC0048034: "KBASE_IOCTL_VERSION_CHECK_CSF",
    0xC0048000: "KBASE_IOCTL_VERSION_CHECK_JM",
}
VAAPI_EVENTS = {
    "VA-API FFmpeg init successful": "vaapi_init",
    "CreateImageVAAPI(): failed to get VideoFrameSurface": "surface_rejections",
    "VA-API frame pts=": "vaapi_output_frames",
    "IsHardwareAccelerated=false": "software_decoder_init",
}


def duration_summary(values: list[float]) -> dict[str, float]:
    return {
        "count": len(values),
        "first": values[0],
        "median": median(values),
        "p95": sorted(values)[ceil(len(values) * 0.95) - 1],
        "max": max(values),
    }


def inspect(stderr: Path, media_logs: list[Path]) -> dict:
    media_counts = defaultdict(Counter)
    timing = defaultdict(lambda: defaultdict(list))
    timing_failures = defaultdict(Counter)
    kbase_denials = defaultdict(list)
    gbm_denials = defaultdict(list)
    zink_errors = []

    for path in media_logs:
        with path.open(encoding="utf-8", errors="replace") as log:
            for line in log:
                event = RDD_LOG.search(line)
                if not event:
                    continue
                counts = media_counts[event["pid"]]
                if event["module"] == "Dmabuf":
                    counts["dmabuf_log_entries"] += 1
                elif event["module"] == "MmgaVaapiTiming" and line.endswith("\n"):
                    pid = event["pid"]
                    for field, duration in VAAPI_TIMING_FIELDS.findall(event["message"]):
                        timing[pid][field].append(float(duration))
                    if failure := VAAPI_TIMING_FAILURE.search(event["message"]):
                        timing_failures[pid][failure[1] or "frame_pool"] += 1
                elif event["module"] == "FFmpegVideo":
                    for marker, field in VAAPI_EVENTS.items():
                        if marker in event["message"]:
                            counts[field] += 1

    with stderr.open(encoding="utf-8", errors="replace") as log:
        for number, line in enumerate(log, 1):
            denied = IOCTL_DENIAL.search(line)
            if denied:
                request = int(denied["request"])
                if request in KBASE_VERSION_CHECKS:
                    kbase_denials[denied["pid"]].append({
                        "line": number,
                        "tid": int(denied["tid"]),
                        "fd": int(denied["fd"]),
                        "request": request,
                        "request_hex": f"{request:#010x}",
                        "name": KBASE_VERSION_CHECKS[request],
                    })
            denied = GBM_DENIAL.search(line)
            if denied:
                gbm_denials[denied["pid"]].append({"line": number, "path": denied["path"]})
            if "ZINK: vkEnumeratePhysicalDevices failed" in line:
                zink_errors.append({"line": number, "message": line.strip()})

    fields = ("dmabuf_log_entries", *VAAPI_EVENTS.values())
    return {
        "rdd": {
            pid: {
                **{field: counts[field] for field in fields},
                "kbase_version_check_denials": kbase_denials.get(pid, []),
                "gbm_open_denials": gbm_denials.get(pid, []),
                **({
                    "vaapi_timing_us": {
                        field: duration_summary(values)
                        for field, values in timing[pid].items()
                    },
                    "vaapi_timing_failures": dict(timing_failures.get(pid, {})),
                } if pid in timing else {}),
            }
            for pid, counts in media_counts.items()
        },
        "zink_enumeration_errors_in_stderr": zink_errors,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stderr", type=Path, help="Firefox stderr log")
    parser.add_argument("moz_log", type=Path, nargs="+", help="Firefox MOZ_LOG files")
    args = parser.parse_args()
    try:
        report = inspect(args.stderr, args.moz_log)
    except OSError as error:
        parser.error(str(error))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
