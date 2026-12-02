#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
source_dir=${MMGA_OPENCL_SOURCE_DIR:-"$project/build/opencl/sources/clvk"}
build_dir=${MMGA_OPENCL_BUILD_DIR:-"$project/build/opencl/clvk-build"}
stage_dir=${MMGA_OPENCL_STAGE:-"$project/build/opencl/stage"}
vulkan_headers_source=${MMGA_VULKAN_HEADERS_SOURCE_DIR:-"$project/build/opencl/sources/vulkan-headers"}
toolchain=${MMGA_OPENCL_CMAKE_TOOLCHAIN_FILE:-}
sysroot=${MMGA_OPENCL_SYSROOT:-}
native_tools=${MMGA_OPENCL_NATIVE_TOOL_DIR:-}
libclc=${MMGA_OPENCL_LIBCLC_DIR:-}
jobs=${JOBS:-4}

fail() { printf 'build-clvk: %s\n' "$*" >&2; exit 1; }
[[ $jobs =~ ^[1-9][0-9]*$ ]] || fail "JOBS must be a positive integer"
[[ -f $source_dir/CMakeLists.txt ]] || fail "missing pinned clvk source tree: $source_dir"
command -v cmake >/dev/null || fail "cmake is required"
command -v ninja >/dev/null || fail "ninja is required"
command -v python3 >/dev/null || fail "python3 is required"
[[ -r $vulkan_headers_source/include/vulkan/vulkan.h ]] || fail "run opencl/scripts/prepare-vulkan-headers.sh first"
grep -q "VkPhysicalDeviceShaderFmaFeaturesKHR" "$vulkan_headers_source/include/vulkan/vulkan_core.h" || fail "pinned Vulkan-Headers lacks VK_KHR_shader_fma declarations"

compiler=c++
target_includes=/usr/include
cross_args=()
if [[ -n $toolchain ]]; then
    [[ -r $toolchain && -n $sysroot && -n $native_tools && -n $libclc ]] ||
        fail "cross-build requires a toolchain, Debian ARM64 sysroot, host TableGen directory and libclc directory"
    compiler=${MMGA_OPENCL_TARGET_CLANGXX:?set MMGA_OPENCL_TARGET_CLANGXX}
    target_includes=$sysroot/usr/include
    for tool in llvm-min-tblgen llvm-tblgen clang-tblgen; do
        [[ -x $native_tools/$tool ]] || fail "missing native tool: $native_tools/$tool"
    done
    # libclc bitcode is architecture-independent. Supplying it avoids running
    # a target Clang program or building an unneeded LLVM backend.
    for target in spirv32-unknown-vulkan spirv64-unknown-vulkan; do
        [[ -r $libclc/$target/libclc.bc ]] || fail "missing $target libclc bitcode"
        sha256sum "$libclc/$target/libclc.bc"
    done
    cross_args=(
        "-DCMAKE_TOOLCHAIN_FILE=$toolchain"
        "-DLLVM_NATIVE_TOOL_DIR=$native_tools"
        "-DCLSPV_EXTERNAL_LIBCLC_DIR=$libclc"
        -DLLVM_TARGETS_TO_BUILD=
    )
elif [[ -n $sysroot || -n $native_tools || -n $libclc ]]; then
    fail "cross-build inputs require MMGA_OPENCL_CMAKE_TOOLCHAIN_FILE"
fi
command -v "$compiler" >/dev/null || fail "C++ compiler not found: $compiler"
[[ -r $target_includes/CL/cl.h ]] || fail "OpenCL development headers missing from $target_includes"

# Refuse moving branches or partially populated submodules. Every build input
# is compared against the checked-in lock before CMake sees it.
python3 - "$project/opencl/sources.lock" "$source_dir" "$vulkan_headers_source" <<'PY'
import json
import subprocess
import sys
from pathlib import Path

lock_path, source = Path(sys.argv[1]), Path(sys.argv[2])
lock = json.loads(lock_path.read_text())
checks = [("clvk", source, lock["runtime"]["commit"])]
submodule_paths = {
    "OpenCL-Headers": "external/OpenCL-Headers",
    "SPIRV-Headers": "external/SPIRV-Headers",
    "SPIRV-LLVM-Translator": "external/SPIRV-LLVM-Translator",
    "SPIRV-Tools": "external/SPIRV-Tools",
    "clspv": "external/clspv",
}
for name, relative_path in submodule_paths.items():
    checks.append((name, source / relative_path, lock["clvkSubmodules"][name]["commit"]))
checks.append((
    "Vulkan-Headers",
    Path(sys.argv[3]),
    lock["buildDependencies"]["vulkanHeaders"]["commit"],
))
checks.append((
    "llvmProject",
    source / "external/clspv/third_party/llvm",
    lock["clspvBuildDependencies"]["llvmProject"]["commit"],
))
for name, path, expected in checks:
    if not (path / ".git").exists() and not (path / ".git").is_file():
        raise SystemExit(f"missing Git metadata for {name}: {path}")
    actual = subprocess.check_output(
        ["git", "-c", f"safe.directory={path}", "-C", str(path), "rev-parse", "HEAD"],
        text=True,
    ).strip()
    if actual != expected:
        raise SystemExit(f"{name} revision mismatch: expected {expected}, got {actual}")
    print(f"SOURCE {name} {actual}")
PY

mkdir -p "$build_dir" "$stage_dir"
printf 'clvk_source=%s\nbuild_dir=%s\nstage_dir=%s\njobs=%s\n' \
    "$source_dir" "$build_dir" "$stage_dir" "$jobs"
printf 'compiler='; "$compiler" --version | sed -n '1p'
printf 'available_space='; df -h "$project" | awk 'NR == 2 {print $4 " free"}'

cmake -U LIBCLC_DIR_TARGETS_TO_BUILD -S "$source_dir" -B "$build_dir" -G Ninja \
    -DVulkan_INCLUDE_DIR="$vulkan_headers_source/include" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$stage_dir" \
    -DCLVK_BUILD_TESTS=OFF \
    -DCLVK_BUILD_SPIRV_TOOLS=ON \
    -DCLVK_CLSPV_ONLINE_COMPILER=ON \
    -DCLVK_ENABLE_SPIRV_IL=ON \
    -DCLVK_ENABLE_ASSERTIONS=OFF \
    -DCLSPV_BUILD_TESTS=OFF \
    -DCLSPV_BUILD_SPIRV_DIS=OFF \
    -DLLVM_BUILD_TESTS=OFF \
    -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DLLVM_INCLUDE_BENCHMARKS=OFF \
    -DLLVM_INCLUDE_DOCS=OFF \
    "${cross_args[@]}"

cmake --build "$build_dir" --target OpenCL --parallel "$jobs"
cmake --install "$build_dir"

[[ -r $stage_dir/libOpenCL.so.1 ]] || fail "clvk library was not installed under $stage_dir"
printf '\nBuilt OpenCL ICD library:\n'
ls -l "$stage_dir"/libOpenCL.so*
printf 'Build complete. No OpenCL device was opened by this script.\n'
