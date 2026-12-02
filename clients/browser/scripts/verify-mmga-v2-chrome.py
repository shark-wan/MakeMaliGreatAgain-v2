#!/usr/bin/env python3
"""Correlate the browser probe with privileged GPU samples and MediaCodec logs."""

import argparse
import json
from pathlib import Path
import re


def browser_result(directory, round_name):
    result_path = directory / f"{round_name}-result.json"
    if not result_path.exists() or result_path.stat().st_size == 0:
        return {}
    return json.loads(result_path.read_text())


def gpu_samples(path, pid):
    if not path.exists():
        return []
    samples = set()
    for line in path.read_text().splitlines():
        row = line.split("\t")
        if len(row) == 5 and row[0] == str(pid) and all(value.isdigit() for value in row[1:]):
            samples.add(tuple(int(value) for value in row[1:]))
    return [dict(seccomp=seccomp, filters=filters, panvk=bool(vk), mmga_vaapi=bool(va))
            for seccomp, filters, vk, va in sorted(samples) if vk in (0, 1) and va in (0, 1)]


def mediacodec_session(path, frames):
    if not path.exists():
        return None
    codec_log = path.read_text(errors="replace").splitlines()
    end = [match.groups() for line in codec_log if (match := re.search(
        r"\[(\d+)\] session end: \d+ units in, (\d+) frames out$", line
    ))]
    handshakes = [line for line in codec_log if "handshake ok:" in line]
    decoders = [match[1] for line in codec_log if (match := re.search(r"MediaCodec decoder: (\S+)$", line))]
    if len(end) != 1 or len(handshakes) != 1 or decoders != ["c2.mtk.avc.decoder"]:
        return None
    session_id, frame_count = end[0]
    if int(frame_count) != frames:
        return None
    if not re.search(rf"\[{session_id}\] handshake ok: decoder video/avc \d+x\d+ transport=SHM$", handshakes[0]):
        return None
    if not any(line.endswith(f"[{session_id}] SHM memfd sent over control socket") for line in codec_log):
        return None
    return {"id": int(session_id), "decoder": decoders[0], "frames": int(frame_count)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("evidence", type=Path)
    args = parser.parse_args()
    directory = args.evidence
    default = browser_result(directory, "default")
    mali = browser_result(directory, "mali")
    gpu = [process for process in mali.get("playback_process_status", []) if process["type"] == "gpu-process"]
    gpu_pid = gpu[0]["pid"] if len(gpu) == 1 else None
    strict = mali.get("checks", {})
    samples = gpu_samples(directory / "mali-gpu.tsv", gpu_pid)
    guest_gpu_verified = all(strict.get(check) is True for check in ("gpu_seccomp", "panvk_mapped", "mmga_vaapi_mapped"))
    privileged_gpu_verified = any(sample["seccomp"] == 2 and sample["filters"] > 0
                                  and sample["panvk"] and sample["mmga_vaapi"] for sample in samples)
    session = mediacodec_session(directory / "mali-codec.log", 300)
    checks = {
        "default_playback": default.get("pass") is True,
        "mali_playback": mali.get("base_pass") is True,
        "same_fixture": bool(default.get("avc_sha256") and default["avc_sha256"] == mali.get("avc_sha256")),
        "mali_renderer": strict.get("mali_renderer") is True,
        "sandboxed_gpu_with_both_drivers": gpu_pid is not None and (guest_gpu_verified or privileged_gpu_verified),
        "platform_decoder": strict.get("platform_decoder") is True,
        "android_mediacodec_300_frames": session is not None,
    }
    report = {
        "pass": all(checks.values()), "checks": checks, "gpu_pid": gpu_pid,
        "playback_gpu_status": gpu[0] if gpu_pid is not None else None,
        "privileged_gpu_samples": samples, "mediacodec": session,
        "default_playback": default.get("avc"), "mali_playback": mali.get("avc"),
    }
    with (directory / "acceptance.json").open("x") as output:
        json.dump(report, output, indent=2)
        output.write("\n")
    if not report["pass"]:
        print("Chrome qualification failed: " + ", ".join(check for check, passed in checks.items() if not passed))
    return 0 if report["pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
