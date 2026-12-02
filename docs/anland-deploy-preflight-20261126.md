# Anland KWin Diagnostics Deployment Preflight

Date: 2026-11-26. This was a read-only preflight for a future KWin diagnostics
package validation. No device state was changed.

## Decision

**NOT VERIFIED: there is no proven independent, runnable rollback slot.** The
active KDE container uses a directory rootfs that is small enough to copy, and
device storage had ample free space. However, its Anland socket is shared with
the existing display-daemon container, and only one Mali consumer process was
active. No separate candidate container config, socket, or consumer instance
was present. Do not install the diagnostics package into the running KDE
container as an isolated validation.

The original `libkwin6` package is available in the host build cache and matches
the current on-disk KWin library by SHA256. This supports a package-level
reinstall plan, but does not replace an independently runnable test slot or a
verified full-rootfs restore.

## Read-Only Query Record

All device queries used ADB TCP serial `127.0.0.1:5555` with root shell. The
first container inventory was queried at **2026-11-26 09:36:51 UTC**. Follow-up
queries ran from 09:41:27 through 09:55:39 UTC; each device query printed
`date -u` immediately before its result. No IP addresses, container UUIDs, or
ephemeral Anland socket names are retained here.

Key commands:

```sh
adb -s 127.0.0.1:5555 shell su -c \
  '/data/local/Droidspaces/bin/droidspaces show --json'
adb -s 127.0.0.1:5555 shell su -c \
  '/data/local/Droidspaces/bin/droidspaces --name=mmga-display-live-kde-20261125 info --json'
adb -s 127.0.0.1:5555 shell su -c \
  'cat /data/local/Droidspaces/Containers/mmga-display-live-kde-20261125/container.config'
adb -s 127.0.0.1:5555 shell su -c \
  '/data/local/Droidspaces/bin/droidspaces --name=mmga-display-live-kde-20261125 run -- /usr/bin/dpkg-query -W kwin-wayland libkwin6 kwin-common kwin-data xwayland mmga-mesa-wayland'
```

`show --json` reported three running containers: the KDE target, its project
display-daemon container, and the generic `Debian` container. The generic
container uses `rootfs.img`, has no installed KWin or MMGA Mesa packages, and
is not a suitable diagnostics candidate.

## Target State

The target is `mmga-display-live-kde-20261125`. Its config is
`/data/local/Droidspaces/Containers/mmga-display-live-kde-20261125/container.config`;
`rootfs_path` points to the **directory**
`/data/local/Droidspaces/Containers/mmga-display-live-kde-20261125/rootfs`. The
config reports `enable_gpu_mode=1`, `enable_anland=0`, and
`volatile_mode=0`. At 09:41:27 UTC the rootfs occupied 1,890,750 KiB and its
filesystem reported 136,462,204 KiB available.

The target config binds
`/data/local/tmp/mmga-display-live-20261125-di` to `/run/mmga-anland`. The
separate running container `mmga-display-live-20261125` has its own config and
directory rootfs, enables Anland, and binds that same host path to
`/run/display.sock`. The shared host directory currently contains
`display.sock`. Thus these are separate rootfs directories but **not separate
Anland socket paths**.

Android reports `com.anland.consumer` version `5.24-715e8e0` and
`com.anland.consumer.mali` version `unknown-master-dirty`; only the Mali package
had an active process in the read-only process query. A distinct consumer
instance or its ability to serve a second socket is **NOT VERIFIED**. The
generic Debian container has a separate Droidspaces Anland socket, but it is
an image rootfs and lacks `kwin-wayland`, `libkwin6`, and `mmga-mesa-wayland`.

The target's current installed package versions are:

| Package | Version |
|---|---|
| `kwin-common`, `kwin-data`, `libkwin6`, `kwin-wayland` | `4:6.3.6-1+deb13u1` |
| `xwayland` | `2:24.1.6-1` |
| `mmga-mesa-wayland` | `26.3.0-devel+wayland1.26.0` |

The Android package reports the Anland 5.24 consumer version above. The
project's pinned KWin package build uses the Anland 5.24 source pin documented
in [Anland display validation](anland-display-validation.md).

## KWin Entry and Package Artifacts

The observed process chain was `dbus-run-session` executing a shell that ends
with `/usr/bin/startplasma-wayland`, followed by
`/usr/bin/kwin_wayland_wrapper --xwayland` and `/usr/bin/kwin_wayland`. The
repository launcher is [`scripts/start-anland-plasma.sh`](../scripts/start-anland-plasma.sh);
it configures the Anland socket and DRM device before executing
`startplasma-wayland`. The exact command or caller that originally invoked the
launcher is **NOT VERIFIED**. Existing display evidence also says KWin had no
accepted Anland present result; this diagnostics-only package is not a display
fix. See the KWin display baseline
and [diagnostics patch contract](anland-kwin-diagnostics.md).

The installed `/usr/bin/kwin_wayland` SHA256 is
`a872ea8fe7b3d69d0aff5a6cb1ca978434df1d38e257f661a6a5ed7d3c7d7d79`, matching
the expected value in [`scripts/verify-rootfs.sh`](../scripts/verify-rootfs.sh).
The installed `/usr/lib/aarch64-linux-gnu/libkwin.so.6.3.6` SHA256 is
`966f8608250403dfd473fda295e84f251536839ed87b9903c85849a790b0e782`.
It differs from the fresh diagnostics package payload hash below and matches
the baseline package payload hash.

The candidate diagnostics `libkwin6` package was built at:

```text
build/anland/debs.JIlDEcUr/source.gRmtpImD/rootfs/build/libkwin6_6.3.6-1+deb13u1_arm64.deb
SHA256 22937113c418ba94e3b1f19020c56e0705b1995dc2b05198e6c3202190e8926e
payload libkwin.so.6.3.6 SHA256 f14ade69bdb5d39ef3764b728bde40fa1a648db371ae3258ebca517d9da8e30e
```

Its payload contains `ANLAND_SCENE_DROP_INVALIDATED` and
`Anland session invalidated; source`. The build script applies the diagnostics
patch as part of its source/build flow; the completed build log is
`build/anland/full-build-20261126-retry.log` (local ignored output). The prior
package, whose library hash matches the target's current on-disk library, is:

```text
build/anland/build.yNIRs3vh/rootfs/build/libkwin6_6.3.6-1+deb13u1_arm64.deb
SHA256 de8f8e33ddd32c4c5aa433ef73b1ce6feb2144bb2711cb03237d1880b72a0563
payload libkwin.so.6.3.6 SHA256 966f8608250403dfd473fda295e84f251536839ed87b9903c85849a790b0e782
```

Both packages report the same Debian version, so version-only checks cannot
distinguish the diagnostic payload; compare package and library hashes. The
`kwin-wayland` executable itself is not the changed diagnostic payload.

## Deployment Gate and Recovery

Before device installation, establish a disposable directory rootfs copied from
the target or a separately verified Debian 13 rootfs, a distinct container
config, and a distinct Anland socket with a separately confirmed consumer.
Verify the copied rootfs and config without touching the current running
container. That isolated setup is not present or verified at this preflight.

For a later authorized test in that isolated candidate only:

1. Stage both `libkwin6` debs and verify their SHA256 values above. Record the
   candidate's package state, current library hash, and KWin log position.
2. Install the candidate `libkwin6` deb in the candidate container. Restart
   only that candidate's KWin/Plasma session so it loads the new library.
3. Verify the installed package and library SHA256 (`f14ade...`), confirm the
   candidate KWin process starts, and inspect only new KWin diagnostics. A
   diagnostic marker is expected only if its corresponding event occurs
   naturally; do not induce a failure just to produce a log line.
4. To roll back, reinstall the baseline `libkwin6` deb, restart only the
   candidate KWin/Plasma session, and verify the library returns to
   `966f8608...` and KWin starts. If package-level restoration is insufficient,
   restore the candidate from its pre-install rootfs snapshot.

These are conditional recovery steps, not a claim that the current device has
an isolated rollback path. No package was staged or installed, no container or
desktop process was stopped or started, no socket or config was changed, and no
foreground, screenshot, Android reboot, or KernelSU operation was performed.

## References

- [`README.md`](../README.md) - project state and acceptance boundaries
- [`scripts/build-rootfs.sh`](../scripts/build-rootfs.sh) - package installation and rootfs archive construction
- [`scripts/verify-rootfs.sh`](../scripts/verify-rootfs.sh) - package, binary hash, and launcher-contract checks
- [`scripts/build-anland-debs.sh`](../scripts/build-anland-debs.sh) - pinned KWin packages and diagnostics patch build
