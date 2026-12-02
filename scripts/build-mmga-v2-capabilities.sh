#!/usr/bin/env bash
set -euo pipefail

if (( $# < 1 || $# > 2 )) || [[ $1 == --probe-only && $# != 2 ]]; then
    printf 'Usage: %s {OUTPUT_DIR [MESA_DEB]|--probe-only OUTPUT_BINARY}\n' "${0##*/}" >&2
    exit 2
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
module=$repo/android/mmga-capabilities
cc=${MMGA_ANDROID_CC:-aarch64-linux-gnu-gcc}
if ! command -v "$cc" >/dev/null; then
    printf 'Install the AArch64 GNU cross compiler or set MMGA_ANDROID_CC.\n' >&2
    exit 1
fi
build_probe() {
    "$cc" -std=c11 -O2 -Wall -Wextra -Werror -static -s "$module/kbase-query.c" -o "$1"
}
if [[ $1 == --probe-only ]]; then
    build_probe "$2"
    exit
fi
version=$(sed -n 's/^version=//p' "$module/module.prop")
mkdir -p -- "$1"
out=$(realpath -e -- "$1")
work=$(mktemp -d -- "$out/.capabilities.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
umask 022

for script in "$module/"*.sh; do
    sh -n "$script"
done
install -d "$work/module"
install -m 644 -- "$module"/{classify.awk,customize.sh,module.prop,probe.sh,profiles.tsv,record.sh,skip_mount} "$work/module/"
install -m 755 -- "$module/boot-completed.sh" "$work/module/"
build_probe "$work/module/kbase-query"
if (( $# == 2 )); then
    bash "$repo/scripts/make-mmga-v2-driver-catalog.sh" "$2" >"$work/module/drivers.tsv"
else
    printf '%s\n' '# mmga-driver-catalog-v1' >"$work/module/drivers.tsv"
fi
export TZ=UTC LC_ALL=C
find "$work/module" -type f -exec touch -t 202612010000.00 {} +
name=mmga-android-capabilities-$version.zip
(cd "$work/module" && find . -type f -printf '%P\n' | sort | zip -q -X -9 "$work/$name" -@)
unzip -tq "$work/$name" >&2
(cd "$work" && sha256sum "$name" >"$name.sha256")
mv -f -- "$work/$name" "$work/$name.sha256" "$out/"
printf '%s\n' "$out/$name"
