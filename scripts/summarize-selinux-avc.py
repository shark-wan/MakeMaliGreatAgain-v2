#!/usr/bin/env python3
"""Summarize denied SELinux accesses in a saved Android kernel log."""

import argparse
from collections import Counter
import csv
from decimal import Decimal
from pathlib import Path
import re
import sys


ANSI_COLOR = re.compile(r"\x1b\[[0-9;]*m")
TIMESTAMP = re.compile(r"^\[\s*(\d+\.\d+)\]")
DENIAL = re.compile(r"\baudit\(([^)]+)\):\s*avc:\s*denied\s+\{([^}]+)\}")
FIELD = re.compile(r'\b(scontext|tcontext|tclass|comm|ioctlcmd|permissive)=("[^"]*"|\S+)')
LOST = re.compile(r"\baudit_lost=(\d+)\b")


def kernel_records(path):
    with path.open(encoding="utf-8", errors="replace") as lines:
        for line in lines:
            line = ANSI_COLOR.sub("", line)
            timestamp = TIMESTAMP.match(line)
            if timestamp:
                yield Decimal(timestamp[1]), line


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path, help="live or final dmesg from one boot")
    parser.add_argument("--before", type=Path, help="preflight dmesg from the same boot")
    args = parser.parse_args()

    cutoff = Decimal(-1)
    lost_before = None
    if args.before is not None:
        for timestamp, line in kernel_records(args.before):
            cutoff = max(cutoff, timestamp)
            if match := LOST.search(line):
                lost_before = int(match[1])
        if cutoff < 0:
            parser.error("no timestamped kernel records in --before")

    counts = Counter()
    first_audit = {}
    observed = set()
    lost_in_window = []
    rate_limited = 0
    kernel_records_seen = 0
    kernel_records_after_cutoff = 0
    for timestamp, line in kernel_records(args.log):
        kernel_records_seen += 1
        if timestamp <= cutoff:
            continue
        kernel_records_after_cutoff += 1
        if match := LOST.search(line):
            lost_in_window.append(int(match[1]))
        if "audit: rate limit exceeded" in line:
            rate_limited += 1
        denial = DENIAL.search(line)
        if not denial:
            continue
        fields = {name: value.strip('"') for name, value in FIELD.findall(line)}
        if not all(name in fields for name in ("scontext", "tcontext", "tclass")):
            parser.error(f"unrecognized AVC fields in audit event {denial[1]}")
        key = (fields.get("permissive", "?"), fields["scontext"], fields["tcontext"],
               fields["tclass"], " ".join(sorted(denial[2].split())),
               fields.get("ioctlcmd", "-"), fields.get("comm", "-"))
        event = (denial[1], key)
        if event in observed:
            continue
        observed.add(event)
        counts[key] += 1
        first_audit.setdefault(key, denial[1])
    if kernel_records_seen == 0:
        parser.error("no timestamped kernel records in log")

    print(f"# after_kernel_second={cutoff if args.before else '-'}")
    print(f"# kernel_records_after_cutoff={kernel_records_after_cutoff}")
    print(f"# observed_denials={sum(counts.values())}")
    print(f"# audit_lost_before={lost_before if lost_before is not None else '-'}")
    print(f"# audit_lost_window_max={max(lost_in_window, default='-')}")
    print(f"# audit_rate_limit_messages={rate_limited}")
    writer = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
    writer.writerow(("count", "permissive", "scontext", "tcontext", "tclass",
                     "permissions", "ioctlcmd", "comm", "example_audit"))
    for key in sorted(counts, key=lambda item: (-counts[item], item)):
        writer.writerow((counts[key], *key, first_audit[key]))


if __name__ == "__main__":
    main()
