#!/usr/bin/env bash
# Build the fixed offscreen compute and graphics probes for Debian (glibc) and
# Android (bionic). Single-job builds only; each generated SPIR-V header is
# shared byte-for-byte by both binaries.
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
shared=/root/MakeMaliGreatAgain
ndk=${ANDROID_NDK_ROOT:-$shared/build/anland/android-toolchain/sdk/ndk/29.0.13113456}
ndk_toolchain=$ndk/toolchains/llvm/prebuilt/linux-x86_64
syroot=$ndk_toolchain/sysroot

output_base=${MMGA_PERF_OUTPUT_DIR:-$project/build/perf}
out=$output_base
compute_options=()
compute_source=compute_recurrence.comp
case ${MMGA_COMPUTE_RECURRENCE:-affine} in
    affine) ;;
    nonlinear)
        out+=/nonlinear
        compute_options=(-DMMGA_COMPUTE_NONLINEAR=1)
        ;;
    *)
        printf 'MMGA_COMPUTE_RECURRENCE must be affine or nonlinear\n' >&2
        exit 2
        ;;
esac
case ${MMGA_COMPUTE_WORKLOAD:-recurrence} in
    recurrence) ;;
    nonlinear)
        out=$output_base/nonlinear
        compute_options=(-DMMGA_COMPUTE_NONLINEAR=1)
        ;;
    vector-add)
        out=$output_base/vector-add
        compute_source=compute_vector_add.comp
        compute_options=(-DMMGA_COMPUTE_VECTOR_ADD=1)
        ;;
    *)
        printf 'MMGA_COMPUTE_WORKLOAD must be recurrence, nonlinear or vector-add\n' >&2
        exit 2
        ;;
esac
local_size=${MMGA_RECURRENCE_LOCAL_SIZE:-4}
case $local_size in
    4) ;;
    16|32|64|128)
        if [[ $compute_source != compute_recurrence.comp ]]; then
            echo 'MMGA_RECURRENCE_LOCAL_SIZE only applies to the recurrence workload' >&2
            exit 2
        fi
        out+=/local-$local_size
        compute_options+=("-DMMGA_RECURRENCE_LOCAL_SIZE=$local_size")
        ;;
    *)
        echo 'MMGA_RECURRENCE_LOCAL_SIZE must be 4, 16, 32, 64, or 128' >&2
        exit 2
        ;;
esac
case ${MMGA_RECURRENCE_UNROLL:-1} in
    1) ;;
    8)
        if [[ ${MMGA_COMPUTE_WORKLOAD:-recurrence} != recurrence ||
              ${MMGA_COMPUTE_RECURRENCE:-affine} != affine ]]; then
            echo 'MMGA_RECURRENCE_UNROLL=8 requires the affine recurrence workload' >&2
            exit 2
        fi
        out+=/unroll-8
        compute_options+=(-DMMGA_COMPUTE_UNROLL8=1)
        ;;
    *)
        echo 'MMGA_RECURRENCE_UNROLL must be 1 or 8' >&2
        exit 2
        ;;
esac
mkdir -p "$out"

glslang=${GLSLANG_VALIDATOR:-glslangValidator}
if command -v "$glslang" >/dev/null; then
    shader_compiler=("$glslang" -V --target-env vulkan1.1)
elif [[ -x $ndk/shader-tools/linux-x86_64/glslc && $(uname -m) == x86_64 ]]; then
    shader_compiler=("$ndk/shader-tools/linux-x86_64/glslc" --target-env=vulkan1.1)
else
    echo "glslangValidator or NDK glslc is required to compile shared shaders" >&2
    exit 1
fi
"${shader_compiler[@]}" \
    "${compute_options[@]}" -o "$out/compute_recurrence.spv" \
    "$project/tests/perf/$compute_source"
"${shader_compiler[@]}" \
    -o "$out/graphics_pattern.vert.spv" \
    "$project/tests/perf/graphics_pattern.vert"
"${shader_compiler[@]}" \
    -o "$out/graphics_pattern.frag.spv" \
    "$project/tests/perf/graphics_pattern.frag"

python3 - "$out" <<'PY'
import hashlib
import pathlib
import struct
import sys

out = pathlib.Path(sys.argv[1])
for stem in ("compute_recurrence", "graphics_pattern.vert", "graphics_pattern.frag"):
    spv = (out / (stem + ".spv")).read_bytes()
    words = struct.unpack("<%dI" % (len(spv) // 4), spv)
    symbol = stem.replace(".", "_") + "_spv"
    lines = [f"/* generated from {stem}; do not edit */",
             f'static const char {symbol}_sha256[] = "{hashlib.sha256(spv).hexdigest()}";',
             f"static const uint32_t {symbol}[] = {{"]
    for i in range(0, len(words), 4):
        lines.append("    " + ", ".join("0x%08xu" % w for w in words[i:i + 4]) + ",")
    lines.append("};")
    (out / (stem + ".spv.h")).write_text("\n".join(lines) + "\n")
PY

cc=${CC:-cc}
linux_headers=()
linux_vulkan=(-lvulkan)
if [[ -n ${LINUX_VULKAN_HEADERS:-} ]]; then
    linux_headers=(-idirafter "$LINUX_VULKAN_HEADERS")
fi
if [[ -n ${LINUX_VULKAN_LIBDIR:-} ]]; then
    linux_vulkan=(-L"$LINUX_VULKAN_LIBDIR" -l:libvulkan.so.1)
fi
"$cc" -O2 -std=c11 -D_GNU_SOURCE -Wall -Wextra -Werror \
    "${compute_options[@]}" -I"$out" "${linux_headers[@]}" \
    "$project/tests/perf/compute-timing.c" -o "$out/compute-timing-linux" \
    "${linux_vulkan[@]}"
"$cc" -O2 -std=c11 -D_GNU_SOURCE -Wall -Wextra -Werror \
    -I"$out" "${linux_headers[@]}" "$project/tests/perf/graphics-timing.c" \
    -o "$out/graphics-timing-linux" "${linux_vulkan[@]}"
if [[ ${MMGA_PERF_HOSTPID:-0} == 1 ]]; then
    "$cc" -O2 -Wall -Wextra -Werror -static -o "$out/mmga-hostpid-exec" \
        "$project/scripts/mmga-hostpid-exec.c"
fi

# On x86-64 use the NDK compiler. An ARM64 build host needs its own clang
# binary and the NDK sysroot and compiler runtime.
android_clang=${ANDROID_CLANG:-$ndk_toolchain/bin/clang}
if [[ $(uname -m) == x86_64 ]]; then
    resource_dir=$("$ndk_toolchain/bin/clang" -print-resource-dir)
else
    android_clang=${ANDROID_CLANG:-clang}
    resource_dir=$(find "$ndk_toolchain/lib/clang" -mindepth 1 -maxdepth 1 -type d -print -quit)
fi
android_common=(
    --target=aarch64-linux-android34
    --sysroot="$syroot"
    -resource-dir="$resource_dir"
    -rtlib=compiler-rt
    -fuse-ld=lld
    -O2 -std=c11 -D_GNU_SOURCE -Wall -Wextra -Werror
)
"$android_clang" "${android_common[@]}" \
    "${compute_options[@]}" -I"$out" "$project/tests/perf/compute-timing.c" \
    -L"$syroot/usr/lib/aarch64-linux-android/34" -lvulkan \
    -o "$out/compute-timing-android"
"$android_clang" "${android_common[@]}" \
    -I"$out" "$project/tests/perf/graphics-timing.c" \
    -L"$syroot/usr/lib/aarch64-linux-android/34" -lvulkan \
    -o "$out/graphics-timing-android"

sha256sum "$out"/*.spv \
          "$out/compute-timing-linux" \
          "$out/compute-timing-android" \
          "$out/graphics-timing-linux" \
          "$out/graphics-timing-android"
