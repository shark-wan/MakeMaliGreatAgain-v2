#!/usr/bin/env python3
"""Correlate one Firefox RDD playback with its Wayland and MediaCodec output."""

import argparse
from fractions import Fraction
from importlib import import_module
import json
from pathlib import Path
import re
from subprocess import CalledProcessError

lifecycle = import_module("verify-firefox-queue-lifecycle")
ffprobe = import_module("prepare-firefox-queue-fixtures").ffprobe
mediacodec_session = import_module("verify-mmga-v2-chrome").mediacodec_session


def verify(fixture, output):
    metadata = ffprobe(fixture, "stream=codec_name,time_base,width,height:frame=pts")
    stream, = metadata["streams"]
    expected = [int(frame["pts"] * Fraction(stream["time_base"]) * 1_000_000)
                for frame in metadata["frames"]]
    if stream["codec_name"] != "h264" or len(expected) != 300 or expected != sorted(set(expected)):
        raise ValueError("expected one AVC video with 300 unique, ordered PTS")
    report = json.loads((output / "results.json").read_text(encoding="utf-8"))
    final = report["samples"][-1]
    uid = report["uid"]
    sandbox = report["sandbox_state"]
    rdd = sandbox[0] if len(sandbox) == 1 else {}
    epochs, _, _, initialized, queued = lifecycle.load_logs(output, {str(rdd.get("pid"))})
    session = mediacodec_session(output / "codec.log", len(expected))
    trace = (output / "firefox.stderr.log").read_text(encoding="utf-8", errors="replace")
    commits = len(re.findall(r"wl_surface[@#]\d+\.commit\(", trace))
    checks = {
        "playback_eos": (
            "error" not in report and report["firefox_exit"] == 0
            and final["ended"] is True and final["error"] is None
            and final["size"] == [stream["width"], stream["height"]]
            and final["total"] == len(expected) and bool(report["frame_callbacks"])
        ),
        "rdd_seccomp": (
            type(uid) is int and uid > 0 and report["sandbox"] == "default"
            and rdd.get("uid") == [str(uid)] * 4 and rdd.get("seccomp") == "2"
            and rdd.get("no_new_privs") == "1"
            and int(rdd.get("seccomp_filters") or 0) > 0
        ),
        "rdd_va_frames": initialized == queued == 1 and epochs == [expected],
        "android_mediacodec_frames": session is not None,
        "wayland_surface_commits": commits > 0,
    }
    return {
        "pass": all(checks.values()),
        "checks": checks,
        "rdd": rdd,
        "rdd_frames": sum(map(len, epochs)),
        "mediacodec": session,
        "wayland_surface_commits": commits,
        "page_final": final,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("evidence", type=Path)
    args = parser.parse_args()
    try:
        report = verify(args.fixture, args.evidence)
    except (OSError, ValueError, KeyError, IndexError, CalledProcessError) as error:
        report = {"pass": False, "error": str(error)}
    with (args.evidence / "acceptance.json").open("x") as output:
        json.dump(report, output, indent=2)
        output.write("\n")
    if not report["pass"]:
        print("Firefox qualification failed. See acceptance.json.")
    return 0 if report["pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
