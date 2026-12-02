#!/usr/bin/env bash
set -euo pipefail
stage=${1:?usage: check-coexist.sh STAGE}
lib=$stage/usr/lib/aarch64-linux-gnu
# The staged bridge must not bundle or depend on Vulkan; PanVK/Zink DSOs remain
# system-owned and are not shadowed by this prefix.
test ! -e "$lib/libvulkan_panfrost.so"
test ! -e "$lib/dri/panfrost_dri.so"
test ! -e "$lib/dri/zink_dri.so"
! readelf -d "$lib/libgallium-27.0.0-devel.so" | grep -F 'NEEDED' | grep -F 'libvulkan'
readelf -d "$lib/libgallium-27.0.0-devel.so" | grep -F '[libgallium-27.0.0-devel.so]' >/dev/null
printf 'PASS coexistence namespace (no bundled PanVK/Zink/Vulkan DSOs)\n'
