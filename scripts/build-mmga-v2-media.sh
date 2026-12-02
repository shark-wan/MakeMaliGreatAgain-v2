#!/usr/bin/env bash
set -euo pipefail

if (( $# != 3 )) || [[ ! $2 =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ]]; then
    printf 'Usage: %s VERIFIED_TERMUX_VA CONTAINER_NAME OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
daemon=$(realpath -e -- "$1")
container=$2
module=$repo/android/mmga-media
version=$(sed -n 's/^version=//p' "$module/module.prop")
daemon_hash=$(sha256sum <"$daemon")
daemon_hash=${daemon_hash%% *}
case "$daemon_hash" in
    b025f2789ae4ed40a89947b4d2abf1cc7b8752037ca1791bf1eb772c63859e5c) media_mode=nv12;;
    2597c87b955a7ca6b46c23423d6a2a275324246173d52693510f04d6e16b098d) media_mode=hevc-p010;;
    *) printf 'Termux:VA payload does not match the qualified NV12 or HEVC P010 build. See android/mmga-media/README.md.\n' >&2; exit 1;;
esac
umask 022
mkdir -p -- "$3"
out=$(realpath -e -- "$3")
work=$(mktemp -d -- "$out/.media.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

install -d -- "$work/module/payload"
install -m 644 -- "$module"/{customize.sh,module.prop,skip_mount} "$work/module/"
install -m 644 -- "$repo/android/media-bridge/lifecycle.sh" "$work/module/media-lifecycle.sh"
install -m 755 -- "$module/boot-completed.sh" "$work/module/"
install -m 700 -- "$daemon" "$work/module/payload/termux-va"
printf '%s\n' "$container" >"$work/module/container.name"
chmod 0600 "$work/module/container.name"
printf '%s  termux-va\n' "$daemon_hash" >"$work/module/payload/SHA256SUMS"
if [[ $media_mode == hevc-p010 ]]; then
    touch "$work/module/payload/hevc-p010"
fi
for script in "$work/module/"*.sh; do
    sh -n "$script"
done

export TZ=UTC LC_ALL=C
find "$work/module" -type f -exec touch -t 202612010000.00 {} +
name=mmga-android-media-$version.zip
if [[ $media_mode == hevc-p010 ]]; then
    name=mmga-android-media-$version-hevc-p010.zip
fi
(cd "$work/module" && find . -type f -printf '%P\n' | sort | zip -q -X -9 "$work/$name" -@)
unzip -tq "$work/$name" >&2
(cd "$work" && sha256sum "$name" >"$name.sha256")
mv -f -- "$work/$name" "$work/$name.sha256" "$out/"
printf '%s\n' "$out/$name"
