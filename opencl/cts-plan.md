# OpenCL CTS feature smoke

The rootfs vector-add proves the Debian ICD and Mali kernel path, not
OpenCL 3.0 conformance. Use the official
[Khronos OpenCL CTS](https://github.com/KhronosGroup/OpenCL-CTS/tree/v2026-03-25-00)
tag `v2026-03-25-00`, commit `4a923c074b2acbc0f2db18c0360de31acb6fdad6`.
Use the OpenCL and SPIR-V headers fixed in [sources.lock](sources.lock).
The [OpenCL C specification](https://registry.khronos.org/OpenCL/specs/3.0-unified/html/OpenCL_C.html)
defines optional features separately from the reported language version.

## Cross-build on Kubuntu

Use the Debian 13 ARM64 sysroot, CMake and cross-compiler environment
from the [clvk build recipe](../docs/opencl-kubuntu-cross-build-20261128.md).
Point `CTS_SOURCE` to the pinned CTS checkout and `CTS_BUILD` to a new
build directory. Use the Debian ICD loader, not the clvk stage, for linking.

```bash
test "$(git -C "$CTS_SOURCE" rev-parse HEAD)" = 4a923c074b2acbc0f2db18c0360de31acb6fdad6
cmake -S "$CTS_SOURCE" -B "$CTS_BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_TOOLCHAIN_FILE="$PWD/opencl/toolchains/kubuntu-aarch64-debian13.cmake" \
  -DCMAKE_SKIP_RPATH=ON \
  -DCL_INCLUDE_DIR="$MMGA_OPENCL_SOURCE_DIR/external/OpenCL-Headers" \
  -DSPIRV_INCLUDE_DIR="$MMGA_OPENCL_SOURCE_DIR/external/SPIRV-Headers" \
  -DCL_LIB_DIR="$MMGA_OPENCL_SYSROOT/usr/lib/aarch64-linux-gnu" \
  -DOPENCL_LIBRARIES=OpenCL
cmake --build "$CTS_BUILD" --parallel 3 --target \
  test_printf test_kernel_image_methods test_atomics test_subgroups
# For every CTS target and the expanded matrix, build the default target.
cmake --build "$CTS_BUILD" --parallel 3
```

Inspect each executable with `readelf -h -d`: expect AArch64,
`NEEDED libOpenCL.so.1`, and no RPATH or RUNPATH.

The 2026-11-28 Kubuntu build passed these checks for all four
executables. The SHA-256 values below identify those specific inputs;
they are not a promise that builds with different local paths are
byte-for-byte identical.

| Executable | SHA-256 |
|---|---|
| `test_printf` | `b02e4cfb0f1d987ea0ab28cc48d1733a569e0b650406cc7d1774964000e444ef` |
| `test_kernel_image_methods` | `f917fae473f9ff862c9284ca4f50879d3fc21e1b884ba99eb60a279f08db56e4` |
| `test_atomics` | `462843544edc9ff972bbad7b2feacaaceb648d26fdf9e0924f7e78dfff3428d0` |
| `test_subgroups` | `b58a7421650cbd0c74b79d7093dceec9187c3e5ec3329ec6d8919be8bdfba296` |

The default build also completed. See the full build evidence
for the host SPIR-V tools, 49 ELF hashes and the QEMU case-list check.

## Stage the expanded matrix

Copy the release executables to a flat directory. Keep the compiler
resources in their own subdirectories of that directory:

~~~bash
mkdir -p "$CTS_BIN_DIR"
while IFS= read -r executable; do
  mapfile -t matches < <(find "$CTS_BUILD/test_conformance" -type f -executable -name "$executable")
  (("${#matches[@]}" == 1)) || exit 1
  install -m 0755 -- "${matches[0]}" "$CTS_BIN_DIR/$executable"
done < <(awk '$1 ~ /^test_/ { print $1 }' opencl/cts-expanded-cases.tsv | sort -u)
for resource in includeTestDirectory/testIncludeFile.h secondIncludeTestDirectory/testIncludeFile.h \
                spirv_bin/write_kernel.spv32 spirv_bin/write_kernel.spv64; do
  install -D -m 0644 -- "$CTS_BUILD/test_conformance/compiler/$resource" "$CTS_BIN_DIR/$resource"
done
~~~

The `unload_compile_unload_link` test reads `write_kernel.spv32` or
`write_kernel.spv64` even if it will not exercise the IL branch. The
other selected compiler case, `opencl_c_versions`, uses inline source;
the two header fixtures keep the pinned compiler resource layout
available but are not used by these two cases.

## Device acceptance bounds

Run the CTS tests individually on the extracted candidate using its
default Debian ICD and host-PID launch path:

```bash
opencl/scripts/run-cts-rootfs.sh "$VERIFY_DIR" "$CTS_BIN_DIR"
# Expanded matrix (14 required, one optional):
opencl/scripts/run-cts-rootfs.sh "$VERIFY_DIR" "$CTS_BIN_DIR" opencl/cts-expanded-cases.tsv
```

`VERIFY_DIR` is a completed verifier output under `build/rootfs-verify`,
and `CTS_BIN_DIR` contains the selected ARM64 programs. Run as root in
the outer Debian container with jq and the existing ADB connection. The launcher
uses a private mount namespace and drops to the packaged desktop user
before invoking each workload. It does not switch the foreground or
replace a running rootfs.

The initial cases are `test_printf int`,
`test_kernel_image_methods 2D`, `test_atomics atomic_add`, and
`test_subgroups work_item_functions_core`. Capture the actual platform,
device, test exit status, stdout, original CTS JSON and kernel window
for each case. A required skip, malformed or missing report, or failure
fails the matrix. An optional skip is reported as a skip, not a pass.
Record advertised capabilities separately; a failure alone does not
prove a feature is unsupported. Check the classifier without a GPU
using `bash opencl/tests/test-cts-result.sh`.
In Debian, with the same verifier and staged binaries, run
`bash opencl/tests/test-cts-guard-debian.sh "$VERIFY_DIR" "$CTS_BIN_DIR"`
to check rejected boot IDs and inject a fault through simulated ADB
without launching a GPU workload.

Run only after the device owner releases the GPU test window. Do not
run after a fault on the same boot, even when the kernel ring has
rotated. The shared preflight rejects the OPD2407 boots quarantined after
the AB24 AFBC fault
and the Firefox RDD run.
New fault markers or watcher loss stop the active workload and later cases.
The runner records the boot ID and tested clvk
and PanVK hashes. The four earlier device passes
used a different PanVK build. After a controlled reboot, the
expanded 15-case run
passed on the exact KDE + VA-API candidate.
These selected cases are feature checks, not a full conformance run.
