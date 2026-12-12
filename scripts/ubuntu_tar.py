"""Read and verify uncompressed Ubuntu import archives with bounded metadata storage."""

from pathlib import PurePosixPath
import tarfile


PRESET = PurePosixPath("container.config")
BLOCK = tarfile.BLOCKSIZE
CHUNK = 1024 * 1024


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def inspect(archive_path, paths):
    found = {}
    count = 0
    with tarfile.open(archive_path, "r:") as archive:
        while (member := archive.next()) is not None:
            # Python < 3.13 caches every header even for a single forward pass.
            # Keep only requested entries. We never resolve links or extract a tree.
            archive.members.clear()
            path = PurePosixPath(member.name)
            if count == 0:
                require(member.name == str(PRESET), "container.config must be the first tar member")
            else:
                require(path != PRESET, "Duplicate container.config")
            if path in paths:
                require(path not in found, f"Duplicate tar member: {path}")
                found[path] = member
            count += 1
        require(count, "Input tar is empty")
        return archive.offset, count, found


def transfer(before, after, count, *, verify=False):
    while count:
        size = min(count, CHUNK)
        data = before.read(size)
        require(len(data) == size, "Input tar ended early")
        if verify:
            require(after.read(size) == data, "Unmodified tar bytes differ")
        else:
            after.write(data)
        count -= size


def append_file(base, config, destination, output, mtime, *, create_parents=False):
    require(not destination.is_absolute() and ".." not in destination.parts
            and len(destination.parts) > 1, "Expected a relative destination under an existing directory")
    parents = list(reversed(destination.parents[:-1]))
    paths = {*parents, destination}
    end, count, members = inspect(base, paths)
    require(destination not in members, f"Tar already contains {destination}")
    additions = []
    for path in parents:
        if path not in members and create_parents:
            additions.append(path)
        else:
            require(path in members and members[path].isdir(), f"Expected existing tar directory: {path}")
    additions.append(destination)
    payload = config.read_bytes()
    headers = []
    for path in additions:
        entry = tarfile.TarInfo(f"./{path}")
        entry.type = tarfile.REGTYPE if path == destination else tarfile.DIRTYPE
        entry.mode = 0o644 if path == destination else 0o755
        entry.size = len(payload) if path == destination else 0
        entry.mtime = mtime
        headers.append(entry.tobuf(format=tarfile.USTAR_FORMAT))

    with base.open("rb") as before:
        before.seek(end)
        require(base.stat().st_size - end >= 2 * BLOCK, "Input tar has no complete end marker")
        for data in iter(lambda: before.read(CHUNK), b""):
            require(not data.strip(b"\0"), "Input tar contains data after its end marker")
        before.seek(0)
        with output.open("xb") as after:
            transfer(before, after, end)
            after.writelines(headers)
            after.write(payload)
            after.write(b"\0" * (-len(payload) % BLOCK + 2 * BLOCK))
            after.write(b"\0" * (-after.tell() % tarfile.RECORDSIZE))

        before.seek(0)
        with output.open("rb") as after:
            transfer(before, after, end, verify=True)

    _, updated_count, updated = inspect(output, paths)
    require(updated_count == count + len(additions) and paths == updated.keys()
            and updated[additions[0]].offset == end, "Unexpected repacked tar member count or position")
    for path in additions:
        member = updated[path]
        kind, mode = (tarfile.REGTYPE, 0o644) if path == destination else (tarfile.DIRTYPE, 0o755)
        require(member.type == kind and member.uid == member.gid == 0
                and member.mode == mode and member.mtime == mtime, f"Unexpected tar metadata: {path}")
    with tarfile.open(output, "r:") as archive:
        require(archive.extractfile(updated[destination]).read() == payload, "Configuration file contents changed")
    for path in additions:
        member = updated[path]
        print(f"./{path}\t{member.mode:04o}\t{member.uid}:{member.gid}\t{member.mtime}\t{member.size}")
    print(f"members\t{count}\t{updated_count}\tunchanged_prefix_bytes={end}")
