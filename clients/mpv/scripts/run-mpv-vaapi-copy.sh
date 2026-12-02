#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
socket=${TERMUX_VA_SOCKET:-/tmp/mmga-vaapi-20261125/run/termux-va.sock}
shim=${TVA_DRM_SHIM:-/usr/lib/aarch64-linux-gnu/libtva_drm_shim_wayland.so}
driver_path=${LIBVA_DRIVERS_PATH:-/usr/lib/aarch64-linux-gnu/dri}
stamp=$(date -u +%Y%m%dT%H%M%SZ)
out=${OUT_DIR:-"$root/.tmp/mpv-$stamp"}
mkdir -p "$out/frames"

test -S "$socket"
test -r "$shim"

fixture=${MMGA_MPV_FIXTURE:-$out/avc-720p-30f.h264}
if [[ -z ${MMGA_MPV_FIXTURE:-} ]]; then
  ffmpeg -hide_banner -loglevel warning -y \
    -f lavfi -i 'testsrc2=size=1280x720:rate=30' \
    -frames:v 30 -c:v libx264 -profile:v baseline -pix_fmt yuv420p \
    -bf 0 -g 30 -qp 30 -x264-params 'sei=0:aud=0' \
    -bsf:v h264_mp4toannexb -f h264 "$fixture" \
    >"$out/generate.log" 2>&1
fi
test -s "$fixture"

set +e
env \
  LD_PRELOAD="$shim" \
  LIBVA_DRIVER_NAME=termuxva \
  LIBVA_DRIVERS_PATH="$driver_path" \
  LIBVA_MESSAGING_LEVEL=2 \
  TERMUX_VA_BRIDGE=1 \
  TERMUX_VA_GPU_BACKEND=sw \
  TERMUX_VA_SOCKET="$socket" \
  TERMUX_VA_DRM_SHIM_LOG="${TERMUX_VA_DRM_SHIM_LOG:-1}" \
  timeout --signal=TERM --kill-after=5s 60s \
  mpv --no-config \
    --hwdec=vaapi-copy \
    --vaapi-device="${MMGA_MPV_VAAPI_DEVICE:-/dev/dri/card0}" \
    --hwdec-software-fallback=no \
    --vo=image --vo-image-format=png --vo-image-outdir="$out/frames" \
    --ao=null --frames=30 --msg-level=all=v \
    --log-file="$out/mpv.verbose.log" \
    "$fixture" \
  >"$out/mpv.stdout.log" 2>&1
rc=$?
set -e

frames=$(cd -- "$out/frames" && find . -maxdepth 1 -type f -name '*.png' | wc -l)
unique=0
if [ "$frames" -gt 0 ]; then
  sha256sum "$out"/frames/*.png >"$out/frames.sha256"
  unique=$(awk '{print $1}' "$out/frames.sha256" | sort -u | wc -l)
fi

grep -Fq 'va_openDriver() returns 0' "$out/mpv.stdout.log"
grep -Fq 'Using hardware decoding (vaapi-copy)' "$out/mpv.stdout.log"
grep -Fq 'Using software decoding' "$out/mpv.stdout.log" && failed_fallback=1 || failed_fallback=0
test "$failed_fallback" -eq 0
test "$rc" -eq 0
test "$frames" -eq 30
test "$unique" -gt 1

printf 'RESULT PASS out=%s mpv_rc=%s frames=%s unique_sha256=%s\n' "$out" "$rc" "$frames" "$unique"
