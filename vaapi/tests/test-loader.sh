#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
stage=${1:?usage: test-loader.sh STAGE}
lib=$stage/usr/lib/aarch64-linux-gnu
tmp=$(mktemp -d /tmp/mmga-vaapi-loader.XXXXXXXX)
cleanup() { find "$tmp" -depth -delete; }
trap cleanup EXIT
cc -O2 -Wall -Wextra -std=c11 "$root/vaapi/tests/loader-probe.c" -ldl -o "$tmp/loader-probe"
file "$tmp/loader-probe" | grep -F 'ARM aarch64' >/dev/null
env -u LIBVA_DRIVER_NAME -u LIBVA_DRIVERS_PATH -u TERMUX_VA_SOCKET \
    LD_LIBRARY_PATH="$lib" \
    "$tmp/loader-probe" "$lib/dri/termuxva_drv_video.so" "$lib/libtva_drm_shim_wayland.so"
