#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
    printf 'Usage: %s FIREFOX_SOURCE_TARBALL BUILD_DIRECTORY\n' "${0##*/}" >&2
    exit 2
fi
if [[ $(dpkg --print-architecture) != amd64 ]]; then
    printf 'Run this cross-build on an amd64 Debian 13 host.\n' >&2
    exit 2
fi

browser_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tarball=$(realpath -e -- "$1")
work=$(realpath -m -- "$2")
source_sha256=$(sha256sum <"$tarball")
source_sha256=${source_sha256%% *}
case $source_sha256 in
    7f8715ee7de2cf36a156216a9b1c7f26d1653010e65793bb2fce66e12edb6ea0) version=153.7.0 ;;
    824d5e0bbcae30825ee4ec3267d21018b01d33ac2fda50065de8c41153d4ec85) version=153.8.0 ;;
    *)
        printf 'Unrecognized Firefox ESR source tarball SHA-256.\n' >&2
        exit 1
        ;;
esac
source_dir=$work/firefox-$version
jobs=${MMGA_FIREFOX_JOBS:-2}
if [[ ! $jobs =~ ^[1-9][0-9]*$ ]]; then
    printf 'MMGA_FIREFOX_JOBS must be a positive integer.\n' >&2
    exit 2
fi

patches=(
    firefox-explicit-vaapi-without-v4l2.patch
    firefox-termux-va-rdd-broker.patch
    firefox-rdd-software-egl.patch
)
if [[ ${MMGA_FIREFOX_VAAPI_TIMING:-0} == 1 ]]; then
    patches+=(firefox-vaapi-timing.patch)
fi
if [[ ${MMGA_FIREFOX_VAAPI_QUEUE:-0} == 1 ]]; then
    patches+=(firefox-vaapi-queue-depth.patch)
fi
if [[ ${MMGA_FIREFOX_VAAPI_EXPLICIT_EOS:-0} == 1 ]]; then
    if [[ ${MMGA_FIREFOX_VAAPI_QUEUE:-0} != 1 ]]; then
        printf 'MMGA_FIREFOX_VAAPI_EXPLICIT_EOS requires MMGA_FIREFOX_VAAPI_QUEUE=1.\n' >&2
        exit 2
    fi
    patches+=(firefox-vaapi-explicit-eos.patch)
fi
patches_sha256=$(cd -- "$browser_dir/patches" && sha256sum -- "${patches[@]}" | sha256sum)
stamp="$source_sha256 ${patches_sha256%% *}"
if [[ ! -d $source_dir ]]; then
    mkdir -p -- "$work"
    stage=$(mktemp -d "$work/firefox-source.XXXXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    tar -xf "$tarball" -C "$stage"
    for patch in "${patches[@]}"; do
        patch --batch --forward --fuzz=0 -d "$stage/firefox-$version" -p1 <"$browser_dir/patches/$patch"
    done
    printf '%s\n' "$stamp" >"$stage/firefox-$version/.mmga-source"
    mv -T -- "$stage/firefox-$version" "$source_dir"
else
    if [[ ! -f $source_dir/.mmga-source || $(<"$source_dir/.mmga-source") != "$stamp" ]]; then
        printf 'Source or patches changed. Use a fresh build directory.\n' >&2
        exit 1
    fi
fi

export CC='clang-22 --target=aarch64-linux-gnu'
export CXX='clang++-22 --target=aarch64-linux-gnu'
export HOST_CC=clang-22 HOST_CXX=clang++-22 PKG_CONFIG=aarch64-linux-gnu-pkgconf
export WASM_CC=clang-19 WASI_SYSROOT=/usr
# Configure probes the compiler before applying WASM_CXXFLAGS.
export WASM_CXX='clang++-19 -nostdinc++ -isystem /usr/include/wasm32-wasi/c++/v1'
export MOZBUILD_STATE_PATH="$work/mozbuild-state" MOZCONFIG="$browser_dir/firefox-arm64.mozconfig"
cd -- "$source_dir"
./mach configure
./mach build -j"$jobs"
