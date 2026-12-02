# MMGA v2 Android capability and driver selection

The KernelSU capability module records the Android GPU product and architecture,
Kbase submission API and reported UAPI version, and system page size. Its ARM64
helper opens a numbered Mali character device and uses the same version
handshake as the pinned Mesa Kbase backend. It closes the file without creating
a GPU context. Android root can run the probe at first install and after boot.
The same probe can run over ADB without installing the module.

The Mesa catalog maps an observed GPU product, architecture, CSF or JM UAPI, and
page size to a specific Ubuntu 26.04 ARM64 runtime. The host builder verifies the
Mesa package control metadata and build inputs and records the hashes of the
`.deb` and ICD. The exact Kbase module and kernel BTF fingerprint in
`profiles.tsv` remain the criteria for a device-specific Android adapter such as
the PID namespace shim. Devices with the same graphics ABI can share a guest
candidate while carrying different Android adapters.

On the build host with `aarch64-linux-gnu-gcc`, package the probe and its optional
catalog together. The standard module also supports probing without a catalog.

```sh
scripts/build-mmga-v2-capabilities.sh build/v2-capabilities/release /path/to/mmga-mesa-wayland_VERSION_arm64.deb
scripts/test-mmga-v2.sh --mesa-deb /path/to/mmga-mesa-wayland_VERSION_arm64.deb --host-only build/host-report
scripts/test-mmga-v2.sh --mesa-deb /path/to/mmga-mesa-wayland_VERSION_arm64.deb mmga-v2 build/guest-report
```

ADB defaults to `127.0.0.1:5555`. Pass `--serial` for USB. A single supported
match reports `guest-validation-required` and the package identity. A mismatch,
ambiguous catalog, unavailable handshake, or missing catalog still yields an
Android report. KernelSU writes `capabilities.tsv` under its module directory.
The optional package argument in the end-to-end test checks the installed
version and the active ICD hash before the existing unprivileged PanVK, Zink,
OpenCL and MediaCodec tests run. The report retains the separate Anland and
MediaCodec observations.

New targets can share the Mesa package when the build supports their
architecture. Add a `driver-targets.tsv` entry after direct enumeration and
compute readback against the identified Mesa commit. Validate the Ubuntu
desktop with the active ICD hash, Wayland Zink rendering, OpenCL write/readback,
and MediaCodec encode/decode. KernelSU capabilities discovery does not install
a driver, or change the device node, Anland and MediaCodec services.

The OPD2407 test on 2026-12-01 identified Mali-G615 `0xB8A3` (architecture
11), Kbase CSF `1.21` and 4,096-byte pages. The ADB report
selected the Ubuntu 26.04 Mesa 27 package as a guest candidate. Changing the
recorded UAPI rejected the candidate, changing the model rejected the
device-specific Android adapter, and multiple Mali nodes left the handshake
unqualified. Two identical module builds produced SHA-256
`64ffeb79b0995ad736c341274810d12fa9fa5a48c932a5612436b048a2fdf2f3`.

## OPD2407 Kbase PID namespace adapter

The standalone KernelSU module packages the verified v1 `mmga_mali_pidns.ko`
and the OPD2407 profile from `android/mmga-capabilities/profiles.tsv`. Build it
on the host using the kernel module from the v1 delivery manifest.

```sh
scripts/build-mmga-v2-kbase-opd2407.sh /path/to/mmga_mali_pidns.ko build/v2-kbase-opd2407/release
```

The installer checks the packaged payload, Android model and platform, kernel
release and BTF, vendor module digest, and the loaded Mali driver's `srcversion`
and build note. At boot the service repeats verification and loads the adapter
with `activate=1` when needed. It verifies `active=Y` and the adapter build note
before reporting success. While the combined v1 module is enabled, that module
owns loading and the standalone service can reuse its active adapter.

Two builds of v0.1.0 from the same kernel module produced ZIP SHA-256
`6391e2519bc9ed6d41e6fdf7fd233d5d73e3264c023ca4f80b5966f1ef7d5a34`.
On 2026-12-01, the packaged service passed `--check-host` over root USB ADB
from an Android temporary directory and reused the active adapter. The
device output
records both results. The first independent boot
also confirms that the adapter loaded and became active after installation
through KernelSU and disabling the combined module.

## Porting to another Mali device

The pinned Mesa source builds the following PanVK Kbase architectures.
The Kraid stage selector enables the Rust compiler from v9 when built
with `-Dpanfrost-rust=true`. Product matching also checks the numeric GPU
variant and, for some variants, the core count and GPU feature bits.

| PanVK architecture | Kbase API | Models listed in the pinned source | MMGA hardware validation |
| --- | --- | --- | --- |
| v6–v7 | JM, experimental | G71, G72, G51, G31, G76, G52 | Pending. Mesa uses the Bifrost compiler. |
| v9 | JM | G77, G57, G68, G78, G78AE | Pending |
| v10 | CSF | G710, G610, G310 | Pending |
| v11 | CSF | G615, G715, Immortalis-G715 | OnePlus Pad OPD2407, Mali-G615 `0xB8A3`, CSF `1.21`, 4 KiB pages. Other G615 devices and G715 pending. |
| v12 | CSF | G720, Immortalis-G720 | Pending |
| v13 | CSF | G725, Immortalis-G925 | Pending |
| v14 | CSF | G1-Ultra, G1-Premium, G1-Pro | Pending |

[Product and variant table](https://github.com/lfdevs/mesa-for-android-container/blob/9bf1c21d848cc6995240682977302735878c900c/src/panfrost/model/pan_model.c) ·
[Kbase device gate](https://github.com/lfdevs/mesa-for-android-container/blob/9bf1c21d848cc6995240682977302735878c900c/src/panfrost/vulkan/panvk_physical_device.c#L1464-L1482) ·
[Kraid selector](https://github.com/lfdevs/mesa-for-android-container/blob/9bf1c21d848cc6995240682977302735878c900c/src/panfrost/compiler/pan_compiler.c#L45-L82)

For a new device, use the standalone probe or ADB to collect the hardware
fingerprints. Run the pinned guest package as an ordinary container user and
qualify the exact GPU product, architecture, UAPI and page size before adding
it to the driver catalog. Compare Android stock with direct PanVK on the same
boot. Then run the same ICD in Droidspaces and verify Wayland DMA-BUF import
and presentation, OpenCL readback and MediaCodec separately.

When the stock kernel already accepts Mali submissions across the relevant
namespaces, the guest package can use the stock node. A required Kbase shim
has a separate build and exact vendor module and kernel BTF fingerprints.
Anland JNI overlays carry APK and native library hashes. A new device can
reuse the MediaCodec binary when its NDK interfaces and service route match.
Its decoder, encoder and audio coverage come from that device's own tests.

Kubuntu or CI builds the ARM64 Mesa and guest packages and cross-compiles any
required Android adapter. A board-specific kernel artifact also requires its
kernel build inputs. The first-install probe reads the device report and
selects compatible prebuilt artifacts. The Ubuntu rootfs supplies the guest
libraries, the Anland Wayland session and the guest-side media socket.
[`mmga_v2` assembly](../android/mmga-v2/README.md) ·
[Ubuntu release recipe](mmga-v2-rootfs-release.md)
