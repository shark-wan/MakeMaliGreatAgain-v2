#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
export LC_ALL=C

if [[ $# != 4 ]]; then
    printf 'usage: %s MESA_VA_BUILD UBUNTU_ARM64_SYSROOT AV1_FIXTURE_DIR NEW_OUTPUT_DIR\n' "$0" >&2
    exit 2
fi
test_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
mesa=$(realpath -e -- "$1")
sysroot=$(realpath -e -- "$2")
fixture=$(realpath -e -- "$3")
mkdir -- "$4"
out=$(realpath -e -- "$4")
lib=$mesa/stage/usr/lib/aarch64-linux-gnu
device=${MMGA_TEST_VA_DEVICE:-/dev/dri/renderD128}
ffmpeg=$sysroot/usr/bin/ffmpeg

(cd -- "$fixture" && sha256sum --check --strict SHA256SUMS)
sha256sum "$fixture"/grain.{mp4,nv12,clean.nv12} "$ffmpeg" \
    "$lib/dri/termuxva_drv_video.so" "$lib/libtva_drm_shim_wayland.so" > "$out/inputs.sha256"
scratch=$(mktemp -d /tmp/mmga-va-av1-guard.XXXXXXXX)
endpoint=$scratch/bridge.sock
mock_pid=
cleanup() {
    if [[ -n $mock_pid ]]; then
        kill "$mock_pid" 2>/dev/null || true
        wait "$mock_pid" 2>/dev/null || true
    fi
    if [[ -S $endpoint ]]; then
        unlink -- "$endpoint"
    fi
    rmdir -- "$scratch"
}
trap cleanup EXIT

vaapi=(qemu-aarch64 -L "$sysroot" -E LIBVA_DRIVER_NAME=termuxva -E "LIBVA_DRIVERS_PATH=$lib/dri"
    -E "LD_PRELOAD=$lib/libtva_drm_shim_wayland.so"
    -E TERMUX_VA_BRIDGE=1 -E TERMUX_VA_GPU_BACKEND=sw -E TERMUX_VA_HEVC_P010=1
    -E "TERMUX_VA_SOCKET=$endpoint" -E TERMUX_VA_SHM_ON_CONTROL=0 -E DMD_WANT_SHM=0 -E DMD_VA_LOG=1)

start_mock() {
    local sessions=$1 name=$2
    shift 2
    timeout -k 1s 15s python3 "$test_dir/mock-p010-daemon.py" "$endpoint" \
        "$fixture/grain.clean.nv12" inline --codec av1 --sessions "$sessions" \
        --width 160 --height 96 --frames 240 "$@" > "$out/$name.daemon.log" 2>&1 &
    mock_pid=$!
    for _ in {1..100}; do
        [[ ! -S $endpoint ]] || break
        sleep 0.02
    done
    [[ -S $endpoint ]]
}

finish_mock() {
    wait "$mock_pid"
    mock_pid=
    unlink -- "$endpoint"
}

printf 'selection\texit_status\tbridge_connects\tpicture_sessions\tframes\n' > "$out/results.tsv"
for selection in vaapi auto; do
    start_mock 0 "$selection"
    status=0
    timeout -k 1s 12s strace -qq -f -e trace=connect -o "$out/$selection.connect.log" \
        "${vaapi[@]}" \
        "$ffmpeg" -hide_banner -nostdin -loglevel verbose -xerror \
        -init_hw_device "vaapi=mmga:$device" -hwaccel "$selection" -hwaccel_device mmga \
        -hwaccel_output_format vaapi -c:v av1 -threads 1 -i "$fixture/grain.mp4" \
        -vf hwdownload,format=nv12 -pix_fmt nv12 -c:v rawvideo -threads:v 1 -f rawvideo \
        "$out/$selection.nv12" > "$out/$selection.client.log" 2>&1 || status=$?
    finish_mock
    [[ $status -ne 0 && $status -ne 124 && $status -ne 137 ]]
    [[ ! -s $out/$selection.nv12 ]]
    grep -Eq 'Failed to upload decode parameters: 17 \(flag not supported\)' "$out/$selection.client.log"
    if grep -q 'session create codec=4' "$out/$selection.client.log"; then
        printf '%s opened a decode session after rejecting film grain\n' "$selection" >&2
        exit 1
    fi
    connects=$(grep -Fc "$endpoint" "$out/$selection.connect.log")
    [[ $connects == 2 ]]
    grep -Fx 'hello=(1145914368, 3, 4294967294, 0, 0, 0)' "$out/$selection.daemon.log"
    grep -Fx 'hello=(1145914368, 3, 4294967295, 0, 0, 0)' "$out/$selection.daemon.log"
    printf '%s\t%s\t%s\t0\t0\n' "$selection" "$status" "$connects" >> "$out/results.tsv"
done

timeout -k 1s 15s strace -qq -f -e trace=connect -o "$out/libdav1d.connect.log" \
    qemu-aarch64 -L "$sysroot" -E "TERMUX_VA_SOCKET=$endpoint" \
    "$ffmpeg" -hide_banner -nostdin -loglevel verbose -xerror \
    -hwaccel none -c:v libdav1d -threads 1 -i "$fixture/grain.mp4" \
    -pix_fmt nv12 -c:v rawvideo -threads:v 1 -f rawvideo "$out/libdav1d.nv12" \
    > "$out/libdav1d.client.log" 2>&1
cmp "$fixture/grain.nv12" "$out/libdav1d.nv12"
if grep -Fq "$endpoint" "$out/libdav1d.connect.log"; then
    printf 'software decode contacted the bridge\n' >&2
    exit 1
fi
printf 'libdav1d\t0\t0\t0\t240\n' >> "$out/results.tsv"

start_mock 1 export-side-data --drain-tail 2
timeout -k 1s 12s strace -qq -f -e trace=connect -o "$out/export-side-data.connect.log" \
    "${vaapi[@]}" -U DMD_VA_LOG -E DMD_AV1_DRAIN_IDLE_MS=250 \
    "$ffmpeg" -hide_banner -nostdin -loglevel verbose -xerror \
    -init_hw_device "vaapi=mmga:$device" -hwaccel vaapi -hwaccel_device mmga \
    -hwaccel_output_format vaapi -export_side_data +film_grain -c:v av1 -threads 1 \
    -i "$fixture/grain.mp4" -vf hwdownload,format=nv12,showinfo \
    -pix_fmt nv12 -c:v rawvideo -threads:v 1 -f rawvideo "$out/export-side-data.nv12" \
    > "$out/export-side-data.client.log" 2>&1
finish_mock
cmp "$fixture/grain.clean.nv12" "$out/export-side-data.nv12"
grep -Fx 'frames=240 drains=1' "$out/export-side-data.daemon.log"
metadata_frames=$(grep -Fc 'Film grain parameters: type av1; ' "$out/export-side-data.client.log")
[[ $metadata_frames == 240 ]]
connects=$(grep -Fc "$endpoint" "$out/export-side-data.connect.log")
[[ $connects == 3 ]]
printf 'export-side-data\t0\t%s\t1\t240\n' "$connects" >> "$out/results.tsv"
printf 'av1_film_grain_side_data\t%s\n' "$metadata_frames" > "$out/metadata.tsv"
sha256sum "$out"/{libdav1d,export-side-data}.nv12 > "$out/outputs.sha256"
cat "$out/results.tsv"
