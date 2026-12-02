#!/usr/bin/env bash
# Cross-build the matched OpenCL timing probe for Debian and stock Android.
set -euo pipefail
umask 022

if [[ $# != 5 ]]; then
    echo "Usage: $0 DEBIAN_SYSROOT NDK_SYSROOT ANDROID_CLANG_RESOURCE STOCK_MALI_DSO OUTPUT_PARENT" >&2
    exit 2
fi
project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
debian=$(realpath -e -- "$1")
android=$(realpath -e -- "$2")
resource=$(realpath -e -- "$3")
mali=$(realpath -e -- "$4")
output_parent=$(realpath -e -- "$5")
compiler=${CLANG:-clang-17}
linker=${LLD:-lld-17}

[[ -r $debian/usr/include/CL/cl.h &&
   -r $debian/usr/lib/aarch64-linux-gnu/libOpenCL.so &&
   -r $android/usr/lib/aarch64-linux-android/35/crtbegin_dynamic.o &&
   -r $resource/lib/linux/libclang_rt.builtins-aarch64-android.a &&
   -f $mali && -d $output_parent ]] || {
    echo 'Incomplete Debian ARM64, Android API 35, or stock Mali build inputs' >&2
    exit 2
}
mali_dynamic=$(readelf -d -- "$mali")
if [[ $mali_dynamic != *'Library soname: [libGLES_mali.so]'* ]]; then
    echo 'The Android comparison requires the stock libGLES_mali.so, not an ICD loader' >&2
    exit 2
fi

out=$(mktemp -d "$output_parent/opencl-profile.XXXXXXXX")
printf 'output=%s\n' "$out"
source_file=$project/opencl/tests/vector-add.c
debian_elf=$out/vector-add-profile-debian-arm64
android_elf=$out/vector-add-profile-android-arm64
common=("-fuse-ld=$linker" -std=c11 -O2 -Wall -Wextra -Werror)
"$compiler" --target=aarch64-linux-gnu --gcc-toolchain="${GNU_TOOLCHAIN:-/usr}" \
    --sysroot="$debian" "${common[@]}" "$source_file" -lOpenCL -o "$debian_elf"

# Add only the shared OpenCL headers to the bionic include search path.
mkdir "$out/include"
ln -s "$debian/usr/include/CL" "$out/include/CL"
"$compiler" --target=aarch64-linux-android35 --sysroot="$android" \
    -resource-dir "$resource" -rtlib=compiler-rt "${common[@]}" \
    -I"$out/include" "$source_file" "$mali" -o "$android_elf"

sha256sum "$android_elf" "$debian_elf"
