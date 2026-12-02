#!/usr/bin/env bash
set -euo pipefail

if (( $# != 3 )); then
    printf 'Usage: %s OPENCL_HEADERS_INCLUDE ARM64_LIBOPENCL_SO_1 OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
headers=$(realpath -e -- "$1")
loader=$(realpath -e -- "$2")
[[ -r $headers/CL/cl.h ]] || { printf '%s\n' 'OpenCL headers are missing.' >&2; exit 1; }
mkdir -p -- "$3"
out=$(realpath -e -- "$3")
work=$(mktemp -d -- "$out/.mmga-checks.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
export LC_ALL=C SOURCE_DATE_EPOCH=1796083200
umask 022

readelf -h "$loader" | grep -Eq 'Machine:[[:space:]]*AArch64'
readelf -d "$loader" | grep -F '(SONAME)' | grep -F '[libOpenCL.so.1]' >/dev/null
root=$work/pkg
install -d "$root/DEBIAN" "$root/usr/libexec/mmga"
compiler=${CC:-aarch64-linux-gnu-gcc}
if [[ $(uname -m) == aarch64 ]]; then compiler=${CC:-cc}; fi
"$compiler" -std=c11 -O2 -Wall -Wextra -Werror -I "$headers" \
    "$repo/opencl/tests/vector-add.c" "$loader" -o "$root/usr/libexec/mmga/opencl-vector-add"
readelf -h "$root/usr/libexec/mmga/opencl-vector-add" | grep -Eq 'Machine:[[:space:]]*AArch64'
readelf -d "$root/usr/libexec/mmga/opencl-vector-add" | grep -F 'Shared library: [libOpenCL.so.1]' >/dev/null
cat >"$root/DEBIAN/control" <<'CONTROL'
Package: mmga-v2-runtime-checks
Version: 0.2.0
Architecture: arm64
Section: utils
Priority: optional
Depends: libc6 (>= 2.34), ocl-icd-libopencl1, glmark2-wayland
Maintainer: MakeMaliGreatAgain contributors
Description: GPU workload checks for the MakeMaliGreatAgain v2 rootfs
 The OpenCL probe compiles a vector-add kernel, dispatches on the GPU and
 verifies its entire output against a CPU reference.
 The Wayland smoke check draws a window with glmark2 and checks the renderer.
CONTROL
package=mmga-v2-runtime-checks_0.2.0_arm64.deb
dpkg-deb --root-owner-group --build "$root" "$work/$package" >&2
dpkg-deb --contents "$work/$package" >/dev/null
mv -f -- "$work/$package" "$out/"
printf '%s\n' "$out/$package"
