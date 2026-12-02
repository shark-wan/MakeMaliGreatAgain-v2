#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
export LC_ALL=C

if [[ $# < 6 || $# > 8 || ( $6 != dropped && $6 != preserved && $6 != capture ) ]]; then
    printf 'usage: %s FFMPEG_EOS_BUILD MESA_VA_BUILD ARM64_SYSROOT AV1_FIXTURE_DIR NEW_OUTPUT_DIR {dropped|preserved|capture} [inline|shm] [CAPTURE_BASENAME]\n' "$0" >&2
    exit 2
fi
transport=${7:-inline}
case $transport in
    inline) shm=0 ;;
    shm) shm=1 ;;
    *) printf 'transport must be inline or shm\n' >&2; exit 2 ;;
esac
test_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
candidate=$(realpath -e -- "$1")
mesa=$(realpath -e -- "$2")
sysroot=$(realpath -e -- "$3")
fixture=$(realpath -e -- "$4")
mkdir -- "$5"
out=$(realpath -e -- "$5")
expected=$6
name=${8:-grain}
if [[ ! $name =~ ^[a-zA-Z0-9_-]+$ || ( $# == 8 && $expected != capture ) ]]; then
    printf 'only capture mode supports a custom fixture basename\n' >&2
    exit 2
fi
lib=$mesa/stage/usr/lib/aarch64-linux-gnu
device=${MMGA_TEST_VA_DEVICE:-/dev/dri/renderD128}
frames=240

(cd -- "$fixture" && sha256sum --check --strict SHA256SUMS)
inputs=("$fixture/$name.mp4" "$fixture/$name.nv12")
if [[ $expected != capture ]]; then
    inputs+=("$fixture/grain.clean.nv12")
fi
sha256sum "${inputs[@]}" "$candidate/cross/ffmpeg" \
    "$lib/dri/termuxva_drv_video.so" "$lib/libtva_drm_shim_wayland.so" > "$out/inputs.sha256"

scratch=$(mktemp -d /tmp/mmga-va-av1-grain.XXXXXXXX)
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
timeout -k 1s 40s python3 "$test_dir/mock-p010-daemon.py" "$endpoint" \
    "$fixture/$name.nv12" "$transport" --codec av1 --drain-tail 2 --sessions 1 \
    --width 160 --height 96 --frames "$frames" --av1-capture "$out/$name.bridge.obu" \
    > "$out/daemon.log" 2>&1 &
mock_pid=$!
for _ in {1..100}; do
    [[ ! -S $endpoint ]] || break
    sleep 0.02
done
[[ -S $endpoint ]]
timeout -k 1s 35s qemu-aarch64 -L "$sysroot" \
    -E LIBVA_DRIVER_NAME=termuxva -E "LIBVA_DRIVERS_PATH=$lib/dri" \
    -E "LD_PRELOAD=$lib/libtva_drm_shim_wayland.so" \
    -E TERMUX_VA_BRIDGE=1 -E TERMUX_VA_GPU_BACKEND=sw -E TERMUX_VA_HEVC_P010=1 \
    -E "TERMUX_VA_SOCKET=$endpoint" \
    -E "TERMUX_VA_SHM_ON_CONTROL=$shm" -E "DMD_WANT_SHM=$shm" -E MMGA_VA_EXPLICIT_EOS=1 -E DMD_VA_LOG=1 \
    "$candidate/cross/ffmpeg" -hide_banner -nostdin -nostats -loglevel verbose -xerror \
    -vaapi_device "$device" -hwaccel vaapi -hwaccel_output_format vaapi \
    -c:v av1 -threads 1 -i "$fixture/$name.mp4" -vf hwdownload,format=nv12 \
    -pix_fmt nv12 -c:v rawvideo -threads:v 1 -f rawvideo "$out/$name.mock.nv12" \
    > "$out/client.log" 2>&1
wait "$mock_pid"
mock_pid=
grep -Fx "frames=$frames drains=1" "$out/daemon.log"
if [[ $expected == capture ]]; then
    sha256sum "$out/$name.bridge.obu" "$out/$name.mock.nv12" > "$out/outputs.sha256"
    exit 0
fi
python3 - "$fixture/grain.nv12" "$out/grain.mock.nv12" <<'PY' > "$out/surface.tsv"
from pathlib import Path
import sys

reference, downloaded = [Path(path).read_bytes() for path in sys.argv[1:]]
frame_bytes = 160 * 96 * 3 // 2
assert len(downloaded) == len(reference) == 240 * frame_bytes
matching = zero = 0
for offset in range(0, len(downloaded), frame_bytes):
    frame = downloaded[offset:offset + frame_bytes]
    matching += frame == reference[offset:offset + frame_bytes]
    zero += not any(frame)
print("downloaded_frames\tmatching_mock_input\tall_zero")
print(f"240\t{matching}\t{zero}")
PY

ffmpeg -hide_banner -nostdin -loglevel info -xerror \
    -i "$fixture/grain.mp4" -map 0:v:0 -c copy -bsf:v trace_headers -f null - \
    > /dev/null 2> "$out/source.obu.log"
ffmpeg -hide_banner -nostdin -loglevel info -xerror \
    -r 30 -f obu -i "$out/grain.bridge.obu" -map 0:v:0 -c copy -bsf:v trace_headers -f null - \
    > /dev/null 2> "$out/bridge.obu.log"
ffmpeg -hide_banner -nostdin -loglevel warning -xerror \
    -r 30 -f obu -c:v libdav1d -i "$out/grain.bridge.obu" \
    -pix_fmt nv12 -f rawvideo "$out/grain.bridge.nv12" 2> "$out/decode.log"

printf 'stream\tgrain_on_sequence_headers\tapply_grain_0\tapply_grain_1\n' > "$out/grain.tsv"
for stream in source bridge; do
    awk -v stream="$stream" '
        $NF == 1 && / film_grain_params_present +1 = / { ++sequence }
        $NF == 0 && / apply_grain +0 = / { ++disabled }
        $NF == 1 && / apply_grain +1 = / { ++enabled }
        END { printf "%s\t%d\t%d\t%d\n", stream, sequence, disabled, enabled }
    ' "$out/$stream.obu.log" >> "$out/grain.tsv"
done
case $expected in
    dropped)
        bridge_disabled=$frames bridge_enabled=0
        equal="$fixture/grain.clean.nv12" different="$fixture/grain.nv12"
        ;;
    preserved)
        bridge_disabled=0 bridge_enabled=$frames
        equal="$fixture/grain.nv12" different="$fixture/grain.clean.nv12"
        cmp "$equal" "$out/grain.mock.nv12"
        ;;
esac
cat "$out/grain.tsv"
awk -v frames="$frames" -v disabled="$bridge_disabled" -v enabled="$bridge_enabled" '
    $1 == "source" && $2 > 0 && $3 == 0 && $4 == frames { source_ok = 1 }
    $1 == "bridge" && $2 > 0 && $3 == disabled && $4 == enabled { bridge_ok = 1 }
    END { exit !(source_ok && bridge_ok) }
' "$out/grain.tsv"
cmp "$equal" "$out/grain.bridge.nv12"
if cmp -s "$different" "$out/grain.bridge.nv12"; then
    printf 'decoded bridge OBU unexpectedly matches %s\n' "$different" >&2
    exit 1
fi
cat "$out/surface.tsv"
sha256sum "$out"/grain.bridge.{obu,nv12} "$out/grain.mock.nv12" > "$out/outputs.sha256"
