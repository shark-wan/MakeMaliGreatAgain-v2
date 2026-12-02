#!/usr/bin/env bash
set -euo pipefail

[[ $# == 1 && $EUID == 0 ]] || {
    printf 'Run as root: %s EXTRACTED_ROOTFS\n' "${0##*/}" >&2
    exit 2
}

root=$(realpath -e -- "$1")
[[ $root != / ]]
grep -Fxq 'VERSION_ID="13"' "$root/etc/os-release"

# Debian ships both names as aliases to its multi-driver DRI loader. Divert
# them so later upgrades cannot restore the aliases at their active paths.
for driver in msm kgsl; do
    path=/usr/lib/aarch64-linux-gnu/dri/${driver}_dri.so
    [[ -e $root$path || -L $root$path ]] || continue
    if [[ $(readlink -- "$root$path") != libdril_dri.so ]]; then
        printf 'Unexpected Mesa driver at %s\n' "$path" >&2
        exit 1
    fi
    dpkg-divert --root "$root" --quiet --local --no-rename --add "$path"
    rm -- "$root$path"
done
