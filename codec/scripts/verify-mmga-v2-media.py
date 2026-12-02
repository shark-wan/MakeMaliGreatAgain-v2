#!/usr/bin/env python3
"""Correlate Ubuntu media qualification with the installed Android bridge."""

import argparse
import json
from pathlib import Path
import re


DECODERS = {
    "video/avc": "c2.mtk.avc.decoder",
    "video/hevc": "c2.mtk.hevc.decoder",
    "video/x-vnd.on2.vp9": "c2.mtk.vp9.decoder",
    "video/av01": "c2.mtk.av1.decoder",
}
ENCODERS = {
    "video/avc": "c2.mtk.avc.encoder",
    "video/hevc": "c2.mtk.hevc.encoder",
}
HANDSHAKE = re.compile(r"\[(\d+)\] handshake ok: (decoder|encoder) (\S+) 1280x720 transport=(\S+)")
DECODER = re.compile(r"MediaCodec decoder: (\S+)$")
ENCODER = re.compile(r"\[(\d+)\] selected encoder: (\S+)$")
PROFILE = re.compile(r"\[(\d+)\] requested MediaCodec profile=(\d+)$")
SHM = re.compile(r"\[(\d+)\] (SHM memfd sent over control socket|SHM handed over:)")
END = re.compile(r"\[(\d+)\] (encoder )?session end: (\d+) units in, (\d+) (frames|packets) out$")


def sessions_from_log(path):
    sessions = {}
    deliveries = {}
    pending_decoder = None
    for line in path.read_text(errors="replace").splitlines():
        if match := SHM.search(line):
            key, handoff = match.groups()
            deliveries[key] = "control" if handoff.startswith("SHM memfd") else "abstract"
        if match := HANDSHAKE.search(line):
            key, kind, mime, transport = match.groups()
            if key in sessions:
                raise ValueError(f"duplicate MediaCodec session {key}")
            sessions[key] = {"kind": kind, "mime": mime, "transport": transport}
            if kind == "decoder":
                if pending_decoder is not None:
                    raise ValueError("overlapping or unlabelled MediaCodec decoders")
                pending_decoder = key
        if match := DECODER.search(line):
            if pending_decoder is None:
                raise ValueError("MediaCodec decoder outside a decoder handshake")
            sessions[pending_decoder]["implementation"] = match[1]
            pending_decoder = None
        if match := ENCODER.search(line):
            key, implementation = match.groups()
            sessions[key]["implementation"] = implementation
        if match := PROFILE.search(line):
            key, profile = match.groups()
            sessions[key]["profile"] = int(profile)
        if match := END.search(line):
            key, encoder, units, count, output_kind = match.groups()
            session = sessions[key]
            if ((session["kind"] == "encoder") != bool(encoder) or "output" in session
                    or output_kind != ("packets" if encoder else "frames")):
                raise ValueError(f"invalid MediaCodec session completion {key}")
            session.update(units=int(units), output=int(count))
    for key, session in sessions.items():
        if key in deliveries:
            session["shm"] = deliveries[key]
    return list(sessions.values())


def expected_sessions():
    required = [("decoder", mime, implementation, "SHM", shm, None)
                for shm in ("abstract", "control") for mime, implementation in DECODERS.items()]
    required += [("encoder", mime, ENCODERS[mime], "inline", None, profile)
                 for mime, profile in (("video/avc", 2), ("video/avc", 8), ("video/hevc", 1))]
    required.append(("decoder", "video/avc", DECODERS["video/avc"], "SHM", "abstract", None))
    return required


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("evidence", type=Path)
    evidence = parser.parse_args().evidence
    report = {"pass": False}
    try:
        report["guest_pass"] = (evidence / "guest-exit.txt").read_text().strip() == "0"
        report["guest_evidence_copied"] = (evidence / "copy-exit.txt").read_text().strip() == "0"
        sessions = sessions_from_log(evidence / "codec.log")
        report["android_sessions"] = sessions
        observed = [(item["kind"], item["mime"], item.get("implementation"), item["transport"],
                     item.get("shm"), item.get("profile")) for item in sessions if item.get("output") == 30]
        report["android_pass"] = observed == expected_sessions() and len(sessions) == len(observed)
        report["pass"] = report["guest_pass"] and report["guest_evidence_copied"] and report["android_pass"]
    except (OSError, KeyError, ValueError) as error:
        report["error"] = str(error)
    with (evidence / "acceptance.json").open("x") as output:
        json.dump(report, output, indent=2)
        output.write("\n")
    return 0 if report["pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
