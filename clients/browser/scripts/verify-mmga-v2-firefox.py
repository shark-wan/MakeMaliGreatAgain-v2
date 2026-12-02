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


def stock_vaapi_frames(output, pid):
    frames = []
    initialized = 0
    for log in sorted(output.glob("firefox-media.log.child-*.moz_log")):
        for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
            event = lifecycle.rdd.RDD_LOG.search(line)
            if not event or event["pid"] != str(pid) or event["module"] != "FFmpegVideo":
                continue
            message = event["message"].removeprefix("FFMPEG: ").strip()
            if message == "VA-API FFmpeg init successful":
                initialized += 1
            elif match := lifecycle.FRAME.match(message):
                frames.append(int(match[1]))
    return frames, initialized


def verify(fixture, output, stock_apt=False):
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
    if stock_apt:
        frames, initialized = stock_vaapi_frames(output, rdd.get("pid"))
        exact_frames = initialized == 1 and frames == expected
    else:
        epochs, _, _, initialized, queued = lifecycle.load_logs(output, {str(rdd.get("pid"))})
        frames = [pts for epoch in epochs for pts in epoch]
        exact_frames = initialized == queued == 1 and epochs == [expected]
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
        "rdd_va_frames": exact_frames,
        "android_mediacodec_frames": session is not None,
        "wayland_surface_commits": commits > 0,
    }
    result = {
        "pass": all(checks.values()),
        "checks": checks,
        "rdd": rdd,
        "rdd_frames": len(frames),
        "mediacodec": session,
        "wayland_surface_commits": commits,
        "page_final": final,
    }
    if stock_apt:
        result["playback_pass"] = all(checks[name] for name in
                                      ("playback_eos", "rdd_seccomp", "wayland_surface_commits"))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock-apt", action="store_true")
    parser.add_argument("--playback-only", action="store_true",
                        help="require playback and sandbox checks while reporting hardware decode")
    parser.add_argument("fixture", type=Path)
    parser.add_argument("evidence", type=Path)
    args = parser.parse_args()
    if args.playback_only and not args.stock_apt:
        parser.error("--playback-only requires --stock-apt")
    try:
        report = verify(args.fixture, args.evidence, args.stock_apt)
    except (OSError, ValueError, KeyError, IndexError, CalledProcessError) as error:
        report = {"pass": False, "error": str(error)}
    with (args.evidence / "acceptance.json").open("x") as output:
        json.dump(report, output, indent=2)
        output.write("\n")
    passed = report.get("playback_pass", False) if args.playback_only else report["pass"]
    if not passed:
        print("Firefox qualification failed. See acceptance.json.")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
