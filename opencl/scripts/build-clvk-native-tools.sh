#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
source_dir=$(printenv MMGA_OPENCL_SOURCE_DIR 2>/dev/null || true)
build_dir=$(printenv MMGA_OPENCL_NATIVE_BUILD_DIR 2>/dev/null || true)
jobs=$(printenv JOBS 2>/dev/null || true)
host_cc=$(printenv MMGA_OPENCL_HOST_CC 2>/dev/null || true)
host_cxx=$(printenv MMGA_OPENCL_HOST_CXX 2>/dev/null || true)

[[ -n $source_dir ]] || source_dir="$project/build/opencl/sources/clvk"
[[ -n $build_dir ]] || build_dir="$project/build/opencl/clvk-native-tools"
[[ -n $jobs ]] || jobs=4
[[ -n $host_cc ]] || host_cc=clang
[[ -n $host_cxx ]] || host_cxx=clang++

llvm_source="$source_dir/external/clspv/third_party/llvm"
fail() { printf 'build-clvk-native-tools: %s\n' "$*" >&2; exit 1; }
[[ $jobs =~ ^[1-9][0-9]*$ ]] || fail "JOBS must be a positive integer"
[[ -f $llvm_source/llvm/CMakeLists.txt ]] || fail "missing pinned LLVM source: $llvm_source"
command -v cmake >/dev/null || fail "cmake is required"
command -v ninja >/dev/null || fail "ninja is required"
command -v "$host_cc" >/dev/null || fail "host C compiler is not executable: $host_cc"
command -v "$host_cxx" >/dev/null || fail "host C++ compiler is not executable: $host_cxx"
command -v python3 >/dev/null || fail "python3 is required"

# The generators must be native host binaries built from the pinned LLVM
# revision; do not substitute AArch64 binaries or an unrelated system version.
python3 - "$project/opencl/sources.lock" "$llvm_source" <<'PY'
import json
import subprocess
import sys
from pathlib import Path

lock_path, source = Path(sys.argv[1]), Path(sys.argv[2])
expected = json.loads(lock_path.read_text())["clspvBuildDependencies"]["llvmProject"]["commit"]
actual = subprocess.check_output(
    ["git", "-c", f"safe.directory={source}", "-C", str(source), "rev-parse", "HEAD"],
    text=True,
).strip()
if actual != expected:
    raise SystemExit(f"LLVM revision mismatch: expected {expected}, got {actual}")
print(f"SOURCE llvmProject {actual}")
PY

mkdir -p "$build_dir"
printf 'llvm_source=%s\nnative_build_dir=%s\njobs=%s\n' "$llvm_source" "$build_dir" "$jobs"
printf 'host_compiler='; "$host_cxx" --version | head -n 1

cmake -S "$llvm_source/llvm" -B "$build_dir" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER="$host_cc" \
    -DCMAKE_CXX_COMPILER="$host_cxx" \
    -DLLVM_ENABLE_PROJECTS=clang \
    -DLLVM_TARGETS_TO_BUILD=Native \
    -DLLVM_BUILD_TOOLS=ON \
    -DCLANG_BUILD_TOOLS=ON \
    -DCLANG_ENABLE_CIR=OFF \
    -DLLVM_BUILD_TESTS=OFF \
    -DLLVM_INCLUDE_TESTS=OFF \
    -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DLLVM_INCLUDE_BENCHMARKS=OFF \
    -DLLVM_INCLUDE_DOCS=OFF \
    -DLLVM_TEMPORARILY_ALLOW_OLD_TOOLCHAIN=ON

cmake --build "$build_dir" --target llvm-min-tblgen llvm-tblgen clang-tblgen --parallel "$jobs"
for tool in llvm-min-tblgen llvm-tblgen clang-tblgen; do
    [[ -x $build_dir/bin/$tool ]] || fail "native $tool was not built"
done
printf 'Native TableGen tools ready in %s/bin\n' "$build_dir"
