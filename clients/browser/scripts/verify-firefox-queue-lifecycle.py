#!/usr/bin/env python3
"""Check Firefox RDD output order, queue lifecycle, and video element events."""
from __future__ import annotations

import argparse
from fractions import Fraction
from importlib import import_module
import json
from pathlib import Path
import re
from subprocess import CalledProcessError


rdd = import_module("inspect-firefox-rdd-vaapi")
bridge = import_module("inspect-firefox-bridge-timing")
FRAME = re.compile(r"VA-API frame pts=(\d+) dts=-?\d+ duration=\d+ ")
PENDING = re.compile(r"MMGA VA-API (drain|flush) pending pts=(\d+)$")
CODEC_HANDSHAKE = re.compile(r"\[(\d+)\] handshake ok: decoder video/avc .* transport=SHM$")
CODEC_END = re.compile(r"\[(\d+)\] session end: \d+ units in, (\d+) frames out$")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def load_logs(output, pids):
    epochs = [[]]
    delivered = []
    drains = []
    discarded = []
    pending_drain = None
    initialized = 0
    enabled = 0
    for log in sorted(output.glob("firefox-media.log.child-*.moz_log")):
        for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
            if not (event := rdd.RDD_LOG.search(line)) or event["pid"] not in pids:
                continue
            message = event["message"]
            if event["module"] == "MmgaVaapiTiming" and message.startswith("VA-API descriptor"):
                require(match := bridge.DESCRIPTOR.fullmatch(message),
                        f"failed or malformed descriptor: {message}")
                pts = int(match[1])
                if pending_drain is not None:
                    require(pts == pending_drain, f"drain lost deferred PTS {pending_drain}")
                    pending_drain = None
                epochs[-1].append(pts)
            elif event["module"] == "FFmpegVideo":
                message = message.removeprefix("FFMPEG: ").strip()
                if message == "ProcessFlush()" and epochs[-1]:
                    epochs.append([])
                elif message == "VA-API FFmpeg init successful":
                    initialized += 1
                elif message == "MMGA VA-API queue depth 2":
                    enabled += 1
                elif match := PENDING.fullmatch(message):
                    pts = int(match[2])
                    if match[1] == "drain":
                        require(pending_drain is None, "multiple unresolved deferred drain frames")
                        pending_drain = pts
                        drains.append(pts)
                    else:
                        discarded.append((len(epochs) - 1, pts))
                elif match := FRAME.match(message):
                    delivered.append(int(match[1]))
    require(pending_drain is None, f"no descriptor for deferred drain PTS {pending_drain}")
    require(delivered == [pts for epoch in epochs for pts in epoch],
            "RDD descriptor and delivered frame orders differ")
    return [epoch for epoch in epochs if epoch], drains, discarded, initialized, enabled


def verify(case, fixture, output, report_name="results.json"):
    report = json.loads((output / report_name).read_text(encoding="utf-8"))
    depth = report["vaapi_queue_depth"]
    uid = report["uid"]
    final = report["samples"][-1]
    require("error" not in report and final["ended"] and final["error"] is None
            and report["firefox_exit"] == 0 and report["frame_callbacks"],
            "browser did not present video and reach EOS successfully")
    sandbox = report["sandbox_state"]
    require(type(uid) is int and uid > 0 and len(sandbox) == 1
            and sandbox[0]["uid"] == [str(uid)] * 4
            and sandbox[0]["no_new_privs"] == "1" and sandbox[0]["seccomp"] == "2",
            "expected one RDD with the browser's non-root UID, NoNewPrivs=1 and Seccomp=2")
    epochs, drains, discarded, initialized, enabled = load_logs(output, {str(sandbox[0]["pid"])})
    expected_initializations = 2 if case == "resize" else 1
    require(initialized == expected_initializations, f"expected {expected_initializations} VA-API decoders")
    require(depth in (1, 2) and enabled == (initialized if depth == 2 else 0),
            "VA-API queue depth markers do not match the requested depth")
    pts_us = fixture["pts_us"]
    require(final["size"] == list(fixture["size_at_frame"].values())[-1], "wrong final dimensions")
    if case == "seek":
        seeks = final["seeks"]
        targets = fixture["seek_targets_seconds"]
        require([seek["target"] for seek in seeks] == targets, "seek sequence did not complete")
        require(len(epochs) == len(targets) + 1, "missing or extra RDD flush-delimited playback epochs")
        keyframes = fixture["keyframe_pts_us"]
        starts = [0, *(max(pts for pts in keyframes if pts <= target * 1_000_000) for target in targets)]
        for index, (epoch, start) in enumerate(zip(epochs, starts, strict=True)):
            offset = pts_us.index(start)
            expected = pts_us[offset:] if index == len(targets) else pts_us[offset:offset + len(epoch)]
            require(epoch == expected, f"epoch {index}: skipped, reordered or stale RDD PTS")
        period = 1 / fixture["fps"]
        for seek in seeks:
            target = seek["target"]
            require(seek["seekedTime"] is not None and abs(seek["seekedTime"] - target) <= period,
                    f"page did not seek accurately to {target:g} seconds")
            post_seek = seek["firstFrame"]
            require(post_seek is not None and target - period <= post_seek < target + 1,
                    f"incorrect first presented frame after seek to {target:g} seconds")
        if depth == 2:
            require([index for index, _ in discarded] == list(range(1, len(epochs))),
                    "each seek must flush a pending frame to cover the deferred slot")
            for index, pts in discarded:
                previous = epochs[index - 1][-1]
                require(pts == pts_us[pts_us.index(previous) + 1],
                        f"flush {index}: pending PTS does not follow the previous epoch output")
    else:
        require([pts for epoch in epochs for pts in epoch] == pts_us,
                "missing, duplicated or out-of-order RDD output PTS")
        require(final["total"] == len(pts_us), "browser video frame count differs from the fixture")

    if depth == 1:
        require(not drains and not discarded, "unexpected deferred frame at queue depth 1")
    elif case == "single":
        require(drains == [pts_us[0]], "single frame must be exported from drain")
    elif case == "bframes":
        require(len(drains) == 1, "expected one deferred frame before the FFmpeg B-frame tail")
    if case == "resize":
        sizes = fixture["size_at_frame"]
        boundary = int(list(sizes)[1])
        if depth == 2:
            require(drains == [pts_us[boundary - 1], pts_us[-1]],
                    "resolution change must drain the old and final deferred frames")
        require([event["size"] for event in final["resizeEvents"]] == list(sizes.values()),
                "video resize events differ from the decoded resolution sequence")
        split = pts_us[boundary] / 1_000_000
        callbacks = report["frame_callbacks"]
        for old, expected in ((True, sizes["0"]), (False, sizes[str(boundary)])):
            frames = [frame for frame in callbacks if (frame["mediaSeconds"] < split) == old]
            require(frames and all(frame["size"] == expected for frame in frames),
                    f"wrong presented geometry for the {expected} segment")
    return {
        "case": case,
        "depth": depth,
        "rdd_pid": sandbox[0]["pid"],
        "outputs_per_epoch": [len(epoch) for epoch in epochs],
        "drained_pts_us": drains,
        "flushed_epoch_and_pts_us": discarded,
        "vaapi_initializations": initialized,
        "presented_callbacks": len(report["frame_callbacks"]),
        "dropped": final["dropped"],
    }


def verify_runner_seek(path, output, targets, expected_frames):
    ffprobe = import_module("prepare-firefox-queue-fixtures").ffprobe
    metadata = ffprobe(path, "stream=codec_name,time_base,avg_frame_rate:frame=pts,width,height,key_frame")
    stream, = metadata["streams"]
    frames = metadata["frames"]
    require(stream["codec_name"] == "h264" and frames, "expected an AVC fixture with video frames")
    fps = Fraction(stream["avg_frame_rate"])
    period = Fraction(1_000_000, fps)
    time_base = Fraction(stream["time_base"])
    times = [int(frame["pts"]) * time_base * 1_000_000 for frame in frames]
    require(all(abs(pts - index * period) < 1 for index, pts in enumerate(times)),
            "seek fixture must have zero-based constant-rate timestamps")
    size = [frames[0]["width"], frames[0]["height"]]
    require(all([frame["width"], frame["height"]] == size for frame in frames),
            "seek fixture must have constant dimensions")
    pts_us = list(map(int, times))
    keyframes = [pts for frame, pts in zip(frames, pts_us, strict=True) if frame["key_frame"]]
    require(keyframes and keyframes[0] == 0, "seek fixture must begin with a keyframe at PTS 0")

    fixture = {"seek_targets_seconds": targets, "fps": fps, "pts_us": pts_us,
               "keyframe_pts_us": keyframes, "size_at_frame": {"0": size}}
    result = verify("seek", fixture, output, "media.json")
    epochs = result["outputs_per_epoch"]
    require(epochs[-1] == expected_frames,
            f"terminal RDD segment has {epochs[-1]} frames, expected {expected_frames}")

    log = (output / "codec.log").read_text(encoding="utf-8").splitlines()
    sessions = [match[1] for line in log if (match := CODEC_HANDSHAKE.search(line))]
    end_rows = [(match[1], int(match[2])) for line in log if (match := CODEC_END.search(line))]
    counts = dict(end_rows)
    require(len(sessions) == len(epochs) == len(end_rows) == len(counts)
            and len(set(sessions)) == len(sessions) and set(sessions) == set(counts),
            "MediaCodec AVC SHM sessions do not match the seek epochs")
    require([line for line in log if line.startswith("MediaCodec decoder:")]
            == ["MediaCodec decoder: c2.mtk.avc.decoder"] * len(sessions),
            "each seek epoch must use the MediaTek AVC decoder")
    codec_frames = [counts[session] for session in sessions]
    deferred = {index - 1 for index, _ in result["flushed_epoch_and_pts_us"]}
    require(all(count >= frames + (index in deferred)
                for index, (count, frames) in enumerate(zip(codec_frames[:-1], epochs[:-1], strict=True))),
            "MediaCodec did not cover the RDD output and documented deferred frames")
    require(codec_frames[-1] == expected_frames
            and any(line.endswith(f"[{sessions[-1]}] EOS received, output finished") for line in log),
            "terminal MediaCodec session did not deliver the complete segment and EOS")
    return {**result, "mediacodec_outputs_per_epoch": codec_frames}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path, help="fixture manifest, or AVC MP4 with --runner-seek")
    parser.add_argument("case", choices=("single", "bframes", "seek", "resize"))
    parser.add_argument("output", type=Path, help="RDD runner output directory")
    parser.add_argument("--runner-seek", type=float, nargs="+", metavar="SECONDS",
                        help="validate these seek targets in collected OPD2407 runner evidence")
    parser.add_argument("--expected-frames", type=int, help="exact frame count of the final seek epoch")
    args = parser.parse_args()
    try:
        if args.runner_seek:
            require(args.case == "seek" and args.expected_frames is not None and args.expected_frames > 0,
                    "--runner-seek requires case seek and a positive --expected-frames")
            result = verify_runner_seek(args.manifest, args.output, args.runner_seek, args.expected_frames)
        else:
            fixture = json.loads(args.manifest.read_text(encoding="utf-8"))[args.case]
            result = verify(args.case, fixture, args.output)
    except (OSError, ValueError, KeyError, IndexError, ZeroDivisionError, CalledProcessError) as error:
        parser.error(str(error))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
