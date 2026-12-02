#!/usr/bin/env python3
"""Append a root-owned configuration file to an uncompressed Ubuntu import tar."""

import argparse
from pathlib import Path, PurePosixPath
import tarfile


PRESET = PurePosixPath("container.config")
CHUNK = 1024 * 1024


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def inspect(archive, destination):
    count = 0
    found = {}
    paths = set(destination.parents[:-1]) | {destination}
    for index, member in enumerate(archive):
        path = PurePosixPath(member.name)
        if index == 0:
            require(member.name == str(PRESET), "container.config must be the first tar member")
        else:
            require(path != PRESET, "Duplicate container.config")
        if path in paths:
            require(path not in found, f"Duplicate tar member: {path}")
            found[path] = member
        count += 1
    require(count > 0, "Input tar is empty")
    for path in destination.parents[:-1]:
        require(path in found and found[path].isdir(), f"Expected existing tar directory: {path}")
    return archive.offset, count, found.get(destination)


def prefix_chunks(source, count):
    while count:
        size = min(count, CHUNK)
        data = source.read(size)
        require(len(data) == size, "Input tar ended early")
        yield data
        count -= size


def repack(base, config, destination, output, mtime):
    require(not destination.is_absolute() and ".." not in destination.parts
            and len(destination.parts) > 1, "Expected a relative destination under an existing directory")
    with base.open("rb") as before:
        with tarfile.open(fileobj=before, mode="r:") as archive:
            end, count, existing = inspect(archive, destination)
        require(existing is None, f"Tar already contains {destination}")
        before.seek(end)
        require(base.stat().st_size - end >= 2 * tarfile.BLOCKSIZE, "Input tar has no complete end marker")
        for data in iter(lambda: before.read(CHUNK), b""):
            require(not any(data), "Input tar contains data after its end marker")
        before.seek(0)

        payload = config.read_bytes()
        entry = tarfile.TarInfo(f"./{destination}")
        entry.mode = 0o644
        entry.mtime = mtime
        entry.size = len(payload)
        header = entry.tobuf(format=tarfile.USTAR_FORMAT)
        with output.open("xb") as after:
            for chunk in prefix_chunks(before, end):
                after.write(chunk)
            after.write(header)
            after.write(payload)
            after.write(b"\0" * (-len(payload) % tarfile.BLOCKSIZE + 2 * tarfile.BLOCKSIZE))
            after.write(b"\0" * (-after.tell() % tarfile.RECORDSIZE))

        before.seek(0)
        with output.open("rb") as after:
            for chunk in prefix_chunks(before, end):
                require(after.read(len(chunk)) == chunk, "Original tar member bytes changed")

    with tarfile.open(output, "r:") as archive:
        _, updated_count, added = inspect(archive, destination)
        require(updated_count == count + 1 and added is not None and added.offset == end,
                "Unexpected repacked tar member count or position")
        require(added.isfile() and added.uid == added.gid == 0 and added.mode == 0o644 and added.mtime == mtime,
                "Unexpected configuration file metadata")
        require(archive.extractfile(added).read() == payload, "Configuration file contents changed")
    print(f"{entry.name}\t{entry.mode:04o}\t{entry.uid}:{entry.gid}\t{entry.mtime}\t{entry.size}")
    print(f"members\t{count}\t{updated_count}\tunchanged_prefix_bytes={end}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("config", type=Path)
    parser.add_argument("destination", type=PurePosixPath)
    parser.add_argument("output", type=Path)
    parser.add_argument("--mtime", type=int, required=True)
    args = parser.parse_args()
    repack(args.base, args.config, args.destination, args.output, args.mtime)
