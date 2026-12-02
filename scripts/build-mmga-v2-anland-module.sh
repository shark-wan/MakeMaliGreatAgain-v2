#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
    printf 'Usage: %s VERIFIED_ANLAND_JNI_DIR OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
jni=$(realpath -e -- "$1")
module=$repo/android/mmga-anland
version=$(sed -n 's/^version=//p' "$module/module.prop")
expected=2e93c6ebbcf9d5990bbd2e453e60f3b267082288f5e4ab06eb70302d214f8901
(
    cd -- "$jni"
    sha256sum -c --strict SHA256SUMS
    printf '%s  libanland_consumer.so\n' "$expected" | sha256sum -c --strict
    grep -qxF 'jni_methods=25' source.txt
    grep -qxF 'load_segment_alignment=16384' source.txt
) >&2

umask 022
mkdir -p -- "$2"
out=$(realpath -e -- "$2")
work=$(mktemp -d -- "$out/.anland.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

install -d -- "$work/module/payload"
install -m 644 -- "$module"/{customize.sh,module.prop,skip_mount} "$work/module/"
install -m 644 -- "$repo/android/anland-overlay/identity.sh" "$work/module/anland-identity.sh"
install -m 644 -- "$repo/android/anland-overlay/lifecycle.sh" "$work/module/anland-lifecycle.sh"
install -m 644 -- "$repo/android/opd2407-kernelsu/refresh-policy.sh" "$work/module/"
install -m 755 -- "$module/service.sh" "$work/module/"
install -m 644 -- "$jni"/{libanland_consumer.so,source.txt,jni.tsv,SHA256SUMS} "$work/module/payload/"
for script in "$work/module/"*.sh; do
    sh -n "$script"
done

export TZ=UTC LC_ALL=C
find "$work/module" -type f -exec touch -t 202612010000.00 {} +
name=mmga-android-anland-$version.zip
(cd "$work/module" && find . -type f -printf '%P\n' | sort | zip -q -X -9 "$work/$name" -@)
unzip -tq "$work/$name" >&2
(cd "$work" && sha256sum "$name" >"$name.sha256")
mv -f -- "$work/$name" "$work/$name.sha256" "$out/"
printf '%s\n' "$out/$name"
