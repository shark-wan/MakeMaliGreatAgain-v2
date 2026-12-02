#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'Usage: %s PREPARED_DEBIAN_CHROMIUM_SOURCE
' "$0" >&2
    exit 2
fi

patch_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../patches" && pwd)
cd -- "$1"
build=out/Release
jobs=${MMGA_CHROMIUM_JOBS:-2}
if [[ ! $jobs =~ ^[1-9][0-9]*$ ]]; then
    printf 'MMGA_CHROMIUM_JOBS must be a positive integer
' >&2
    exit 2
fi

expected_version='156.0.8078.108-1~deb13u1'
version=$(dpkg-parsechangelog -S Version)
if [[ $version != "$expected_version" || ! -x $build/gn || ! -d pre-gen/arch ]]; then
    printf 'Expected a configured Debian Chromium %s ARM64 cross-build tree
' "$expected_version" >&2
    exit 2
fi
if ! /usr/bin/brotli --version >/dev/null 2>&1; then
    printf 'Install the Debian brotli package for the build host architecture.\n' >&2
    exit 2
fi

# Hold the lock across patching, GN generation, and Ninja.
exec 9>"$build/.mmga-chromium-build.lock"
if ! flock -n 9; then
    printf 'A Chromium candidate build already holds the lock
' >&2
    exit 2
fi

for name in chromium-wayland-honor-bt709-dmabuf chromium-wayland-mali-gpu-broker chromium-cross-host-brotli; do
    patch_file=$patch_directory/$name.patch
    if patch --batch --forward --fuzz=0 --dry-run -p1 <"$patch_file" >/dev/null; then
        patch --batch --forward --fuzz=0 -p1 <"$patch_file"
    elif ! patch --batch --reverse --fuzz=0 --dry-run -p1 <"$patch_file" >/dev/null; then
        printf 'Cannot apply or verify %s
' "$patch_file" >&2
        exit 2
    fi
done

export DEB_BUILD_PROFILES=cross DEB_BUILD_OPTIONS="parallel=$jobs terse"
eval "$(dpkg-architecture -aarm64 -s)"

# GN's Debian unbundle toolchain reads compiler and linker settings from the
# environment. Reuse the exports and architecture defines from debian/rules.
make --no-print-directory -f debian/rules -f - mmga-chromium-vaapi MMGA_JOBS="$jobs" <<'MAKE'
.PHONY: mmga-chromium-vaapi
mmga-chromium-vaapi:
	./out/Release/gn gen out/Release --args="$(filter-out use_v4l2_codec=true,$(defines)) use_v4l2_codec=false mmga_use_system_brotli=true"
	python3 debian/deb_pre_gen.py -C out/Release add-ninja-hooks
	grep -Fx 'use_vaapi = true' out/Release/args.gn
	grep -Fx 'use_v4l2_codec = false' out/Release/args.gn
	grep -Fx 'mmga_use_system_brotli = true' out/Release/args.gn
	grep -E -m1 'USE_VAAPI=true .*USE_V4L2_CODEC=false' out/Release/toolchain.ninja
	grep -Eq '^  command = .*clang\+\+-22 +-MD ' out/Release/toolchain.ninja
	ninja -C out/Release -j $(MMGA_JOBS) chrome chrome_sandbox
MAKE

for binary in chrome chrome_sandbox; do
    readelf -h "$build/$binary" | grep -E 'Machine: +AArch64'
done
