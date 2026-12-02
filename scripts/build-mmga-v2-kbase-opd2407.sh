#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
    printf 'Usage: %s VERIFIED_MALI.ko OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
device=$repo/android/mmga-kbase-opd2407
profiles=$repo/android/mmga-capabilities/profiles.tsv
ko=$(realpath -e -- "$1")
out=$(realpath -m -- "$2")
version=$(sed -n 's/^version=//p' "$device/module.prop")
name=mmga-kbase-opd2407-$version.zip
umask 022
mkdir -p -- "$out"
work=$(mktemp -d -- "$out/.kbase.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

module=$work/module
install -d "$module/payload"
install -m 0644 -- "$ko" "$module/payload/mmga_mali_pidns.ko"
printf '%s\n' '4cde3494f2d3cab75677ddcf396c1f1f0114f2891b99764940a887aa6b76ebca  mmga_mali_pidns.ko' \
    >"$module/payload/SHA256SUMS"
(cd "$module/payload" && sha256sum --strict --check SHA256SUMS)
awk -F '\t' '$1 == "opd2407-mt6897-r44-v1" && NF == 11 { print; count++ }
    END { exit (count != 1) }' "$profiles" >"$module/profile.tsv"
install -m 0644 -- "$device"/{adapter.sh,customize.sh,module.prop,skip_mount} "$module/"
install -m 0755 -- "$device/service.sh" "$module/"
for script in "$module/"*.sh; do
    sh -n "$script"
done

export TZ=UTC LC_ALL=C
find "$module" -type f -exec touch -t 202612010000.00 {} +
(cd "$module" && find . -type f -printf '%P\n' | sort | zip -q -X -9 "$work/$name" -@)
unzip -tq "$work/$name"
(cd "$work" && sha256sum "$name" >"$name.sha256")
mv -f -- "$work/$name" "$work/$name.sha256" "$out/"
printf '%s\n' "$out/$name"
