#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

usage() {
    printf 'usage: %s SOURCE_DIR OUTPUT_DIR [NDK_HOME]\n' "$0" >&2
    exit 2
}
[[ $# -ge 2 && $# -le 3 ]] || usage
src=$(cd "$1" && pwd)
out=$2
ndk=${3:-${ANDROID_NDK_HOME:-}}
[[ -n $ndk ]] || { printf 'NDK_HOME or ANDROID_NDK_HOME is required\n' >&2; exit 1; }
export VAAPI_SOURCES_LOCK=$(vaapi_repo_root)/vaapi/sources.lock
want=$(lock_value termux_va_commit)
got=$(git -C "$src" rev-parse HEAD)
[[ $got == "$want" ]] || { printf 'termux-va commit mismatch: %s != %s\n' "$got" "$want" >&2; exit 1; }
patch_dir=$(vaapi_repo_root)/vaapi/patches
patches=(termux-va-decoder-name-log.patch)
case ${MMGA_VA_SHM_ON_CONTROL:-0} in
    0) ;;
    1) patches+=(termux-va-shm-on-control.patch) ;;
    *) printf 'MMGA_VA_SHM_ON_CONTROL must be 0 or 1\n' >&2; exit 2 ;;
esac
case ${MMGA_VA_ENCODER_CATALOG:-0} in
    0) ;;
    1) patches+=(termux-va-encoder-catalog.patch termux-va-codecstore-shutdown.patch) ;;
    *) printf 'MMGA_VA_ENCODER_CATALOG must be 0 or 1\n' >&2; exit 2 ;;
esac
case ${MMGA_VA_DECODER_TIMING:-0} in
    0) ;;
    1) patches+=(termux-va-decoder-timing.patch) ;;
    *) printf 'MMGA_VA_DECODER_TIMING must be 0 or 1\n' >&2; exit 2 ;;
esac
case ${MMGA_VA_HEVC_P010:-0} in
    0) ;;
    1)
        if [[ ${MMGA_VA_SHM_ON_CONTROL:-0}${MMGA_VA_ENCODER_CATALOG:-0}${MMGA_VA_DECODER_TIMING:-0} != 111 ]]; then
            printf 'MMGA_VA_HEVC_P010 requires the control SHM, encoder catalog and decoder timing patches\n' >&2
            exit 2
        fi
        patches+=(termux-va-hevc-p010.patch)
        ;;
    *) printf 'MMGA_VA_HEVC_P010 must be 0 or 1\n' >&2; exit 2 ;;
esac
work=$(mktemp -d /tmp/mmga-vaapi-daemon.XXXXXXXX)
trap 'find "$work" -depth -delete' EXIT
git -C "$src" archive HEAD | tar -xf - -C "$work"
for patch_name in "${patches[@]}"; do
    patch --batch --forward -d "$work" -p1 < "$patch_dir/$patch_name"
done
cc=$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android29-clang
[[ -x $cc ]] || { printf 'missing NDK compiler: %s\n' "$cc" >&2; exit 1; }
mkdir -p "$out"
"$cc" -O2 -Wall -Wextra -std=c11 -I "$work/common" \
    -o "$out/termux-va" "$work/daemon/termux-va.c" -lmediandk -llog -landroid
"$cc" -O2 -Wall -Wextra -std=c11 -I "$work/common" \
    -o "$out/tva-probe" "$work/tools/tva-probe.c"
file "$out/termux-va" | grep -q 'ARM aarch64'
printf 'built Android daemon at %s\n' "$out/termux-va"
printf 'reconstructed upstream=%s, patches=%s\n' "$want" "${patches[*]}"
