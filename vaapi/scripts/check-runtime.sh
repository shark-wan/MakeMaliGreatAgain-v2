#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

[[ $# -eq 1 ]] || { printf 'usage: %s STAGE\n' "$0" >&2; exit 2; }
stage=$(cd "$1" && pwd)
lib=$stage/usr/lib/aarch64-linux-gnu
drv=$lib/dri/termuxva_drv_video.so
shim=$lib/libtva_drm_shim_wayland.so
export VAAPI_SOURCES_LOCK=$(vaapi_repo_root)/vaapi/sources.lock

fail=0
check() {
    local name=$1; shift
    if "$@"; then printf 'PASS %s\n' "$name"; else printf 'FAIL %s\n' "$name"; fail=1; fi
}
check bridge_sha256 test "$(sha256_file "$lib/libgallium-27.0.0-devel.so")" = "$(lock_value debian_bridge_so_sha256)"
check shim_sha256 test "$(sha256_file "$shim")" = "$(lock_value debian_shim_so_sha256)"
check bridge_build_id test "$(build_id "$lib/libgallium-27.0.0-devel.so")" = "$(lock_value debian_bridge_build_id)"
check shim_build_id test "$(build_id "$shim")" = "$(lock_value debian_shim_build_id)"
check driver_symlink test "$(readlink "$drv")" = "../libgallium-27.0.0-devel.so"
check arm64_bridge bash -c 'file "$1" | grep -F "ARM aarch64" >/dev/null' _ "$lib/libgallium-27.0.0-devel.so"
check arm64_shim bash -c 'file "$1" | grep -F "ARM aarch64" >/dev/null' _ "$shim"
check va_init grep -F '__vaDriverInit_1_22@' <(nm -D --defined-only "$lib/libgallium-27.0.0-devel.so")
check no_rpath test -z "$(readelf -d "$lib/libgallium-27.0.0-devel.so" | grep -E 'RPATH|RUNPATH' || true)"
check no_rpath_shim test -z "$(readelf -d "$shim" | grep -E 'RPATH|RUNPATH' || true)"
if [[ $fail -ne 0 ]]; then exit 1; fi
printf 'all runtime checks passed for %s\n' "$stage"
