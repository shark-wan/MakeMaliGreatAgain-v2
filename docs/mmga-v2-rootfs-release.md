# MMGA v2 Ubuntu 26.04 ARM64 rootfs delivery

Run the [Ubuntu rootfs builder](../scripts/build-v2-ubuntu-rootfs.sh) in
`--release` mode for the release archive. It produces
`mmga-ubuntu2604-kde-arm64.tar.gz` and `SHA256SUMS` in its output directory.
The release image installs Google Chrome from the configured APT repository
after its first online boot. The `--release-local` image is for local
validation with Chrome already installed.

## Prepare OPD2407

Use the qualified OPD2407 firmware with Droidspaces 7.2.0 and Anland 5.24.
Download `mmga-opd2407-kernelsu-v2.0.0.zip` and `SHA256SUMS` from the
[v2.0.0 Release](https://github.com/shark-wan/MakeMaliGreatAgain-v2/releases/tag/v2.0.0)
or build it locally. Verify the archive against the corresponding checksum manifest.
For an existing installation, use KernelSU Manager to remove any
previous MMGA modules. Install the one v2 ZIP and reboot to activate it.
It registers as `mmga_v2` and runs the Android capability probe, OPD2407
Kbase adapter, Anland JNI overlay and MediaCodec service. Keep the original
Anland 5.24 APK installed. The ZIP verifies its hash and applies the qualified
JNI through a read-only mount.
[Integrated module build](../android/mmga-v2/README.md) ·
[OPD2407 device profile](mmga-v2-driver-selection.md)

The integrated module's MediaCodec service targets a Droidspaces container named `mmga-v2`.
Prepare the Android `Download/MMGA` directory before creating the container.
On a host with root ADB at `127.0.0.1:5555`, the helper uses that endpoint by
default. Pass `--serial` for a USB-attached host.
[Android storage setup](mmga-v2-android-storage.md)

## Verify the build outputs

Follow the [source build instructions](v2-source-build.md) to generate the
rootfs and, if needed, the integrated KernelSU ZIP. Run each checksum command
in the output directory for its respective build. The downloaded ZIP is
listed in the Release's shared `SHA256SUMS` manifest.

```bash
set -euo pipefail
(cd "$rootfs_output" && sha256sum --check --strict SHA256SUMS)
(cd "$kernelsu_output" && sha256sum --check --strict mmga-opd2407-kernelsu-v2.0.0.zip.sha256)
```

## Import the verified archive

In Droidspaces, create a container named `mmga-v2` and select the verified `.tar.gz` from
Android storage. The archive begins with `container.config` so the app can
prefill the v2 settings. Review host networking, IPv6 enabled, DNS `8.8.8.8`,
Android storage, hardware access, Anland, full privileges, and boot autostart
in the import wizard. Select a 16 GiB or larger sparse ext4 image in the storage
step. Current builds prefill 16 GiB. For the `v2.0.0` archive, enter the size
manually because Droidspaces 7.2.0 offers 8 GiB when the preset omits it. A sparse
image uses host storage as its ext4 blocks are written. The default desktop
account is `MMGA` with password `123`. Change it with `passwd` after the initial
sign-in. On the first online boot, wait for
`systemctl status mmga-install-chrome.service` to report
`active (exited)`, then use the
[v2 acceptance script](../scripts/test-mmga-v2.sh) against the new container.
If Android restarts during Chrome unpack, the service checks the dpkg state on
its next start. It recovers an interrupted Chrome ARM64 install from the
signed Google APT repository. If another package has unfinished dpkg changes,
the service reports the package in `journalctl -b -u mmga-install-chrome.service`.
[Import preset](../rootfs/ubuntu2604/container.config) ·
[Droidspaces 7.2.0 import defaults](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/util/RootfsConfig.kt#L52-L59) ·
[Sparse image creation](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/util/SparseImageInstaller.kt#L39-L59)

The acceptance report includes the guest filesystem's free bytes. If an existing
image fails during startup with `ENOSPC`, preserve its image and configuration
once Droidspaces has stopped the container and released the loop mount. On a
Linux host, use `e2fsck -f` to check an offline copy, extend the copy with
`truncate -s 16G`, expand ext4 in the copy with `resize2fs`, and verify it with
`e2fsck -fn` before any deployment. This sequence applies to an original image
smaller than 16 GiB. Keep the original for rollback and first validate the
expanded copy under a separate Droidspaces container name.
[Capacity measurements and recovery rehearsal](../evidence/kubuntu-v2-rootfs-capacity-20261202/README.md)

## Measure the installed desktop

Keep Anland 5.24 in the foreground and use the running `mmga-v2` session.
Run the presentation trace and concurrent display workload in separate
windows of time. Use `--serial` with each script when the device is on USB.
The presentation trace records the active Android refresh mode, SurfaceFlinger
ring timestamps, matching Perfetto frame stages and kernel fault evidence.
The concurrent workload verifies real buffer commits from the Zink and Vulkan
Wayland clients and records their overlap in seconds. It also saves Android
screenshots before, during and after the workload. With the stock Plasma
wallpaper visible, the host's FFmpeg and Python reject an almost-black central
desktop such as the failed OPD2407 candidate. Check the images directly if a
different wallpaper or window arrangement is used.

The Ubuntu image sets the system PowerDevil default `TurnOffDisplayWhenIdle=false`
for the AC, Battery and LowBattery profiles. Android controls power for the
physical screen. The KScreen effect stays available and user-level KDE power
settings can override the default. For an existing MMGA user, verify the
resolved values with `kreadconfig6 --file powerdevilrc --group AC --group Display
--key TurnOffDisplayWhenIdle --default true` and repeat for the other profiles.
[PowerDevil and Anland DPMS evidence](opd2407-kwin-dpms-diagnosis.md)

```bash
scripts/capture-mmga-v2-anland-pacing.sh mmga-v2 "$trace_processor" build/mmga-v2-pacing
scripts/run-mmga-v2-display-soak.sh mmga-v2 610 build/mmga-v2-display-soak
```

[Vulkan A/B methodology](../perf/vulkan-ab.md) ·
[Media and browser acceptance](../codec/v2-media-qualification.md)

## Compare desktop buffer transport on OPD2407

Run this separately from the client-only soak. Finish desktop work before
switching arms because each switch restarts the running Plasma service.
The helper saves the current `/etc/mmga/desktop.env` and appends the selected
PanVK WSI value. Open Dolphin and Google Chrome from the Plasma application
menu after each restart. Keep both open for the process environment check.
The verifier also renders, reads back and swaps two GLX frames through the
session's authenticated Xwayland display.

```bash
scripts/mmga-v2-desktop-buffer-ab.sh mmga-v2 apply-shm
# Launch Dolphin and Chrome from Plasma.
scripts/mmga-v2-desktop-buffer-ab.sh mmga-v2 verify-shm
scripts/run-mmga-v2-display-soak.sh --wayland-buffer shm mmga-v2 610 build/desktop-shm
scripts/mmga-v2-desktop-buffer-ab.sh mmga-v2 apply-dmabuf
# Launch Dolphin and Chrome from Plasma again.
scripts/mmga-v2-desktop-buffer-ab.sh mmga-v2 verify-dmabuf
scripts/run-mmga-v2-display-soak.sh --wayland-buffer dmabuf mmga-v2 610 build/desktop-dmabuf
scripts/mmga-v2-desktop-buffer-ab.sh mmga-v2 restore
```

Pass `--serial` before the container name to choose a USB device. `restore`
reinstates the saved desktop environment or removes the temporary file if
none existed, then restarts Plasma. If the configuration has been edited
during the test, compare it with the saved copy in
`/etc/mmga/.desktop-buffer-ab/` before restoring it.

Process environment and GLX readback establish session inheritance and an
operational Xwayland renderer. The soak inspects the actual buffer transport
of its own Wayland clients. Browser transport and decoding are measured in
the browser acceptance tests.

The OPD2407 DMA-BUF candidate sets the session's default only when the active
`mmga_mali_pidns` module has the qualified release build note. Setting
`PANVK_KBASE_DRI3=0` in `/etc/mmga/desktop.env` and restarting
`mmga-droidspaces-desktop.service` selects SHM for the session. The default
soak and pacing commands read this setting from the active desktop KWin
process. Their reports record both the requested and resolved modes.

With Dolphin and Chrome open from Plasma, run the release-default check before
applying a temporary override.

```bash
scripts/mmga-v2-desktop-buffer-ab.sh mmga-v2 verify-default
```

The check reads the active adapter, verifies `PANVK_KBASE_DRI3=1` in KWin,
Plasma, Xwayland and Dolphin, and runs the GLX pixel readback. It also records
Chrome browser and GPU process inheritance when those processes are visible.

The Droidspaces Plasma session uses a private D-Bus daemon. The rootfs puts a
local OBEX activation entry ahead of Ubuntu's entry so BlueDevil can use OBEX
without the PBAP and IrMC server plugins that require Evolution's address-book
registry. OPP and FTP retain their normal plugins and Kubuntu's Bluetooth
packages stay installed.
