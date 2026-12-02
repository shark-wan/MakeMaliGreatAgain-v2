#!/usr/bin/env bash
set -euo pipefail

fail() { printf '%s\n' "$*" >&2; exit 1; }

if [[ $# -lt 2 || $# -gt 4 ]]; then
    fail "Usage: ${0##*/} INPUT.tar.zst OUTPUT.ext4 [SIZE_GIB] [INPUT_SHA256]"
fi
archive=$(realpath -e -- "$1")
image=$2
size_gib=${3:-4}
expected=${4:-}
[[ -f $archive && $archive == *.tar.zst && $image == *.ext4 ]] ||
    fail 'Use a .tar.zst input and an .ext4 output.'
[[ $size_gib =~ ^[1-9][0-9]*$ ]] || fail 'SIZE_GIB must be a positive integer.'
[[ -z $expected || $expected =~ ^[0-9a-f]{64}$ ]] || fail 'Invalid input SHA-256.'
[[ ! -e $image && ! -L $image ]] || fail "Output already exists: $image"
[[ $EUID == 0 ]] || fail 'Run as root on a Linux host with permission to mount loop devices.'

input_hash=$(sha256sum <"$archive")
input_hash=${input_hash%% *}
[[ -z $expected || $input_hash == "$expected" ]] || fail "Input SHA-256 mismatch: $input_hash"
printf '%s  %s\n' "$input_hash" "$archive"

work=$(mktemp -d -- "$(dirname -- "$image")/.mmga-ext4.XXXXXXXX")
draft=$work/rootfs.ext4
root=$work/root
cleanup() {
    if mountpoint -q -- "$root"; then
        umount -- "$root" || { printf 'Unmount manually before removing %s\n' "$work" >&2; return 1; }
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -- "$root"
truncate -s "${size_gib}G" -- "$draft"
mkfs.ext4 -q -F -b 4096 -I 256 -m 0 -L MMGA_ROOTFS \
    -O ^orphan_file,^metadata_csum_seed -E lazy_itable_init=0,lazy_journal_init=0 -- "$draft"
mount -t ext4 -o loop,nodev,nosuid,noexec -- "$draft" "$root"

tar --zstd --extract --file="$archive" --directory="$root" \
    --numeric-owner --same-owner --same-permissions --xattrs --xattrs-include='*' --acls --delay-directory-restore
mount -o remount,ro,nodev,nosuid,noexec -- "$root"
tar --zstd --compare --file="$archive" --directory="$root" --numeric-owner

# GNU tar --compare checks the file payload and standard tar metadata. Check
# the extended PAX attributes against the mounted image byte-for-byte.
zstd -dc -- "$archive" | python3 -c '
from pathlib import Path
import os
import sys
import tarfile

root = Path(sys.argv[1])
prefix = "SCHILY.xattr."
members = attributes = 0
with tarfile.open(fileobj=sys.stdin.buffer, mode="r|") as archive:
    for member in archive:
        path = Path(member.name)
        if path.is_absolute() or ".." in path.parts:
            sys.exit(f"Unexpected archive member: {member.name!r}")
        for key, value in member.pax_headers.items():
            if not key.startswith(prefix):
                continue
            name = key.removeprefix(prefix)
            actual = os.getxattr(root / path, name, follow_symlinks=False)
            if actual != value.encode("utf-8", "surrogateescape"):
                sys.exit(f"{member.name}: {name} differs from archive")
            attributes += 1
        members += 1
print(f"Verified {attributes} extended attributes across {members} archive members")
' "$root"

umount -- "$root"
e2fsck -fn -- "$draft"
chmod 0644 -- "$draft"
image_hash=$(sha256sum <"$draft")
ln -T -- "$draft" "$image"
printf '%s  %s\n' "${image_hash%% *}" "$image"
