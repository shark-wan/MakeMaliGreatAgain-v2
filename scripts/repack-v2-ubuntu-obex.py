#!/usr/bin/env python3
"""Add the local OBEX D-Bus activation entry to an Ubuntu import tar."""

import argparse
from pathlib import Path, PurePosixPath
import tarfile


PRESET = PurePosixPath("container.config")
SERVICE = PurePosixPath("usr/local/share/dbus-1/services/org.bluez.obex.service")
PARENTS = tuple(reversed(SERVICE.parents[:-1]))
CHUNK = 1024 * 1024


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def inspect(archive_path):
    members = {}
    count = 0
    with tarfile.open(archive_path, "r:") as archive:
        for index, member in enumerate(archive):
            path = PurePosixPath(member.name)
            if index == 0:
                require(member.name == str(PRESET), "container.config must be the first tar member")
            else:
                require(path != PRESET, "Duplicate container.config")
            if path in PARENTS or path == SERVICE:
                require(path not in members, f"Duplicate tar member: {path}")
                members[path] = member
            count += 1
        require(count > 0, "Input tar is empty")
        return archive.offset, count, members


def transfer(before, after, count, *, compare=False):
    while count:
        size = min(count, CHUNK)
        data = before.read(size)
        require(len(data) == size, "Input tar ended early")
        if compare:
            require(after.read(size) == data, "Original tar member bytes changed")
        else:
            after.write(data)
        count -= size


def repack(base, service, output, mtime):
    end, count, members = inspect(base)
    require(SERVICE not in members, f"Tar already contains {SERVICE}")
    for path in PARENTS:
        require(path not in members or members[path].isdir(), f"Tar parent is not a directory: {path}")
    additions = [path for path in PARENTS if path not in members]
    additions.append(SERVICE)
    payload = service.read_bytes()

    with base.open("rb") as before:
        before.seek(end)
        tail_bytes = base.stat().st_size - end
        require(tail_bytes >= 2 * tarfile.BLOCKSIZE, "Input tar has no complete end marker")
        for data in iter(lambda: before.read(CHUNK), b""):
            require(not any(data), "Input tar contains data after its end marker")
        before.seek(0)

        with output.open("xb") as after:
            transfer(before, after, end)
            for path in additions:
                is_service = path == SERVICE
                member = tarfile.TarInfo(f"./{path}")
                member.type = tarfile.REGTYPE if is_service else tarfile.DIRTYPE
                member.mode = 0o644 if is_service else 0o755
                member.mtime = mtime
                member.size = len(payload) if is_service else 0
                after.write(member.tobuf(format=tarfile.USTAR_FORMAT))
                if is_service:
                    after.write(payload)
                    after.write(b"\0" * (-len(payload) % tarfile.BLOCKSIZE))
            after.write(b"\0" * (2 * tarfile.BLOCKSIZE))
            after.write(b"\0" * (-after.tell() % tarfile.RECORDSIZE))

        before.seek(0)
        with output.open("rb") as after:
            transfer(before, after, end, compare=True)

    _, updated_count, updated = inspect(output)
    require(updated_count == count + len(additions), "Unexpected repacked tar member count")
    with tarfile.open(output, "r:") as archive:
        require(archive.extractfile(updated[SERVICE]).read() == payload, "OBEX service contents changed")
    for path in additions:
        member = updated[path]
        expected_mode = 0o644 if path == SERVICE else 0o755
        expected_type = tarfile.REGTYPE if path == SERVICE else tarfile.DIRTYPE
        require(member.type == expected_type and member.uid == member.gid == 0
                and member.mode == expected_mode and member.mtime == mtime,
                f"Unexpected tar metadata: {path}")
        print(f"./{path}\t{member.mode:04o}\t{member.uid}:{member.gid}\t{member.mtime}\t{member.size}")
    print(f"members\t{count}\t{updated_count}\tunchanged_prefix_bytes={end}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("service", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--mtime", type=int, required=True)
    args = parser.parse_args()
    repack(args.base, args.service, args.output, args.mtime)
