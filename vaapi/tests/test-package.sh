#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d /tmp/mmga-vaapi-package-test.XXXXXXXX)
cleanup() { find "$tmp" -depth -delete; }
trap cleanup EXIT
"$root/vaapi/scripts/stage-runtime.sh" "$tmp/stage" >"$tmp/stage.log"
"$root/vaapi/scripts/check-runtime.sh" "$tmp/stage" >"$tmp/check.log"
"$root/vaapi/tests/test-loader.sh" "$tmp/stage" >"$tmp/loader.log"
grep -q '^PASS bridge_sha256$' "$tmp/check.log"
grep -q '^PASS driver_symlink$' "$tmp/check.log"
grep -q '^PASS va_init$' "$tmp/check.log"
test "$(readlink "$tmp/stage/usr/lib/aarch64-linux-gnu/dri/termuxva_drv_video.so")" = ../libgallium-27.0.0-devel.so
printf 'PASS package_staging\n'
"$root/vaapi/tests/test-static.sh"
