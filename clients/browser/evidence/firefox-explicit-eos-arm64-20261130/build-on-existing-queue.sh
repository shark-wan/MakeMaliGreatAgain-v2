#!/usr/bin/env bash
set -euo pipefail
stage=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
trap 'status=$?; printf "%s\n" "$status" >"$stage/status"; date -Iseconds >"$stage/finished"' EXIT
source_root=$HOME/firefox-cross/firefox-153.7.0
obj=$source_root/obj-mmga-arm64
baseline=$HOME/firefox-vaapi-queue-depth.ZsfzmFWU
package=firefox-153.7.0.en-US.linux-aarch64.tar.xz
queue_patch=$stage/firefox-vaapi-queue-depth.patch
eos_patch=$stage/firefox-vaapi-explicit-eos.patch

cd "$source_root"
exec 9>"$HOME/firefox-cross/.mmga-incremental.lock"
flock -n 9
date -Iseconds >"$stage/started"
{
    printf '%s  %s\n' 'fe7a50a28cb7f7e4e7211aaa29058ef3941abb9d24fc3229e24b6f3db84df52e' "$eos_patch"
    printf '%s  %s\n' '52e3643f7532845c437bebaaf903c2fce9fc077ac920c84f610e7de5ba914b42' "$queue_patch"
    printf '%s  %s\n' '299b933c5453050ce384b59775b0eb34c801d9beb639bb0242373652230d1474' "$baseline/$package"
    printf '%s  %s\n' '7f8715ee7de2cf36a156216a9b1c7f26d1653010e65793bb2fce66e12edb6ea0' "$HOME/mmga-firefox/firefox-153.7.0esr.source.tar.xz"
} >"$stage/inputs.sha256"
sha256sum -c "$stage/inputs.sha256"
patch --dry-run --silent --batch --reverse --fuzz=0 -p1 <"$queue_patch"
patch --dry-run --batch --forward --fuzz=0 -p1 <"$eos_patch"
sed -n 's|^--- a/||p' "$eos_patch" >"$stage/patch-files"
tar -cf "$stage/source-before-eos.tar" -T "$stage/patch-files"
xargs -d '\n' sha256sum <"$stage/patch-files" >"$stage/source-before-eos.sha256"
cp "$obj/.mozconfig" "$stage/mozconfig.used"
patch --batch --forward --fuzz=0 -p1 <"$eos_patch"
xargs -d '\n' sha256sum <"$stage/patch-files" >"$stage/source-after-eos.sha256"

export CC='clang-22 --target=aarch64-linux-gnu'
export CXX='clang++-22 --target=aarch64-linux-gnu'
export HOST_CC=clang-22 HOST_CXX=clang++-22 PKG_CONFIG=aarch64-linux-gnu-pkgconf
export WASM_CC=clang-19 WASI_SYSROOT=/usr
export WASM_CXX='clang++-19 -nostdinc++ -isystem /usr/include/wasm32-wasi/c++/v1'
export MOZBUILD_STATE_PATH="$HOME/firefox-cross/mozbuild-state"
export MOZCONFIG="$HOME/mmga-firefox/firefox.mozconfig"
./mach build -j1 >"$stage/build.log" 2>&1
./mach package >"$stage/package.log" 2>&1
cp -- "$obj/dist/$package" "$stage/$package"
(cd "$stage" && sha256sum -- "$package" >SHA256SUMS)
