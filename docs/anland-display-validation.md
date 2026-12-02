# Anland 5.24 display build and Pixel transport notes

## Verified package cache

Pins: Anland tag 5.24 / `715e8e08c246d0f1808a39c3d2d27e53d9ea8a30`; Debian 13 KWin
`4:6.3.6-1+deb13u1`; Xwayland `2:24.1.6-1`. Build concurrency is capped at `JOBS<=3`.

`scripts/build-anland-debs.sh --verify-cache` validates the four source archives by SHA256,
checks package/version/architecture as separate `dpkg-deb -f` fields, extracts the binaries, and
requires `ANLAND_SOCKET`/`AnlandBackend` in KWin plus `XWAYLAND_GBM_DEVICE` in Xwayland. Verified
2026-11-25 UTC. Output log: `build/anland/debs.1TvFcZRF/` (ignored).

| Package | SHA256 |
|---|---|
| `kwin-wayland_6.3.6-1+deb13u1_arm64.deb` | `6487b4278e6f835086ebdc9cb56e0298d3b7d6259de9ff35ec974dd22ae0f1f1` |
| `libkwin6_6.3.6-1+deb13u1_arm64.deb` | `de8f8e33ddd32c4c5aa433ef73b1ce6feb2144bb2711cb03237d1880b72a0563` |
| `kwin-common_6.3.6-1+deb13u1_arm64.deb` | `f42c2623db43d1c7e28af2f2afdcb5557100baf15535738d3bd4985f99913719` |
| `kwin-data_6.3.6-1+deb13u1_all.deb` | `1a63be93dd7630089103da6bb2536454028cd028d9740c7b5650af776ca076a5` |
| `xwayland_24.1.6-1_arm64.deb` | `bd08868b0f98940b6c1b992005803e3ad0e1c443819dc85f517dcdc95398da29` |

The cached build logs show all seven KWin and six Xwayland overlay files patching and both
`dpkg-buildpackage` runs completing. This verifies the cached binary package contract; it is not a
fresh build in this session.

`--verify-source` uses a clean trixie `mmdebstrap`, unpacks the SHA256-pinned Debian source
archives, overlays the pinned Anland KWin files, then dry-runs and applies the KWin/Xwayland patches.
The equivalent isolated source-tree check passed 2026-11-25 in
`build/mmga-isolated-source.pDvKK4VO/`, including `anland_backend.cpp`,
`display_producer.c`, and `XWAYLAND_GBM_DEVICE`. At that point a full rebuild remained
separate; the fresh full-build result is recorded below.

## Fresh KWin full build and diagnostics (2026-11-26)

The existing binary build completed in the isolated rootfs at
`/root/MakeMaliGreatAgain/build/anland/debs.JIlDEcUr/source.gRmtpImD/rootfs/build/`.
This exact directory, not the output-parent directory or an older cache, contains the five
packages listed below. The matching checksum manifest is
`/root/MakeMaliGreatAgain/build/anland/debs.JIlDEcUr/debs.sha256`.

The build logs are under `/root/MakeMaliGreatAgain/build/anland/debs.JIlDEcUr/`:
`apt-update.log`, `build-deps.log`, `source-hashes.log`, `xwayland-24.1.6.log`, and
`kwin-6.3.6.log`. The observed package command was
`dpkg-buildpackage -b -uc -us -j2` for each source package. APT successfully fetched the
Trixie, updates, and security source indexes; the generated rootfs
`etc/apt/sources.list` contains the corrected
`deb-src https://deb.debian.org/debian trixie-updates main` URI. The same correction is
preserved in `scripts/build-anland-debs.sh`.

Each `.deb` passed `dpkg-deb --info`; Package, Version, and Architecture were checked
individually with `dpkg-deb -f`; `sha256sum -c` passed all five entries in the manifest.

| Package file | Package | Version | Architecture | SHA256 |
|---|---|---|---|---|
| `kwin-wayland_6.3.6-1+deb13u1_arm64.deb` | `kwin-wayland` | `4:6.3.6-1+deb13u1` | `arm64` | `f531d971916039daeb3b72f69dc62c7856379d63d437ca72c77d197c5c5ae68c` |
| `libkwin6_6.3.6-1+deb13u1_arm64.deb` | `libkwin6` | `4:6.3.6-1+deb13u1` | `arm64` | `22937113c418ba94e3b1f19020c56e0705b1995dc2b05198e6c3202190e8926e` |
| `kwin-common_6.3.6-1+deb13u1_arm64.deb` | `kwin-common` | `4:6.3.6-1+deb13u1` | `arm64` | `f42c2623db43d1c7e28af2f2afdcb5557100baf15535738d3bd4985f99913719` |
| `kwin-data_6.3.6-1+deb13u1_all.deb` | `kwin-data` | `4:6.3.6-1+deb13u1` | `all` | `1a63be93dd7630089103da6bb2536454028cd028d9740c7b5650af776ca076a5` |
| `xwayland_24.1.6-1_arm64.deb` | `xwayland` | `2:24.1.6-1` | `arm64` | `bd08868b0f98940b6c1b992005803e3ad0e1c443819dc85f517dcdc95398da29` |

The package-internal `strings` check found the transition diagnostics in
`libkwin6/usr/lib/aarch64-linux-gnu/libkwin.so.6.3.6`: `AnlandBackend::presentFrame: session
target lookup or validation`, `Anland session invalidated; source`,
`ANLAND_SCENE_DROP_INVALIDATED`, `entering consumer fallback; source`,
`AnlandEglBackend::addOutput: AnlandEglLayer::importBuffers returned false`,
`Anland transport reopen failed; source`, and
`onReconnectTimer: AnlandEglLayer::importBuffers returned false`. The executable
`kwin-wayland/usr/bin/kwin_wayland` contains `ANLAND_SOCKET`; the transition diagnostic strings
above were not found in that executable. This confirms the KWin backend diagnostics are in the
shared library that owns the backend implementation.

The existing cache hashes for `kwin-common`, `kwin-data`, and `xwayland` match these fresh
package hashes exactly, establishing byte-identical package artifacts for those three outputs.
The `kwin-wayland` and `libkwin6` hashes differ from the older cache values; the diagnostic
strings are present in the fresh `libkwin6`. These observations do not by themselves establish
whole-build reproducibility.

The KWin log ends with `dpkg-buildpackage: info: binary-only upload (no source included)` and
the output directory contains `debs.sha256`. The build wrapper's exact shell exit status and its
final `Build completed` stdout line were not persisted in the component logs, so they cannot be
independently reported. The manifest is emitted at the end of `verify_debs`, after its package
metadata and existing Anland/Xwayland marker checks; those checks were therefore reached, and the
five-package metadata, checksum, and transition-string checks above were rerun independently.

Static checks on the committed script change: `bash -n scripts/build-anland-debs.sh` and
`git diff --check` passed. `shellcheck` was unavailable. No package was installed, and no Android
device, ADB endpoint, GPU node, or display service was accessed during this validation.

## Pixel DMA-BUF patch and fence evidence

`patches/anland/0001-consumer-select-pixel-dmabuf.patch` applies cleanly to the pinned Anland
5.24 JNI sources. It replaces `handle->data[0]` with the first `DMA_BUF_MAGIC` fd large enough for
`stride * 4 * height`, validates geometry, keeps slot deduplication, and duplicates the pixel fd
before returning the Android buffer to the queue. The existing acquire/release fence protocol is
unchanged.

Device evidence from OPD2407 (Android 16, Mali-G615 MC6, 2800x2000 output):

- Unpatched stock probe saw 5 format-43 buffers whose first fd was `anon_inode:gralloc_extra`
  (`probe.LdhA1yZi/inspect-stock.log`).
- Side-by-side debug consumer `com.anland.consumer.mali` (stock `com.anland.consumer` untouched)
  collected 5 format-1 `2800x2000` DMA-BUFs and queued 50-55 FPS with `queue_fail=0`.
- Its pacing logs show non-zero acquire-fence waits (`~12ms` average, `~42ms` max); the producer
  sends a Mali sync-file over SCM_RIGHTS and the consumer passes it to `queueBuffer`.

This establishes the real Android Pixel DMA-BUF/fence transport. It does not establish a live KWin
render: the KWin group separately confirmed host-PID `card0` PRIME/GBM/DMA-BUF but no render node,
while this container has only `/dev/dri/card0` at mode 0600 and no `renderD128`. Anland KWin
`openRenderDevice()` requires an openable DRM render node, so full KWin presentation belongs to the
next device-validation session. No node permission, module, SELinux, package, or APK replacement was
made here.

## Hardware smoke boundary

Exact artifact: `build/panvk/source.7Qqq6gXI/stage` plus `wayland-prefix/lib`. Host-PID smoke exited
0 with Mali-G615 PanVK `5a07217f03`, Vulkan 1.4.363, `SYNC-PASS`, `LOP-PASS 4/4`, and Zink DMA-BUF
render/readback plus native sync-file wait on `system` and `mtk_mm`. Log:
`build/logs/mmga-panvk-hostpid-20261125T081322Z.log`. This proves the exact ICD and DMA-BUF/fence
semantics in the Android initial PID namespace, not ordinary Droidspaces or KWin display.

## Reproduction

```sh
JOBS=3 scripts/build-anland-debs.sh --verify-cache
JOBS=3 scripts/build-anland-debs.sh --verify-source
JOBS=3 scripts/build-anland-debs.sh --build   # separate full-build task
patch --batch --forward --dry-run -p1 -d Anland-5.24 \
  -i patches/anland/0001-consumer-select-pixel-dmabuf.patch
```

Artifacts are ignored under `build/`; ephemeral device-local paths use `mmga-`. The main README is
left to coordinator integration.
