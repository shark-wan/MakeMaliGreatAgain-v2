#!/usr/bin/env python3
"""Verify one private MediaCodec session and report its terminal EOS evidence."""

import argparse
import re
from pathlib import Path

PREFIX = re.compile(r"^\[\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}\] \[(\d+)\] (.*)$")
HANDSHAKE = re.compile(r"handshake ok: decoder video/hevc \d+x\d+ transport=(inline|SHM)")
OUTPUT = re.compile(r"mmga-decode-output unit=(\d+) dequeue_ns=\d+ delivered_ns=\d+ transport=(inline|shm)")
SESSION_END = re.compile(r"session end(?: \(client closed normally\))?: \d+ units in, (\d+) frames out(?:, (\d+) tail frames undelivered)?")


def verify(path, variant, transport, decoder):
    lines = path.read_text().splitlines()
    decoders = [line for line in lines if line.startswith("MediaCodec decoder: ")]
    if decoders != [f"MediaCodec decoder: {decoder}"]:
        raise ValueError(f"expected exactly one {decoder} decoder")
    records = [(match[1], match[2]) for line in lines if (match := PREFIX.fullmatch(line))]
    sessions = [(session, match[1]) for session, msg in records if (match := HANDSHAKE.fullmatch(msg))]
    negotiated = "SHM" if transport == "control-shm" else "inline"
    if len(sessions) != 1 or sessions[0][1] != negotiated:
        raise ValueError(f"expected exactly one HEVC {negotiated} negotiation")
    session = sessions[0][0]
    messages = [msg for session_id, msg in records if session_id == session]
    outputs = [(int(match[1]), match[2]) for msg in messages if (match := OUTPUT.fullmatch(msg))]
    expected = "shm" if transport == "control-shm" else "inline"
    if sorted(outputs) != [(unit, expected) for unit in range(1, 31)]:
        raise ValueError("expected 30 distinct output units on the negotiated transport")
    if messages.count("SHM memfd sent over control socket") != (expected == "shm"):
        raise ValueError("unexpected control socket memfd handoff")
    if any(msg.startswith("P010 crop=") for msg in messages) != (variant == "main10"):
        raise ValueError("unexpected MediaCodec pixel layout")
    ends = [match.groups() for msg in messages if (match := SESSION_END.fullmatch(msg))]
    if len(ends) != 1 or ends[0][0] != "30" or ends[0][1] not in {None, "0"}:
        raise ValueError("expected one session ending after 30 delivered frames")

    # FFmpeg can finish a stream and close its VA context after all decoded frames.
    # Only a logged terminal output EOS confirms receipt of a MediaCodec EOS flag.
    eos = "received" if "EOS received, output finished" in messages else "unobserved"
    return session, len(outputs), eos


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("profile", choices=("main10", "main8"))
    parser.add_argument("transport", choices=("inline", "control-shm"))
    parser.add_argument("decoder")
    args = parser.parse_args()
    try:
        print(*verify(args.log, args.profile, args.transport, args.decoder), sep="\t")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{args.log}: {error}\n")


if __name__ == "__main__":
    main()
