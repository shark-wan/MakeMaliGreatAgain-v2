# Anland Rootfs Image Runtime Probe (2026-11-26)

## Result

Droidspaces v7.2.0 mounted and booted the requested Debian 13 ext4 image in a
new, Anland-off container with GPU-only access. The container booted far enough
to run `dpkg-query` and verify the Anland launcher. A normal-container-namespace
PanVK query reached kbase but failed at `KBASE_IOCTL_SET_FLAGS` with
`Cannot allocate memory`; `vulkaninfo` exited 1 without enumerating a GPU.
This is **NOT GPU-present**, Vulkan rendering, or desktop/display validation.

The image was retained at the Android path. Droidspaces mounted it writable
(`volatile_mode=0`); its device-side SHA changed after each boot. The original
host image remains unchanged at its requested path and SHA.

## Preflight

All Android commands used only ADB serial `127.0.0.1:5555`. The host also listed
`emulator-5554`, which was not used. The active project branch for this record
is `team/rootfs-image-runtime-probe-20261126`.

| Check before staging | Result |
| --- | --- |
| Droidspaces version | `v7.2.0` |
| CLI mode | `daemon` |
| Running containers | `Debian` (PID `422275`), `mmga-display-live-20261125` (PID `265550`), `mmga-display-live-kde-20261125` (PID `273955`) |
| Target path | `/data/local/Droidspaces/Containers/mmga-rootfs-ext4-probe-20261126` did not exist |
| Available space | `126180872 KiB` on `/data` before push |
| Host image | `build/rootfs/anland-kwin-diag-launcher-20261126/mmga-rootfs.ext4`, 3,221,225,472 bytes |
| Host SHA-256 | `c679483360d99f494ff636ec83454da8b52d0ebbb338e5ee5418899ecd54de02` |

The image had already passed host-side ext4, content, metadata, and xattr checks
recorded in [the image preflight](anland-rootfs-ext4-image-preflight-20261126.md).

## Staging And Boot

The destination directory was created only after confirming it was absent and
that `/data` had sufficient space. The image was pushed with:

```sh
adb -s 127.0.0.1:5555 shell \
  'mkdir -p /data/local/Droidspaces/Containers/mmga-rootfs-ext4-probe-20261126'
adb -s 127.0.0.1:5555 push \
  build/rootfs/anland-kwin-diag-launcher-20261126/mmga-rootfs.ext4 \
  /data/local/Droidspaces/Containers/mmga-rootfs-ext4-probe-20261126/rootfs.ext4
adb -s 127.0.0.1:5555 shell \
  'sha256sum /data/local/Droidspaces/Containers/mmga-rootfs-ext4-probe-20261126/rootfs.ext4'
```

ADB reported `3221225472 bytes in 10.397s` (`295.5 MB/s`). The device-side SHA
matched the requested SHA before the first start. The Android file reported
mode `0666`, owner `0:0`; `/data` had `123030396 KiB` available after the push.

The first start used exactly the image and GPU flags, without Anland, display
binds, desktop launch, or foreground mode:

```sh
adb -s 127.0.0.1:5555 shell \
  '/data/local/Droidspaces/bin/droidspaces --name=mmga-rootfs-ext4-probe-20261126 --rootfs-img=/data/local/Droidspaces/Containers/mmga-rootfs-ext4-probe-20261126/rootfs.ext4 --gpu start'
```

Droidspaces mounted the image at `/mnt/Droidspaces/mmga-rootfs-ext4-probe-20261126`
and reported the container `RUNNING`, PID `688683`, OS `Debian GNU/Linux 13
(trixie)`, NAT networking, and GPU-only access. The persisted config showed
`enable_gpu_mode=1`, `enable_anland=0`, `enable_x11=0`, `foreground=0`,
`selinux_permissive=0`, and no bind mounts. `info --json` reported
`hw_access=GPU`, `anland=0`, `x11=0`, `bind_mount_count=0`, and
`foreground_mode=0`.

Inside the container, `/etc/debian_version` reported `13.8`; `dpkg --audit`
produced no output. `dpkg-query -W` returned:

| Package | Version |
| --- | --- |
| `base-files` | `13.8+deb13u8` |
| `dpkg` | `1.22.22` |
| `kwin-common`, `kwin-data`, `kwin-wayland`, `libkwin6` | `4:6.3.6-1+deb13u1` |
| `mmga-mesa-wayland` | `26.3.0-devel+wayland1.26.0` |

The installed `/opt/mmga/bin/start-anland-plasma` reported mode `0755`, owner
`0:0`, and SHA-256
`b14c0428381a8304ab4d92ce1a65a9ab26d9b088941d822e5f3ef7d55e67e905`, matching
both the host source and the image draft. The launcher was inspected but not
executed.

## Vulkan Smoke

After the first stop, the same probe was restarted from its saved config for
the explicitly requested read-only capability query. No image was pushed again
and no other device or container was used. The ordinary container PID
namespace ran:

```sh
adb -s 127.0.0.1:5555 shell \
  '/data/local/Droidspaces/bin/droidspaces --name=mmga-rootfs-ext4-probe-20261126 start'
adb -s 127.0.0.1:5555 shell \
  '/data/local/Droidspaces/bin/droidspaces --name=mmga-rootfs-ext4-probe-20261126 run -- /usr/bin/env VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json /usr/bin/vulkaninfo --summary'
```

Exit status: **1**. Relevant output:

```text
'DISPLAY' environment variable not set... skipping surface info
error: XDG_RUNTIME_DIR is invalid or not set in the environment.
MESA: info: kbase: CSF driver, uAPI version 1.21, page_size=4096
MESA: error: kbase: KBASE_IOCTL_SET_FLAGS failed: Cannot allocate memory
WARNING: ... failed to create kbase device at /dev/mali0 (VK_ERROR_INCOMPATIBLE_DRIVER)
ERROR: [Loader Message] ... Failed to detect any valid GPUs in the current config
ERROR at ... vkEnumeratePhysicalDevices failed with ERROR_INITIALIZATION_FAILED
```

No host-PID execution, ioctl bypass, benchmark, render test, display bind, or
desktop launch was used. The output confirms a normal-namespace kbase
initialization failure, not usable Vulkan enumeration or GPU presentation.

## Stop And Retained Image

Only `mmga-rootfs-ext4-probe-20261126` was stopped. Droidspaces reported the
rootfs image unmounted after each stop. After the final stop, `show --json`
listed only the original three containers with their original PIDs:

```sh
adb -s 127.0.0.1:5555 shell \
  '/data/local/Droidspaces/bin/droidspaces --name=mmga-rootfs-ext4-probe-20261126 stop'
```

The command was issued once after package/launcher verification and once after
the Vulkan smoke.

| Container | PID before | PID after |
| --- | ---: | ---: |
| `Debian` | `422275` | `422275` |
| `mmga-display-live-20261125` | `265550` | `265550` |
| `mmga-display-live-kde-20261125` | `273955` | `273955` |

CLI mode remained `daemon`; the probe was absent from the running list. The
device image remains at
`/data/local/Droidspaces/Containers/mmga-rootfs-ext4-probe-20261126/rootfs.ext4`
with size 3,221,225,472 bytes. Its hashes show that boot modified the image
in-place:

| Point in run | Device image SHA-256 |
| --- | --- |
| After push, before first start | `c679483360d99f494ff636ec83454da8b52d0ebbb338e5ee5418899ecd54de02` |
| After first stop, before second start | `e3ce2caadbf4467f1141dd1e45952da1f0e34333c420fb0b8eb13027c2cf2855` |
| After final stop | `28a0521cc4520353db2a67dca80cae6d6e85d0dbef368e027e1ce6e5b7260cd3` |

The host-side source image still hashes to
`c679483360d99f494ff636ec83454da8b52d0ebbb338e5ee5418899ecd54de02`. The
retained Android copy is therefore a booted, modified image, not a pristine
byte-identical copy. The exact blocks changed by runtime writes were not
identified.

## Xattr And SELinux Limits

The referenced host preflight verified the ext4 image's content and xattrs
before deployment. The initial ADB transfer preserved the image bytes, as
shown by its matching SHA. This runtime probe did not perform a recursive
post-boot xattr comparison inside the Android-mounted ext4 image. The Android
`/data` file mode/owner describe the outer image file, not ownership or xattrs
inside ext4.

No SELinux policy, label, enforcement, APK, or KernelSU change was requested or
performed. The generated container config had `selinux_permissive=0`; at query
time `getenforce` returned `Permissive` and `/sys/fs/selinux/enforce` returned
`0`, which is the observed device state. A pre-start enforcement baseline was
not recorded, so this report does not claim that the host's global SELinux
state changed or remained unchanged. Android policy semantics for the Debian
image's stored `security.selinux` xattrs, the outer image file's Android label,
and runtime label mapping remain **NOT VERIFIED**.

No host-PID or other bypass was used. The ordinary-namespace smoke above is the
complete Vulkan result for this probe.
