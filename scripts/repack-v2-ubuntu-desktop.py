#!/usr/bin/env python3
"""Replace one root-owned executable Bash script in a verified Ubuntu import tar."""

import argparse
import hashlib
from pathlib import Path
import shutil
import tarfile


PRESET = "container.config"
LAUNCHER = "./usr/local/sbin/mmga-droidspaces-desktop"
BLOCK = tarfile.BLOCKSIZE


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def inspect(archive_path, member_name):
    with tarfile.open(archive_path, "r:") as archive:
        first = archive.next()
        require(first is not None and first.name == PRESET, "container.config must be the first tar member")
        script = None
        count = 0
        for member in archive:
            if count:
                require(member.name != PRESET, "Duplicate container.config")
            count += 1
            if member.name == member_name:
                require(script is None, f"Duplicate tar member: {member_name}")
                script = member
        require(script and script.isfile() and script.uid == script.gid == 0 and
                script.mode == 0o755 and "size" not in script.pax_headers, f"Unexpected metadata: {member_name}")
        return script, archive.extractfile(script).read(), count


def transfer(before, after, count, *, verify=False):
    while count:
        size = min(count, 1024 * 1024)
        data = before.read(size)
        require(len(data) == size, "Input tar ended early")
        if verify:
            require(after.read(size) == data, "Unmodified tar bytes differ")
        else:
            after.write(data)
        count -= size


def repack(base, expected, replacement, output, member_name=LAUNCHER):
    old, old_bytes, count = inspect(base, member_name)
    updated = replacement.read_bytes()
    require(hashlib.sha256(old_bytes).hexdigest() == expected, f"Installed script digest differs: {member_name}")
    require(old_bytes != updated and updated.startswith(b"#!/usr/bin/env bash\n"), "Expected a revised Bash script")
    start = old.offset_data - BLOCK
    old_end = old.offset_data + old.size + (-old.size % BLOCK)
    tail = base.stat().st_size - old_end

    with base.open("rb") as before, output.open("xb") as after:
        transfer(before, after, start)
        original_header = before.read(BLOCK)
        header = bytearray(original_header)
        require(int(header[124:136].strip(b"\0 "), 8) == old.size, "Unexpected script size encoding")
        header[124:136] = f"{len(updated):011o}\0".encode()
        header[148:156] = b" " * 8
        header[148:156] = f"{sum(header):06o}\0 ".encode()
        after.write(header)
        after.write(updated)
        after.write(b"\0" * (-len(updated) % BLOCK))
        revised_end = after.tell()
        before.seek(old_end)
        shutil.copyfileobj(before, after)
        padding = -after.tell() % tarfile.RECORDSIZE
        after.write(b"\0" * padding)

    revised, revised_bytes, revised_count = inspect(output, member_name)
    require(revised_count == count and revised.offset_data == old.offset_data and revised_bytes == updated,
            "Unexpected repacked script")
    require(revised.pax_headers == old.pax_headers, "Script metadata changed")
    with base.open("rb") as before, output.open("rb") as after:
        transfer(before, after, start, verify=True)
        before.seek(old_end)
        after.seek(revised_end)
        transfer(before, after, tail, verify=True)
        require(after.read() == b"\0" * padding, "Unexpected output tar padding")
    print(f"{member_name}\t{old.size}\t{len(updated)}\tmembers={count}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("expected_script_sha256")
    parser.add_argument("replacement", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--member", default=LAUNCHER)
    args = parser.parse_args()
    repack(args.base, args.expected_script_sha256, args.replacement, args.output, args.member)
