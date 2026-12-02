#!/usr/bin/env bash
set -euo pipefail

if (( $# != 4 )); then
    printf 'Usage: %s VERIFIED_MALI.ko PATCHED_ANLAND_JNI.so OUTPUT_DIR VERIFIED_TERMUX_VA\n' "${0##*/}" >&2
    exit 2
fi
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
mali=$(realpath -- "$1")
jni=$(realpath -- "$2")
out=$(realpath -m -- "$3")
daemon=$(realpath -e -- "$4")
module=$repo/android/opd2407-kernelsu
version=$(sed -n 's/^version=//p' "$module/module.prop")
name=mmga-opd2407-droidspaces-kernelsu-$version.zip
umask 022
mkdir -p -- "$out"
work=$(mktemp -d -- "$out/.kernelsu.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p -- "$work/module/payload"
install -m 644 -- "$mali" "$work/module/payload/mmga_mali_pidns.ko"
install -m 644 -- "$jni" "$work/module/payload/libanland_consumer.so"
install -m 700 -- "$daemon" "$work/module/payload/termux-va"
cat > "$work/module/payload/SHA256SUMS" <<'SUMS'
4cde3494f2d3cab75677ddcf396c1f1f0114f2891b99764940a887aa6b76ebca  mmga_mali_pidns.ko
2e93c6ebbcf9d5990bbd2e453e60f3b267082288f5e4ab06eb70302d214f8901  libanland_consumer.so
b025f2789ae4ed40a89947b4d2abf1cc7b8752037ca1791bf1eb772c63859e5c  termux-va
SUMS
(cd "$work/module/payload" && sha256sum -c --strict SHA256SUMS)

install -m 644 -- "$module"/{common.sh,customize.sh,module.prop,refresh-policy.sh,skip_mount} "$work/module/"
install -m 644 -- "$repo/android/anland-overlay/identity.sh" "$work/module/anland-identity.sh"
install -m 644 -- "$repo/android/anland-overlay/lifecycle.sh" "$work/module/anland-lifecycle.sh"
install -m 644 -- "$repo/android/media-bridge/lifecycle.sh" "$work/module/media-lifecycle.sh"
install -m 755 -- "$module"/{action.sh,service.sh,post-fs-data.sh,boot-completed.sh} "$work/module/"
for script in "$work/module/"*.sh; do
    sh -n "$script"
done

export TZ=UTC LC_ALL=C
find "$work/module" -type f -exec touch -t 202611300000.00 {} +
(
    cd -- "$work/module"
    find . -type f -printf '%P\n' | sort | zip -q -X -9 "$work/$name" -@
)
unzip -tq "$work/$name"
(cd -- "$work" && sha256sum "$name" > SHA256SUMS.kernelsu)
mv -f -- "$work/$name" "$work/SHA256SUMS.kernelsu" "$out/"
printf '%s\n' "$out/$name"
