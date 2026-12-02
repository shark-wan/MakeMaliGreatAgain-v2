#!/usr/bin/env bash
# Run inside the guest against the active MMGA MediaCodec bridge.
set -euo pipefail
export LC_ALL=C

if (( $# < 2 || $# > 3 )); then
    printf 'Usage: %s FIXTURE_DIR NEW_RESULT_DIR [SOCKET]\n' "${0##*/}" >&2
    exit 2
fi
fixtures=$(realpath -e -- "$1")
results=$(realpath -m -- "$2")
socket=${3:-/run/mmga-vaapi/termux-va.sock}
device=${MMGA_VAAPI_DEVICE:-/dev/mali0}
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
if [[ ! -d $fixtures || $socket != /* || ! -S $socket || ! -c $device || $EUID == 0 ]]; then
    printf 'Run as the desktop user with the codec fixtures, a Unix socket and the VA device.\n' >&2
    exit 2
fi
for tool in ffmpeg ffprobe mmga-vaapi mpv vainfo; do
    command -v "$tool" >/dev/null || { printf 'Missing %s\n' "$tool" >&2; exit 2; }
done

mkdir -- "$results"
(cd -- "$fixtures" && sha256sum --strict -c SHA256SUMS) | tee "$results/fixtures.txt"
{
    id
    dpkg-query -W ffmpeg libva2 mmga-vaapi mpv
    sha256sum -c /usr/share/doc/mmga-vaapi/runtime.sha256
    stat -c '%n %F %u:%g %a' "$device" "$socket"
} >"$results/runtime.txt"
va=(mmga-vaapi "$socket")
timeout -k 2s 12s "${va[@]}" vainfo --display drm --device "$device" >"$results/vainfo.txt" 2>&1
report=$results/results.tsv
printf 'operation\tcase\tresult\n' >"$report"
failed=0

record() {
    printf '%s\t%s\t%s\n' "$@" | tee -a "$report"
    if [[ $3 == fail ]]; then
        failed=1
    fi
}

for transport in 0 1; do
    if TERMUX_VA_SHM_ON_CONTROL=$transport MMGA_VAAPI_DEVICE="$device" MMGA_VAAPI_CODEC= \
        "$repo/codec/scripts/run-vaapi-decode-matrix.sh" run "$socket" "$fixtures" "$results/decode-$transport"; then
        record decode "shm-$transport" pass
    else
        record decode "shm-$transport" fail
    fi
done

advertises_encoder() {
    awk -v profile="$1" '$1 == profile && $2 == ":" && $3 == "VAEntrypointEncSlice" { found=1 }
        END { exit !found }' "$results/vainfo.txt"
}

encode() {
    local codec=$1 profile=$2 stream=$3 advertised=$4 label output field
    label=$codec-$profile
    output=$results/$label.$codec
    advertises_encoder "$advertised" || return 1
    timeout -k 2s 25s "${va[@]}" ffmpeg -hide_banner -nostdin -loglevel error -xerror \
        -vaapi_device "$device" -f lavfi -i testsrc2=size=1280x720:rate=30 \
        -vf format=nv12,hwupload -frames:v 30 -c:v "${codec}_vaapi" -profile:v "$profile" \
        -b:v 3M -rc_mode CBR -g 30 -bf 0 -f "$codec" "$output" >"$results/$label.log" 2>&1 || return 1
    timeout -k 2s 20s ffprobe -v error -select_streams v:0 \
        -show_entries stream=codec_name,profile,pix_fmt,width,height \
        -of default=noprint_wrappers=1 "$output" >"$results/$label.ffprobe.txt" 2>>"$results/$label.log" || return 1
    for field in "codec_name=$codec" "profile=$stream" pix_fmt=yuv420p width=1280 height=720; do
        grep -Fxq "$field" "$results/$label.ffprobe.txt" || return 1
    done
    timeout -k 2s 20s ffmpeg -hide_banner -nostdin -loglevel error -xerror \
        -hwaccel none -i "$output" -map 0:v:0 -vf format=nv12 -c:v rawvideo -threads:v 1 \
        -fps_mode passthrough -f framemd5 pipe:1 >"$results/$label.framemd5" 2>>"$results/$label.log" || return 1
    [[ $(grep -c '^0,' "$results/$label.framemd5") == 30 ]] || return 1
    sha256sum -- "$output" >"$results/$label.sha256"
}

for request in 'h264 main Main VAProfileH264Main' 'h264 high High VAProfileH264High' 'hevc main Main VAProfileHEVCMain'; do
    read -r codec profile stream advertised <<<"$request"
    if encode "$codec" "$profile" "$stream" "$advertised"; then
        record encode "$codec-$profile" pass
    else
        record encode "$codec-$profile" fail
    fi
done

for profile in VAProfileH264ConstrainedBaseline VAProfileVP9Profile0 VAProfileAV1Profile0; do
    if advertises_encoder "$profile"; then
        record enc-slice "$profile" advertised
    else
        record enc-slice "$profile" unavailable
    fi
done

if "${va[@]}" env OUT_DIR="$results/mpv" MMGA_MPV_FIXTURE="$fixtures/avc.h264" \
    MMGA_MPV_VAAPI_DEVICE="$device" \
    TVA_DRM_SHIM="${TVA_DRM_SHIM:-/usr/lib/aarch64-linux-gnu/mmga-vaapi/libtva_drm_shim_wayland.so}" \
    "$repo/clients/mpv/scripts/run-mpv-vaapi-copy.sh" >"$results/mpv.log" 2>&1; then
    record playback mpv-avc pass
else
    record playback mpv-avc fail
fi
exit "$failed"
