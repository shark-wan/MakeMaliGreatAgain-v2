# MMGA v2 integrated KernelSU module

On the qualified OPD2407, install `mmga-opd2407-kernelsu-v2.0.0.zip` as the
only MMGA KernelSU module. The installed original Anland 5.24 APK is checked
against the qualified hash, then the service supplies its JNI by read-only bind
mount. The MediaCodec endpoint serves the v2 Ubuntu container named `mmga-v2`.
[Device installation](../../docs/mmga-v2-rootfs-release.md)

Build on Kubuntu with the qualified Kbase kernel module, Anland JNI build
output, Termux:VA Android executable, and the same Ubuntu Mesa `.deb` as the
rootfs. The four component builds run their own checks. The integrated ZIP
places their files under `components/` with a single set of KernelSU hooks.
The optional OPD2407 P010 daemon and its guest-side VA package support
explicit HEVC Main 10 decoding. NV12 remains the default. [MediaCodec release and mode verification](../mmga-media/README.md#opd2407-hevc-main-10-p010)

```bash
scripts/build-mmga-v2-kernelsu.sh VERIFIED_MALI.ko VERIFIED_ANLAND_JNI_DIR \
    VERIFIED_TERMUX_VA MESA_DEB build/v2-integrated-kernelsu/release
```

KernelSU installs `mmga_v2` and writes the root-readable capability report to
`components/capabilities/capabilities.tsv`. The late-start hook loads the
fingerprint-matched Kbase adapter and starts the Anland lifecycle. The
boot-completed hook refreshes the report and starts the MediaCodec lifecycle.
The Anland and MediaCodec logs are in each component's `run/` directory.
[Kbase and Mesa selection](../../docs/mmga-v2-driver-selection.md) ·
[Anland source and inputs](../mmga-anland/README.md) ·
[MediaCodec source and ABI](../mmga-media/README.md)
