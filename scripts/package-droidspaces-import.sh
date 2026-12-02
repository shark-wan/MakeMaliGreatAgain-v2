#!/usr/bin/env bash
set -euo pipefail

panel=false
if [[ ${1:-} == --panel ]]; then
    panel=true
    shift
fi
if [[ $# -lt 2 || $# -gt 3 ]]; then
    printf 'Usage: %s [--panel] INPUT.tar.{zst,gz} OUTPUT.tar.gz [INPUT_SHA256]\n' "${0##*/}" >&2
    exit 2
fi

source_archive=$1
import_archive=$2
expected=${3:-}

if [[ ! -f $source_archive || $import_archive != *.tar.gz ]]; then
    printf 'Use an existing rootfs and a .tar.gz output path.\n' >&2
    exit 2
fi
case $source_archive in
    *.tar.zst) decompress=(zstd -dc --) ;;
    *.tar.gz) decompress=(gzip -dc --) ;;
    *)
        printf 'Use a .tar.zst or .tar.gz rootfs.\n' >&2
        exit 2
        ;;
esac
if [[ -e $import_archive || -L $import_archive ]]; then
    printf 'Output already exists: %s\n' "$import_archive" >&2
    exit 2
fi
if [[ -n $expected && ! $expected =~ ^[0-9a-f]{64}$ ]]; then
    printf 'Expected SHA-256 must be 64 lowercase hex digits.\n' >&2
    exit 2
fi

input_hash=$(sha256sum <"$source_archive")
input_hash=${input_hash%% *}
if [[ -n $expected && $expected != "$input_hash" ]]; then
    printf 'Input SHA-256 mismatch: %s\n' "$input_hash" >&2
    exit 1
fi

temporary=$(mktemp -- "$import_archive.XXXXXXXX")
trap 'rm -f -- "$temporary" "$temporary.prefix" "$temporary.header"' EXIT

if "$panel"; then
    project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
    preset_dir=$project/rootfs/opd2407
    if [[ ! -s $preset_dir/container.config || $(stat -c '%s' "$preset_dir/container.config") -gt 512 ]]; then
        printf 'The panel import configuration must fit in a single tar data record.\n' >&2
        exit 1
    fi
    tar --format=ustar --owner=0 --group=0 --numeric-owner --mode=0644 --mtime=@0 \
        -cf "$temporary.prefix" -C "$preset_dir" container.config
fi

# Droidspaces reads import settings from the first 64 KiB of the compressed stream.
# Keep the USTAR header and one data record, then append the original rootfs stream.
{
    if "$panel"; then
        dd if="$temporary.prefix" bs=512 count=2 status=none
    fi
    "${decompress[@]}" "$source_archive"
} | gzip -n -1 >"$temporary"

source_tar_hash=$("${decompress[@]}" "$source_archive" | sha256sum)
import_tar_hash=$(gzip -dc -- "$temporary" | {
    if "$panel"; then
        dd iflag=fullblock bs=512 count=2 of="$temporary.header" status=none
    fi
    sha256sum
})
if [[ $source_tar_hash != "$import_tar_hash" ]]; then
    printf 'Import tar stream differs from the source.\n' >&2
    exit 1
fi
if "$panel"; then
    cmp -n 1024 -- "$temporary.prefix" "$temporary.header"
    tar -tf "$temporary" | awk '
        NR == 1 && $0 != "container.config" { invalid = 1 }
        /^(\.\/)*container\.config\/?$/ { config_members++ }
        END { exit (invalid || config_members != 1) }
    ' || {
        printf 'Expected one container.config as the first tar member.\n' >&2
        exit 1
    }
fi

import_hash=$(sha256sum <"$temporary")
chmod 0644 -- "$temporary"
ln -T -- "$temporary" "$import_archive"
printf '%s  %s\n' "$input_hash" "$source_archive" \
    "${source_tar_hash%% *}" 'uncompressed tar stream' \
    "${import_hash%% *}" "$import_archive"
