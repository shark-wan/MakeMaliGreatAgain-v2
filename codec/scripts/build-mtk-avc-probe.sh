#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
ndk=${ANDROID_NDK_HOME:-/root/MakeMaliGreatAgain/build/anland/android-toolchain/sdk/ndk/29.0.13113456}
p="$ndk/toolchains/llvm/prebuilt/linux-x86_64"
s="$p/sysroot/usr/lib/aarch64-linux-android/29"
b="$p/lib/clang/20/lib/linux/libclang_rt.builtins-aarch64-android.a"
cc=${CC:-clang-19}
ld=${LD:-/usr/bin/ld.lld-19}
command -v "$cc" >/dev/null
command -v "$ld" >/dev/null
mkdir -p "$root/build"
obj=$(mktemp /tmp/mmga-media-mtk-avc-probe.XXXXXX.o)
trap 'unlink "$obj" 2>/dev/null || true' EXIT
"$cc" --target=aarch64-linux-android29 --sysroot="$p/sysroot" \
  -resource-dir "$p/lib/clang/20" -O2 -Wall -Wextra -Werror -std=c11 \
  -c "$root/probe/mtk_avc_probe.c" -o "$obj"
"$ld" -m aarch64linux --sysroot="$p/sysroot" -EL -z now -z relro \
  --hash-style=gnu -pie -dynamic-linker /system/bin/linker64 --build-id \
  -o "$root/build/mtk-avc-probe" "$s/crtbegin_dynamic.o" "$obj" \
  -L"$s" -lmediandk -lc -ldl -lm "$b" "$s/crtend_android.o" \
  -rpath-link "$s"
file "$root/build/mtk-avc-probe"
readelf -l "$root/build/mtk-avc-probe" | grep -F 'interpreter'
