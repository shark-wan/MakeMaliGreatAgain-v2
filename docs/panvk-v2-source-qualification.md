# v2.0 Mesa 27 Kbase source qualification

The v2.0 candidate pins [lfdevs/mesa-for-android-container](https://github.com/lfdevs/mesa-for-android-container/tree/9bf1c21d848cc6995240682977302735878c900c)
commit `9bf1c21d848cc6995240682977302735878c900c` from `dev/mali-main` on
November 29, 2026. Its version file reports `27.0.0-devel`. The tree exposes
`panfrost-kmds=kbase`, includes Linux WSI code, and compiles Kraid with
`-Dpanfrost-rust=true`.

| Source checked on December 1, 2026 | Qualification |
| --- | --- |
| [Mesa upstream main](https://gitlab.freedesktop.org/mesa/mesa/-/tree/4921899f2b471a85cfbb5b9939a7cae6140ad5d9), `4921899` | Mesa 27 and Kraid. Its PanVK Linux kernel backends use DRM Panfrost/Panthor. |
| [zenithblue-oss/panvk-kbase-android](https://github.com/zenithblue-oss/panvk-kbase-android/tree/cf70e02b918e1864cbcd746a7fefa57b96c673ce), `cf70e02` | The v1.0 G615 patch source pins Mesa `26.3.0-devel`. |
| [yo-www/panvk](https://github.com/yo-www/panvk/tree/efbb4f4697dee645582909aa6fed4802763cb91e), `efbb4f4` | Mesa `26.3.0-devel`, with Kbase and Rust configurable. Also pinned by Tessera's mirror. |
| [funnymdzz/mesa](https://github.com/funnymdzz/mesa/tree/6598829019c0746aa8e473b4ae1c980cbfa6ea4b), `6598829` | Default source reports Mesa `26.3.0-devel`. Published Ubuntu 26.04 ARM64 asset from [kbase-v0.1.2](https://github.com/funnymdzz/mesa/releases/tag/kbase-v0.1.2) reports Mesa `26.2.0-devel`. |
| [JimVulkan/mali-panvk](https://github.com/JimVulkan/mali-panvk/tree/58f2c55854bd48b18df756edb11f187af9cd2fde), `58f2c55` | Mesa 27 with Kbase. Documented testing targets Android and its gralloc path. Kraid build defaults to disabled on this revision. |

## Linux build

Run `scripts/build-panvk-v2.sh --prepare-only build/v2-mesa/source-check` to
fetch the exact revision and apply the project's sync-file lifetime, split CQS
wait, and Wayland Kopper patches. The C11 build also needs a statement after
the Kbase CSF wait label. The 64-bit CSF provoking-vertex helper fix is
already present. The newer command pool has its own six-pool auto-trim and
cache implementation. It needs build and workload coverage before deciding
which v1.0 behavior to carry forward.

On the x86-64 build host, pass an ARM64 glibc Meson cross file for an Ubuntu
26.04 sysroot with Wayland, DRM, X11/XCB, GLVND, zlib, and Zstandard development
files. Use native build tools for the generators, including Meson >= 1.7,
Ninja, Rust >= 1.85 with the `aarch64-unknown-linux-gnu` target, bindgen >=
0.71.1 subject to the known-bad versions in Mesa's `meson.build`, Mako,
Flex/Bison, and glslang. Match the bindgen libclang and Clang resource
headers. Build the three shader generators on the x86-64 host with LLVM,
the matching LLVM/SPIR-V translator, and SPIRV-Tools headers and libraries.
Mesa's source-locked wrap hashes verify third-party crates.

```sh
source=build/v2-mesa/source-check/source
tools=build/v2-mesa/native-tools
meson setup "$tools" "$source" --prefix=/usr --buildtype=release \
    -Dplatforms= -Dgallium-drivers= -Dvulkan-drivers=panfrost \
    -Dpanfrost-kmds=kbase -Dpanfrost-rust=true -Dopengl=false \
    -Degl=disabled -Dglx=disabled -Dgles1=disabled -Dgles2=disabled \
    -Dgbm=disabled -Dglvnd=disabled -Dgallium-va=disabled -Dvideo-codecs= \
    -Dllvm=enabled -Dmesa-clc=enabled -Dprecomp-compiler=enabled \
    -Dinstall-mesa-clc=true -Dinstall-precomp-compiler=true
ninja -C "$tools" src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 \
    src/panfrost/clc/panfrost_compile
mkdir -p build/v2-mesa/shader-tools
ln -s "$(realpath "$tools/src/compiler/clc/mesa_clc")" build/v2-mesa/shader-tools/
ln -s "$(realpath "$tools/src/compiler/spirv/vtn_bindgen2")" build/v2-mesa/shader-tools/
ln -s "$(realpath "$tools/src/panfrost/clc/panfrost_compile")" build/v2-mesa/shader-tools/
scripts/build-panvk-v2.sh --cross-file /path/to/ubuntu2604-arm64.ini \
    --shader-tools build/v2-mesa/shader-tools --source "$source" build/v2-mesa/build
scripts/package-panvk-v2.sh build/v2-mesa/build build/v2-mesa/package
```

The build stages the Vulkan ICD, EGL/GLX, GBM and Zink below
`/opt/mmga/mesa-27`. It validates the ARM64 ICD and checks that the linked
library contains `kraid_compile_nir`. The build directory records the commit,
patch hashes, Meson arguments, tool versions, generator hashes, and staged
file hashes. The ARM64 cross build uses the x86-64 shader generators and
disables the target LLVM dependency. A native ARM64 build can build its
shader generators with LLVM. The separate `mmga-vaapi` package owns the
MediaCodec bridge, and `mmga-clvk` uses the selected Vulkan ICD.

The December 1, 2026 cross build used Meson 1.10.1 and Ninja 1.13.2. The
first build stopped at the Kbase CSF wait label under C11. The source
patch adds a null statement after the label and preserves its jump target.
The patched build completed and `readelf` reported an ELF64 AArch64 ICD
with a defined `kraid_compile_nir` symbol. The Ubuntu ARM64 runtime
package is `mmga-mesa-wayland_27.0.0~devel+git9bf1c21d848c-1_arm64.deb`.
Its SHA-256 is `c2db4926c125b12d53236bae85c028ebc1d50caf13f778ba0e2f8bc9feb097d1`.
QEMU AArch64 resolved the packaged PanVK, EGL, GLX, GBM, Zink DRI, and GBM
DRI libraries against the Ubuntu 26.04 ARM64 sysroot. The package script
uses `jq` to verify the Vulkan manifest and select the bundled EGL library.

## Release package identity

New builds from the source release preparation use Debian revision `-2` and
include the Mesa license directory from the pinned commit. The `-1` package
and its hashes below describe the v2.0.0 binary used in the device tests.

On December 1, 2026, two invocations of `package-panvk-v2.sh` from the
verified, staged ARM64 build produced byte-identical packages. Both matched
the original package and the input to the Ubuntu release builder, with the
SHA-256 above. This verifies reproducible packaging from the same staged
build. A clean rebuild from source was outside the check.

The packaged `libvulkan_panfrost.so` has SHA-256
`dbe294f1d51df1b6a8e6d115961093f6a1a8957e27d3d8de0bede50e4e2c7ae4`
and ELF build ID `99fe8d60915f3cca88572159759be7297c72252b`. The same ICD
hash appears in the OPD2407 capability report and in the original-driver
graphics and v1/v2 compute comparisons.
Capability report ·
[Graphics identity](../evidence/opd2407-vulkan-ab-v2-20261201/v2-kraid-opd2407-graphics/identity.json) ·
[Compute identity](../evidence/opd2407-vulkan-ab-v2-20261201/v2-v1-v2-stock-opd2407-compute/identity.json)

## Isolated Debian 13 comparison

Place the package's `lib/aarch64-linux-gnu/` files in a private `lib/`
directory under `/tmp`. Include `libdisplay-info.so.3` from the Ubuntu
26.04 ARM64 sysroot and use the v1 Debian rootfs Wayland 1.26 library.
Place a copy of the Vulkan ICD manifest in the private directory and set
its `ICD.library_path` to `./lib/libvulkan_panfrost.so`. Copy the staged
`drirc.d` to the same directory. To select the candidate for one process:

```sh
candidate=/tmp/mmga-panvk27-9bf1c21d848c
VK_DRIVER_FILES="$candidate/panfrost_icd.aarch64.json" \
  LD_LIBRARY_PATH="$candidate/lib:/opt/mmga/wayland-1.26.0/lib" \
  DRIRC_CONFIGDIR="$candidate/drirc.d" vulkaninfo --summary
```

The Debian 13 AArch64 loader resolved all six libraries with these
dependencies. Debian's Vulkan loader accepted the relative manifest and
called physical-device enumeration under QEMU user-mode. The x86 host
has no Mali device, so enumeration reported no GPU.

## Compiler attribution

For Valhall and newer (`pan_arch >= 9`), this revision defaults
`PAN_USE_KRAID` to all supported shader stages. Use fresh processes and
compare explicit `PAN_USE_KRAID=all` and `PAN_USE_KRAID=none` runs using the
same ICD and workload. This isolates the shader compiler from the Kbase
transport. `KRAID_DEBUG=stats` provides compiler evidence in a separate
diagnostic run. Bifrost below architecture 9 can use a Kbase PanVK build while
using the older shader compiler.

The isolated Debian 13 comparison measured the release ICD and the Android
vendor ICD on OPD2407. In the offscreen graphics test, Kraid on/off had a
median GPU timing ratio of 0.990x while PanVK/vendor had a ratio of 2.210x.
This workload exercises the driver without Anland presentation. GPU frequency
and driver scheduling contributions remain unresolved. The same-launcher PID
namespace test also failed to reproduce the earlier direction of the wall-clock
difference between complete launch paths. Validate the installed Ubuntu ICD and
Wayland Zink path separately on the release rootfs.
[Paired experiments and measurement boundaries](../evidence/opd2407-vulkan-ab-v2-20261201/README.md)

## Non-coherent DMA-BUF submit experiment

The Kbase submit path takes `nc_lock` before scanning imports for cache
maintenance. The import path adds only non-coherent CPU-mapped DMA-BUFs
that require submit-time cleanup to this list. The experimental patch
takes an acquire load before trying the mutex. The first qualifying import
adds its BO under the existing mutex and publishes the flag with release
ordering before handing the BO back to the caller. After that first import,
all submits use the original locked path, including submissions after the
last import is freed. Each BO still uses the original remove and cleanup
sequence. This covers GPU submission on both CSF and JM.

Build the experiment with the same cross toolchain and shader generators as
the default runtime.

```sh
scripts/build-panvk-v2.sh --experimental-nc-import-fast-path \
    --native-file build/v2-mesa/host.ini \
    --cross-file build/v2-mesa/ubuntu2604-arm64.ini \
    --shader-tools build/v2-mesa/shader-tools \
    --source build/v2-mesa/arm64-build-d/source build/v2-mesa/nc-import-build
scripts/package-panvk-v2.sh build/v2-mesa/nc-import-build build/v2-mesa/nc-import-package
```

The December 1, 2026 experiment incrementally rebuilt the Vulkan ICD from
the pinned Mesa 27 ARM64 build with the same Meson options and tools. ELF
inspection confirmed AArch64 and the defined `kraid_compile_nir` symbol.
The Debian 13 comparison archive contains the previous comparison
runtime with only `lib/libvulkan_panfrost.so` replaced. Hashes of the
local experiment files are recorded below.

| File | SHA-256 |
| --- | --- |
| `libvulkan_panfrost.so` | `1a2323742020c047556ba81643ff052a46b120fa818a4998e8d5ab312717b20f` |
| `mmga-panvk27-ncfast1-debian13-ab.tar.gz` | `ba7e5df8804aa6f260ca835efc1cc6c7cc0b92d8c9ca5dfcb60e20c1680161c3` |
| `mmga-mesa-wayland_27.0.0~devel+git9bf1c21d848c-1~ncfast1_arm64.deb` | `193b169c1fc1ca50574569f71799e8a433020cc24c683ea42cc8de6b016e8517` |

Use the isolated Debian 13 ICD setup to compare `vkQueueSubmit` time with
the default driver and preserve readback verification. The Ubuntu
experimental package has its own version suffix. The default Mesa build
uses the original Kbase code.
