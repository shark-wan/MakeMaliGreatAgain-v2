#!/usr/bin/env bash
set -euo pipefail

if (( $# != 5 )); then
    printf 'Usage: %s VERIFIED_MALI.ko VERIFIED_ANLAND_JNI_DIR VERIFIED_TERMUX_VA MESA_DEB OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
assembly=$repo/android/mmga-v2
version=$(sed -n 's/^version=//p' "$assembly/module.prop")
name=mmga-opd2407-kernelsu-$version.zip
umask 022
mkdir -p -- "$5"
out=$(realpath -e -- "$5")
work=$(mktemp -d -- "$out/.kernelsu.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
module=$work/module

stage_component() {
    local component=$1 builder=$2
    shift 2
    local archives directory=$module/components/$component
    "$repo/scripts/$builder" "$@" >&2
    archives=("$work/$component"/*.zip)
    [[ ${#archives[@]} == 1 && -f ${archives[0]} ]]
    install -d -- "$directory"
    unzip -q "${archives[0]}" -x customize.sh skip_mount -d "$directory"
}

stage_component capabilities build-mmga-v2-capabilities.sh "$work/capabilities" "$4"
stage_component kbase build-mmga-v2-kbase-opd2407.sh "$1" "$work/kbase"
stage_component anland build-mmga-v2-anland-module.sh "$2" "$work/anland"
stage_component media build-mmga-v2-media.sh "$3" mmga-v2 "$work/media"
install -m 0644 "$assembly"/{customize.sh,lifecycle.sh,module.prop,skip_mount} "$module/"
install -m 0755 "$assembly"/{boot-completed.sh,service.sh} "$module/"
for script in "$module/"*.sh; do
    sh -n "$script"
done

export TZ=UTC LC_ALL=C
find "$module" -type f -exec touch -t 202612010000.00 {} +
(cd "$module" && find . -type f -printf '%P\n' | sort | zip -q -X -9 "$work/$name" -@)
unzip -tq "$work/$name" >&2
(cd "$work" && sha256sum -- "$name" >"$name.sha256")
mv -f -- "$work/$name" "$work/$name.sha256" "$out/"
printf '%s\n' "$out/$name"
