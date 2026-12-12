#!/usr/bin/env bash
# Shared Linux-hosted NDK setup for the AVC probes. ARM64 build hosts can
# supply their own Clang and LLD while using the same target sysroot.
ndk=${ANDROID_NDK_HOME:-/root/MakeMaliGreatAgain/build/anland/android-toolchain/sdk/ndk/29.0.13113456}
p=$ndk/toolchains/llvm/prebuilt/linux-x86_64
cc=${CC:-clang-19}
ld=${LD:-/usr/bin/ld.lld-19}
if [[ -z ${CC:-} ]] && ! command -v "$cc" >/dev/null; then cc=$p/bin/clang; fi
if [[ -z ${LD:-} && ! -x $ld ]]; then ld=$p/bin/ld.lld; fi
builtins=("$p"/lib/clang/*/lib/linux/libclang_rt.builtins-aarch64-android.a)
if (( ${#builtins[@]} != 1 )) || [[ ! -f ${builtins[0]} ]]; then
    printf 'Expected one AArch64 compiler runtime under %s/lib/clang\n' "$p" >&2
    exit 1
fi
resource=${CLANG_RESOURCE_DIR:-${builtins[0]%/lib/linux/*}}
mkdir -p "$root/build"
objects=$(mktemp -d)
trap 'rm -r -- "$objects"' EXIT

link_avc_probe() {
    local api=$1 output=$2
    shift 2
    local lib=$p/sysroot/usr/lib/aarch64-linux-android/$api
    "$ld" -m aarch64linux --sysroot="$p/sysroot" -EL -z now -z relro \
        --hash-style=gnu -pie -dynamic-linker /system/bin/linker64 --build-id \
        -o "$output" "$lib/crtbegin_dynamic.o" -L"$lib" "$@" -lc -ldl -lm \
        "${builtins[0]}" "$lib/crtend_android.o" -rpath-link "$lib"
    file "$output"
    readelf -l "$output" | grep -F 'interpreter'
}
