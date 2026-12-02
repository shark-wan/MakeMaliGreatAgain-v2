# Kubuntu to Debian 13 ARM64 clvk build (2026-11-28)

The OpenCL package in the tested rootfs used the completed Debian native
build. On Kubuntu the pinned LLVM sources built x86-64 TableGen tools and
the ARM64 Release build completed 2,799 actions on 2026-11-28. Its new
DSO passed the Debian loader's dependency check without running GPU work:

- ELF64, AArch64, shared object; 117,455,752 bytes with no RPATH/RUNPATH.
- SHA-256 `afdea2e2571e10cffdebfd98c2183986b8efa832b6dd52894bb491be523f1a03`.
- Debian's `ld-linux-aarch64.so.1 --list` in the verified rootfs resolved
  the Vulkan loader and every dependency. The installed vendor package
  remained unchanged.

The resulting DSO has not run a Mali kernel because a separate graphics
test left GPU fault markers. Do not replace the tested package until
this cross-built DSO passes the device smoke.

## Build host and inputs

- Kubuntu x86-64: Clang 17.0.6, CMake 4.2.3 and Ninja 1.13.2 were used.
  The CMake and Ninja packages and CMake's shared dependencies can be
  extracted into a user-owned prefix without changing installed packages.
- Use a Debian 13 ARM64 sysroot with development headers and libraries
  for libc, GCC/libstdc++, OpenCL, Vulkan loader, zlib, zstd and xz. Copy
  `/usr/include`, `/usr/lib/aarch64-linux-gnu`, `/usr/lib/gcc/aarch64-linux-gnu`
  and the ARM64 loader link from a trusted build environment, preserving
  relative symlinks and the merged `/lib -> usr/lib` layout. Host
  Ubuntu libraries are not inputs to the target link.
- Use the clvk, clspv, LLVM and Vulkan-Headers commits in
  [the source lock](../opencl/sources.lock). A small C++ link probe using
  the Debian ARM64 sysroot ran successfully on the real device before
  starting the full cross build.
- Use the two SPIR-V libclc bitcode files from the same pinned LLVM
  source. The previous completed build produced these in
  `external/clspv/third_party/llvm/lib/clang/24/lib` under its build
  directory:

  | Path relative to `MMGA_OPENCL_LIBCLC_DIR` | SHA-256 |
  |---|---|
  | `spirv32-unknown-vulkan/libclc.bc` | `4893ad95680c42db8b9a09df4117f2186a136125543e7514472947eaf0edf1f3` |
  | `spirv64-unknown-vulkan/libclc.bc` | `31b82c9c4b6ec6e98b8174a3b25418166209f7ea9829e8e133976dcd6f516d76` |

## Reproduce on Kubuntu

Run from a checked-out project root. Paths passed below must be absolute.
The prefix, sysroot and source checkouts are independent from the running
Droidspaces installation.

```bash
export MMGA_OPENCL_SOURCE_DIR=/absolute/path/to/clvk
export MMGA_VULKAN_HEADERS_SOURCE_DIR=/absolute/path/to/vulkan-headers
export MMGA_OPENCL_SYSROOT=/absolute/path/to/debian13-arm64-sysroot
export MMGA_OPENCL_LIBCLC_DIR=/absolute/path/to/libclc
export MMGA_OPENCL_NATIVE_BUILD_DIR="$PWD/build/opencl/kubuntu-native"

MMGA_OPENCL_HOST_CC=/usr/bin/clang-17 MMGA_OPENCL_HOST_CXX=/usr/bin/clang++-17 JOBS=5 \
    opencl/scripts/build-clvk-native-tools.sh

MMGA_OPENCL_NATIVE_TOOL_DIR="$MMGA_OPENCL_NATIVE_BUILD_DIR/bin" \
MMGA_OPENCL_TARGET_CLANG=/usr/bin/clang-17 MMGA_OPENCL_TARGET_CLANGXX=/usr/bin/clang++-17 \
MMGA_OPENCL_CMAKE_TOOLCHAIN_FILE="$PWD/opencl/toolchains/kubuntu-aarch64-debian13.cmake" \
MMGA_OPENCL_BUILD_DIR="$PWD/build/opencl/kubuntu-arm64" \
MMGA_OPENCL_STAGE="$PWD/build/opencl/kubuntu-arm64-stage" JOBS=6 \
    opencl/scripts/build-clvk.sh
```

Both compiler invocations themselves run on Kubuntu. TableGen runs as
x86-64. The shared library uses the ARM64 target with Debian's C++
headers, startup objects and loader, and embeds the SPIR-V bitcode as
input to clspv. With external libclc, leave `LLVM_TARGETS_TO_BUILD` empty;
this graph does not need an LLVM machine-code backend to generate
clspv's Vulkan SPIR-V. Do not set `LLVM_PARALLEL_LINK_JOBS` for this
nested CMake build: both projects declare the same Ninja pool name.

Inspect the result with `readelf -h -d -V`, check its dependencies in the
Debian rootfs and package it under a new artifact directory before the
bounded host-PID GPU test. Do not reuse the prior package hash or claim
that a successful cross link validates the GPU.
