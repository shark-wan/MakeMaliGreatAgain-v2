#!/usr/bin/env python3
"""Add the local OBEX D-Bus activation entry to an Ubuntu import tar."""

import argparse
from pathlib import Path, PurePosixPath

from ubuntu_tar import append_file


SERVICE = PurePosixPath("usr/local/share/dbus-1/services/org.bluez.obex.service")


def repack(base, service, output, mtime):
    append_file(base, service, SERVICE, output, mtime, create_parents=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("service", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--mtime", type=int, required=True)
    args = parser.parse_args()
    repack(args.base, args.service, args.output, args.mtime)
