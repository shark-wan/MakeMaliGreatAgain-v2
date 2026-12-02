import collections
import hashlib
import json
import subprocess
import sys
import tarfile

ATTRS = ("type", "size", "mode", "uid", "gid", "uname", "gname", "mtime", "linkname", "devmajor", "devminor", "pax_headers")

def member_index(filename):
    entries = {}
    with subprocess.Popen(["zstd", "-dc", "--", filename], stdout=subprocess.PIPE) as process:
        with tarfile.open(fileobj=process.stdout, mode="r|") as tar:
            for member in tar:
                if member.name in entries:
                    raise SystemExit(f"Duplicate tar member: {member.name}")
                values = {attr: getattr(member, attr) for attr in ATTRS}
                values["type"] = values["type"].decode()
                values["sha256"] = None
                if member.isfile():
                    with tar.extractfile(member) as payload:
                        values["sha256"] = hashlib.file_digest(payload, "sha256").hexdigest()
                entries[member.name] = values
        process.stdout.read()
        if process.wait():
            raise SystemExit(f"Unable to decompress {filename}")
    return entries

def archive_sha(filename):
    with open(filename, "rb") as archive:
        return hashlib.file_digest(archive, "sha256").hexdigest()

old, new = sys.argv[1:]
old_index = member_index(old)
new_index = member_index(new)
differences = []
matching = set()
for member in sorted(old_index.keys() & new_index.keys()):
    old_item, new_item = old_index[member], new_index[member]
    if old_item == new_item:
        matching.add(member)
        continue
    diff = {}
    for field in old_item:
        before, after = old_item[field], new_item[field]
        if before == after:
            continue
        if field == "pax_headers":
            diff[field] = {
                key: [before.get(key), after.get(key)]
                for key in sorted(before.keys() | after.keys())
                if before.get(key) != after.get(key)
            }
        else:
            diff[field] = [before, after]
    differences.append({
        "member": member,
        "payload_changed": old_item["sha256"] != new_item["sha256"],
        "old_sha256": old_item["sha256"],
        "new_sha256": new_item["sha256"],
        "fields": diff,
    })
print(json.dumps({
    "old_archive_sha256": archive_sha(old),
    "new_archive_sha256": archive_sha(new),
    "old_members": len(old_index),
    "new_members": len(new_index),
    "added_members": sorted(new_index.keys() - old_index.keys()),
    "removed_members": sorted(old_index.keys() - new_index.keys()),
    "identical_members": len(matching),
    "identical_members_in_same_relative_order": [key for key in old_index if key in matching] == [key for key in new_index if key in matching],
    "changed_members": len(differences),
    "changed_payloads": sum(item["payload_changed"] for item in differences),
    "differences": differences,
}, indent=2, ensure_ascii=True))
