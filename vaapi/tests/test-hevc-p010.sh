#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
[[ $# == 5 ]] || {
    printf 'usage: %s VA_BUILD_DIR DEBIAN13_SYSROOT ARM64_FFMPEG FIXTURE_DIR NEW_OUTPUT_DIR\n' "$0" >&2
    exit 2
}
build=$(realpath -e -- "$1")
sysroot=$(realpath -e -- "$2")
ffmpeg=$(realpath -e -- "$3")
fixtures=$(realpath -e -- "$4")
device=${MMGA_TEST_VA_DEVICE:-/dev/dri/renderD128}
mkdir -- "$5"
out=$(realpath -e -- "$5")
source=$build/mesa-source
client=$source/src/gallium/frontends/va
lib=$build/stage/usr/lib/aarch64-linux-gnu

${CC:-clang-17} -std=c11 -O2 -Wall -Wextra -Werror -D_GNU_SOURCE -DHAVE_ENDIAN_H \
    -fsanitize=undefined -fno-sanitize-recover=all -I "$client" \
    -I "$source/include" -I "$source/src" "$client/tva_client.c" \
    "$root/vaapi/tests/probe-p010-wire.c" -o "$out/probe-wire"
${AARCH64_CC:-aarch64-linux-gnu-gcc} --sysroot="$sysroot" -O2 -Wall -Wextra -Werror \
    -std=c11 "$root/vaapi/tests/probe-10bit-config.c" -lva -lva-drm -o "$out/probe-config"
(cd -- "$fixtures" && sha256sum -c --strict SHA256SUMS)
ffmpeg -hide_banner -loglevel error -nostdin -i "$fixtures/hevc-main10.mp4" -map 0:v:0 \
    -c:v copy -bsf:v hevc_mp4toannexb -f hevc "$out/fixture.hevc"

tmp=$(mktemp -d /tmp/mmga-va-p010.XXXXXXXX)
pid=
cleanup() {
    if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    find "$tmp" -depth -delete
}
trap cleanup EXIT
qemu=(qemu-aarch64 -L "$sysroot" -E LIBVA_DRIVER_NAME=termuxva
      -E LIBVA_DRIVERS_PATH="$lib/dri" -E TERMUX_VA_BRIDGE=1 -E TERMUX_VA_GPU_BACKEND=sw
      -E LD_PRELOAD="$lib/libtva_drm_shim_wayland.so")
printf 'case\tresult\n' > "$out/results.tsv"
for mode in disabled legacy enabled inline shm legacy-format bad-layout short-frame unready-slot; do
    endpoint=$tmp/$mode.sock
    timeout -k 1s 18s python3 "$root/vaapi/tests/mock-p010-daemon.py" "$endpoint" \
        "$fixtures/chart.p010le" "$mode" > "$out/$mode.mock.log" 2>&1 &
    pid=$!
    for _ in {1..100}; do [[ -S $endpoint ]] && break; sleep 0.02; done
    [[ -S $endpoint ]]
    p010=1
    shm=0
    [[ $mode != disabled ]] || p010=0
    [[ $mode != shm && $mode != unready-slot ]] || shm=1
    run=(timeout -k 1s 16s "${qemu[@]}" -E TERMUX_VA_SOCKET="$endpoint"
         -E TERMUX_VA_HEVC_P010="$p010" -E TERMUX_VA_SHM_ON_CONTROL="$shm"
         -E DMD_WANT_SHM="$shm")
    case $mode in
        disabled|legacy) "${run[@]}" "$out/probe-config" "$device" > "$out/$mode.client.log" 2>&1 ;;
        enabled) "${run[@]}" "$out/probe-config" "$device" --hevc-p010 > "$out/$mode.client.log" 2>&1 ;;
        inline|shm)
            "${run[@]}" "$ffmpeg" -hide_banner -nostdin -v verbose -xerror \
                -vaapi_device "$device" -hwaccel vaapi -hwaccel_output_format vaapi -c:v hevc -threads 1 \
                -i "$out/fixture.hevc" -vf hwdownload,format=p010le -pix_fmt p010le \
                -c:v rawvideo -threads:v 1 -f rawvideo "$out/$mode.p010le" > "$out/$mode.client.log" 2>&1
            cmp "$fixtures/chart.p010le" "$out/$mode.p010le"
            grep -Fx frames=30 "$out/$mode.mock.log"
            ;;
        *)
            case $mode in
                legacy-format) reason='NV12 format on a P010 session' ;;
                bad-layout) reason='invalid P010 format geometry' ;;
                short-frame) reason='message truncated' ;;
                unready-slot) reason='invalid P010 SHM frame' ;;
            esac
            TERMUX_VA_SOCKET=$endpoint TERMUX_VA_SHM_ON_CONTROL=$shm \
                timeout -k 1s 6s "$out/probe-wire" "$reason" > "$out/$mode.client.log" 2>&1
            ;;
    esac
    wait "$pid"
    pid=
    printf '%s\tPASS\n' "$mode" | tee -a "$out/results.tsv"
done
(cd -- "$out" && sha256sum fixture.hevc inline.p010le shm.p010le) | tee "$out/output.sha256"
