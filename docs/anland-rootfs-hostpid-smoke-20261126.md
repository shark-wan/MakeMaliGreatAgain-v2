# Host-PID Rootfs GPU Smoke (2026-11-26)

## Result

**PASS: one host-PID `vulkaninfo --summary` invocation enumerated PanVK on the
Mali-G615 MC6 from the Debian 13 rootfs image as UID 1000.** This verifies
Vulkan loader/ICD and kbase device initialization in the rootfs mount context.
It does not verify rendering, Wayland presentation, Anland, KWin, or a desktop
session.

All Android operations used only ADB serial `127.0.0.1:5555`. The test ran on
Droidspaces v7.2.0. The evidence worktree was based on
`b9f1b06473935161f64b7436c8a9d266903f2a23` (`master` at test setup).

## Read-Only Preflight

Before creating or pushing anything, `/data` had `122980932 KiB` available.
The target directory
`/data/local/Droidspaces/Containers/mmga-rootfs-hostpid-smoke-20261126` and
the dedicated helper destination did not exist. The target name was absent
from the existing container directories.

The three running containers and PIDs before the test were:

| Container | PID before |
| --- | ---: |
| `Debian` | `422275` |
| `mmga-display-live-20261125` | `265550` |
| `mmga-display-live-kde-20261125` | `273955` |

The source image was
`build/rootfs/anland-kwin-diag-launcher-20261126/mmga-rootfs.ext4`,
3,221,225,472 bytes, SHA-256
`c679483360d99f494ff636ec83454da8b52d0ebbb338e5ee5418899ecd54de02`.

## Staging And Start

The image was pushed to
`/data/local/Droidspaces/Containers/mmga-rootfs-hostpid-smoke-20261126/rootfs.ext4`.
Its device-side SHA-256 matched the source before the first start.

The static AArch64 helper was built from `scripts/mmga-hostpid-exec.c` with
`cc -O2 -Wall -Wextra -static`. `file` identified it as a statically linked
AArch64 ELF, and `ldd` reported `not a dynamic executable`. Its SHA-256 was
`c60776324319e37d0a5c674b6c2a2c33151421b91f086f6da9e8b18e43374b7e`. It was
pushed to `/data/local/tmp/mmga-hostpid-exec-hostpid-smoke-20261126`.

The container was started with only the image, GPU, and required name options:

```sh
/data/local/Droidspaces/bin/droidspaces \
  --name=mmga-rootfs-hostpid-smoke-20261126 \
  --rootfs-img=/data/local/Droidspaces/Containers/mmga-rootfs-hostpid-smoke-20261126/rootfs.ext4 \
  --gpu start
```

Droidspaces assigned init PID `748415`. `info --json` confirmed `hw_access=GPU`,
`anland=0`, `x11=0`, `foreground_mode=0`, and `bind_mount_count=0`. No Anland,
X11, bind, foreground, or desktop options were passed. The config reported
`volatile_mode=0`, so runtime writes to the ext4 image persist.

## Vulkan Query

The Android initial PID namespace baseline was `pid:[4026531836]`. Exactly one
host-PID command ran the rootfs `vulkaninfo --summary`, with a clean environment
and the requested ICD path:

```sh
/data/local/tmp/mmga-hostpid-exec-hostpid-smoke-20261126 \
  --target-pid 748415 --uid 1000 --gid 1000 --groups 786 --chdir /tmp -- \
  /usr/bin/env -i PATH=/usr/bin:/bin HOME=/tmp \
  VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json \
  /bin/sh -c 'printf uid-gid-groups=; /usr/bin/id; \
    printf pidns=; /usr/bin/readlink /proc/self/ns/pid; \
    exec /usr/bin/vulkaninfo --summary'
```

The process reported `uid=1000 gid=1000 groups=1000,786(droidspaces-gpu)` and
`pid:[4026531836]`, matching the Android initial PID namespace. The query exited
successfully and reported:

| Property | Result |
| --- | --- |
| Device | `Mali-G615 MC6` |
| Device ID | `0xb8a31030` |
| Driver | `panvk`, `DRIVER_ID_MESA_PANVK` |
| Vulkan API | `1.4.363` |
| Driver info | `PanVK-kbase dev (Mesa 26.3.0-devel (git-5a07217f03))` |

The headless query printed `DISPLAY` and unset `XDG_RUNTIME_DIR` warnings, but
still enumerated the physical device. No compute, rendering, benchmark,
Wayland/Anland socket, or display operation was run.

## Stop And Retained State

Only `mmga-rootfs-hostpid-smoke-20261126` was stopped. The original three
containers remained running with their original PIDs:

| Container | PID before | PID after |
| --- | ---: | ---: |
| `Debian` | `422275` | `422275` |
| `mmga-display-live-20261125` | `265550` | `265550` |
| `mmga-display-live-kde-20261125` | `273955` | `273955` |

The smoke container was absent from the post-stop running list. The image and
helper were left in place; nothing was deleted. After unmount/stop, the device
image remained 3,221,225,472 bytes and had SHA-256
`62d21799a9e1071be7f497c3a606801148af77336ecdb6eafb8613ba25da3181`, showing
that the non-volatile rootfs image changed during runtime. The host source image
still had its original SHA-256
`c679483360d99f494ff636ec83454da8b52d0ebbb338e5ee5418899ecd54de02`.
