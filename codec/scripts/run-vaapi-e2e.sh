#!/usr/bin/env bash
# Reproduce the standard Debian VA-API -> termux-va -> Android MediaCodec path.
# This script never starts or stops the Android daemon; the caller owns it.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
sock=${TERMUX_VA_SOCKET:-/tmp/mmga-vaapi-20261125/run/termux-va.sock}
fixture96=${FIXTURE_96:-/root/mmga-sessions/media/codec/build/avc-5.au.h264}
fixture720=${FIXTURE_720:-/root/MakeMaliGreatAgain/build/codec.Mopw7mxi/720p30.h264}
driver_dir=${LIBVA_DRIVERS_PATH:-/usr/lib/aarch64-linux-gnu/dri}
shim=${TVA_DRM_SHIM:-/usr/lib/aarch64-linux-gnu/libtva_drm_shim_wayland.so}
device=${TVA_DEVICE:-/dev/mali0}
stamp=${STAMP:-$(date -u +%Y%m%dT%H%M%SZ)}
out=${OUT_DIR:-$root/build/vaapi-e2e-$stamp}
mkdir -p "$out"

require_file() { [ -f "$1" ] || { echo "missing file: $1" >&2; exit 2; }; }
require_file "$fixture96"
require_file "$fixture720"
require_file "$shim"
[ -S "$sock" ] || { echo "termux-va socket is not ready: $sock" >&2; exit 2; }

export LIBVA_DRIVER_NAME=termuxva
export LIBVA_DRIVERS_PATH="$driver_dir"
export TERMUX_VA_BRIDGE=1
export TERMUX_VA_GPU_BACKEND=sw
export TERMUX_VA_SOCKET="$sock"
export MESA_LOADER_DRIVER_OVERRIDE=llvmpipe
export LD_PRELOAD="$shim"

decoder_common=(-hide_banner -nostdin -vaapi_device "$device" -hwaccel vaapi -hwaccel_output_format vaapi)

{
  echo "timestamp=$stamp"
  echo "socket=$sock"
  echo "fixture96=$fixture96"
  echo "fixture720=$fixture720"
  echo "shim=$shim"
  echo "device=$device"
  echo "LIBVA_DRIVER_NAME=$LIBVA_DRIVER_NAME"
  echo "TERMUX_VA_GPU_BACKEND=$TERMUX_VA_GPU_BACKEND"
  echo "MESA_LOADER_DRIVER_OVERRIDE=$MESA_LOADER_DRIVER_OVERRIDE"
  ffmpeg -version | head -1
  ffprobe -version | head -1
} >"$out/environment.log" 2>&1

# A software 96x96 baseline keeps the same framemd5 sink format.
ffmpeg -hide_banner -nostdin -i "$fixture96" -map 0:v:0 \
  -c:v rawvideo -f framemd5 "$out/decode-96-software.framemd5" \
  >"$out/decode-96-software.stdout" 2>"$out/decode-96-software.stderr"
grep -c '^0,' "$out/decode-96-software.framemd5" >"$out/decode-96-software.frame-count.txt"
[ "$(cat "$out/decode-96-software.frame-count.txt")" -eq 5 ]

# Five-frame forced hardware decode.  hwdownload makes the VA surface -> NV12
# conversion explicit before the CPU-visible framemd5 sink.
ffmpeg "${decoder_common[@]}" -i "$fixture96" -map 0:v:0 \
  -vf 'hwdownload,format=nv12' -c:v rawvideo -f framemd5 "$out/decode-96.framemd5" \
  >"$out/decode-96.stdout" 2>"$out/decode-96.stderr"
grep -c '^0,' "$out/decode-96.framemd5" >"$out/decode-96.frame-count.txt"
[ "$(cat "$out/decode-96.frame-count.txt")" -eq 5 ]
grep -q '^0, *0, *0,' "$out/decode-96.framemd5"
grep -q '^0, *4, *4,' "$out/decode-96.framemd5"

# Thirty-frame 720p comparison.  hwaccel_output_format=vaapi keeps decoded
# frames as VA surfaces until the explicit CPU-visible framemd5 conversion.
ffmpeg "${decoder_common[@]}" -i "$fixture720" -frames:v 30 -map 0:v:0 \
  -vf 'hwdownload,format=nv12' -c:v rawvideo -f framemd5 "$out/decode-720.framemd5" \
  >"$out/decode-720.stdout" 2>"$out/decode-720.stderr"
grep -c '^0,' "$out/decode-720.framemd5" >"$out/decode-720.frame-count.txt"
[ "$(cat "$out/decode-720.frame-count.txt")" -eq 30 ]
grep -q '^0, *0, *0,' "$out/decode-720.framemd5"
grep -q '^0, *29, *29,' "$out/decode-720.framemd5"

# A short software source is uploaded once per encode so tests are independent
# of decoder state.  rawvideo+NV12 avoids an implicit CPU video filter here.
ffmpeg "${decoder_common[@]}" -f lavfi -i 'testsrc2=size=1280x720:rate=30' -frames:v 30 \
  -map 0:v:0 -vf 'format=nv12,hwupload' -c:v h264_vaapi -profile:v main -b:v 3M \
  -frames:v 30 "$out/encode-main.mp4" \
  >"$out/encode-main.stdout" 2>"$out/encode-main.stderr"
ffmpeg "${decoder_common[@]}" -f lavfi -i 'testsrc2=size=1280x720:rate=30' -frames:v 30 \
  -map 0:v:0 -vf 'format=nv12,hwupload' -c:v h264_vaapi -profile:v high -b:v 3M \
  -frames:v 30 "$out/encode-high.mp4" \
  >"$out/encode-high.stdout" 2>"$out/encode-high.stderr"

for profile in main high; do
  ffprobe -v error -select_streams v:0 -count_frames \
    -show_entries stream=codec_name,profile,width,height,nb_read_frames \
    -of default=noprint_wrappers=1 "$out/encode-$profile.mp4" \
    >"$out/encode-$profile.ffprobe.txt" 2>"$out/encode-$profile.ffprobe.stderr"
  grep -qx 'codec_name=h264' "$out/encode-$profile.ffprobe.txt"
  grep -qx "profile=${profile^}" "$out/encode-$profile.ffprobe.txt"
  grep -qx 'nb_read_frames=30' "$out/encode-$profile.ffprobe.txt"
done

# Baseline is intentionally expected to fail on c2.mtk.avc.encoder when it
# returns an unconstrained SPS.  Record the exact failure without hiding the
# Base/Main/High result.
set +e
ffmpeg "${decoder_common[@]}" -f lavfi -i 'testsrc2=size=1280x720:rate=30' -frames:v 30 \
  -map 0:v:0 -vf 'format=nv12,hwupload' -c:v h264_vaapi -profile:v constrained_baseline -b:v 3M \
  -frames:v 30 "$out/encode-baseline.mp4" \
  >"$out/encode-baseline.stdout" 2>"$out/encode-baseline.stderr"
baseline_rc=$?
set -e
echo "$baseline_rc" >"$out/encode-baseline.exit"
[ "$baseline_rc" -ne 0 ]
grep -q 'Failed to end picture encode' "$out/encode-baseline.stderr"

printf 'VA-API E2E PASS: 5/30 decode frames, Main/High 30-frame encode, Baseline rejected\n'
printf 'evidence=%s\n' "$out"
