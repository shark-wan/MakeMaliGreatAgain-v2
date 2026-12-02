#!/usr/bin/env python3
"""Check the installed daemon's Main 10 sessions at its normal log level."""

import argparse
import re
from pathlib import Path


PREFIX = re.compile(r"^\[\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}\] \[(\d+)\] (.*)$")
HANDSHAKE = re.compile(r"handshake ok: decoder video/hevc 128x128 transport=(inline|SHM)")
END = re.compile(
    r"session end(?: \(client closed normally\))?: \d+ units in, (\d+) frames out"
    r"(?:, (\d+) tail frames undelivered)?"
)


def verify(path):
    lines = path.read_text().splitlines()
    decoders = [line for line in lines if line.startswith("MediaCodec decoder: ")]
    if decoders != ["MediaCodec decoder: c2.mtk.hevc.decoder"] * 2:
        raise ValueError("expected exactly two MediaTek HEVC decoder selections")
    records = [(match[1], match[2]) for line in lines if (match := PREFIX.fullmatch(line))]
    sessions = [(session, match[1]) for session, msg in records if (match := HANDSHAKE.fullmatch(msg))]
    if [transport for _, transport in sessions] != ["inline", "SHM"] or len(dict(sessions)) != 2:
        raise ValueError("expected one inline and one SHM HEVC session, in that order")

    for session, transport in sessions:
        messages = [msg for session_id, msg in records if session_id == session]
        memfd = messages.count("SHM memfd sent over control socket")
        if memfd != (transport == "SHM"):
            raise ValueError(f"session {session}: unexpected control socket memfd count {memfd}")
        ends = [match.groups() for msg in messages if (match := END.fullmatch(msg))]
        if ends != [("30", None)] and ends != [("30", "0")]:
            raise ValueError(f"session {session}: expected 30 delivered frames and no undelivered tail")
        eos = "received" if "EOS received, output finished" in messages else "unobserved"
        yield session, "control-shm" if memfd else "inline", 30, eos


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    args = parser.parse_args()
    try:
        rows = list(verify(args.log))
    except (OSError, ValueError) as error:
        parser.exit(1, f"{args.log}: {error}\n")
    print("session", "transport", "frames", "codec_eos", sep="\t")
    for row in rows:
        print(*row, sep="\t")


if __name__ == "__main__":
    main()
