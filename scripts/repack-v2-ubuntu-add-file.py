#!/usr/bin/env python3
"""Append a root-owned configuration file to an uncompressed Ubuntu import tar."""

import argparse
from pathlib import Path, PurePosixPath

from ubuntu_tar import append_file as repack


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("config", type=Path)
    parser.add_argument("destination", type=PurePosixPath)
    parser.add_argument("output", type=Path)
    parser.add_argument("--mtime", type=int, required=True)
    args = parser.parse_args()
    repack(args.base, args.config, args.destination, args.output, args.mtime)
