# Anland KWin Diagnostic Rootfs Candidate (2026-11-26)

## Candidate inputs

The KWin packages were built from source baseline `857cb3935832ff1b703614638c5d704afd608d30`;
the build and package validation record is commit `90255cd`. The five locally built packages were
validated with `dpkg-deb --info`, separate Package/Version/Architecture checks, and the recorded
SHA256 manifest before this rootfs was assembled.

Input directory:
`/root/MakeMaliGreatAgain/build/anland/debs.JIlDEcUr/source.gRmtpImD/rootfs/build/`

Manifest:
`/root/MakeMaliGreatAgain/build/anland/debs.JIlDEcUr/debs.sha256`

| Package | Version | Architecture | Package SHA256 |
|---|---|---|---|
| `kwin-wayland` | `4:6.3.6-1+deb13u1` | `arm64` | `f531d971916039daeb3b72f69dc62c7856379d63d437ca72c77d197c5c5ae68c` |
| `libkwin6` | `4:6.3.6-1+deb13u1` | `arm64` | `22937113c418ba94e3b1f19020c56e0705b1995dc2b05198e6c3202190e8926e` |
| `kwin-common` | `4:6.3.6-1+deb13u1` | `arm64` | `f42c2623db43d1c7e28af2f2afdcb5557100baf15535738d3bd4985f99913719` |
| `kwin-data` | `4:6.3.6-1+deb13u1` | `all` | `1a63be93dd7630089103da6bb2536454028cd028d9740c7b5650af776ca076a5` |
| `xwayland` | `2:24.1.6-1` | `arm64` | `bd08868b0f98940b6c1b992005803e3ad0e1c443819dc85f517dcdc95398da29` |

## Assembly and verification

The commands below describe the historical graphics-only checkout. The current builder
requires an ARM64 clvk package and an explicit Mesa stage; see the
[OpenCL rootfs recipe](../opencl/README.md) for new artifacts.

The candidate was assembled offline from the existing Debian 13 base rootfs and pinned Mesa/Wayland
staging directories. The rootfs builder installed these five local KWin/Xwayland packages normally
in chroot, then performed its package, permission, runtime-loader, and archive checks.

```sh
ROOTFS_DEBS=/root/MakeMaliGreatAgain/build/anland/debs.JIlDEcUr/source.gRmtpImD/rootfs/build/ \
ROOTFS_OUT=/root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126 \
scripts/build-rootfs.sh

EXPECTED_KWIN_SHA256=1696c40dbcf1291c8622e0686b4e7988274b534a37d50a062c53a4aacaa8ffdb \
scripts/verify-rootfs.sh \
  /root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126/mmga-rootfs-debian13-arm64.tar.zst
```

Results:

- `scripts/build-rootfs.sh`: **PASS** (exit 0); output directory:
  `/root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126/`.
- `scripts/verify-rootfs.sh`: **PASS**; log at
  `build/rootfs-verify/20261126T105501Z/verify.log` relative to worktree `b763`.
  The verifier log is not part of this worktree's Git checkout.
- Rootfs archive SHA256:
  `8656c7c59919b7ca2e07fce6abf9bbecdb677cf164abb781d5c53d49161e1402`.
- Artifact manifest: `MANIFEST.txt` is present in the output directory.
- `/usr/bin/kwin_wayland` SHA256, also extracted directly from the KWin deb:
  `1696c40dbcf1291c8622e0686b4e7988274b534a37d50a062c53a4aacaa8ffdb`.
- Candidate `/usr/lib/aarch64-linux-gnu/libkwin.so.6.3.6` SHA256:
  `f14ade69bdb5d39ef3764b728bde40fa1a648db371ae3258ebca517d9da8e30e`.
- Candidate `libkwin.so.6.3.6` contains both `Anland session invalidated; source` and
  `ANLAND_SCENE_DROP_INVALIDATED`.
- Verifier-pinned PanVK SHA256:
  `322089898c712f17815480f9b540d3748400acfbca20787013efea99f795c46c`.
- Verifier-pinned Wayland client SHA256:
  `e0c81246f625ef57a78a277cba4ecf89e23c3285b32f00e9c8583e8bbd0d54af`.
- The successful verifier run checked the repository launcher
  `scripts/start-anland-plasma.sh` and extracted `/opt/mmga/bin/start-anland-plasma` with
  `bash -n`. The installed launcher is mode `0755`, owned by `mmga-mesa-wayland`, and its
  source and payload SHA256 are both
  `b14c0428381a8304ab4d92ce1a65a9ab26d9b088941d822e5f3ef7d55e67e905`.

The verifier's GBM probe passes `/dev/null` to the configured GBM backend and confirms the managed
GBM DSO path opens; it does not provide a DRM device. The Vulkan loader probe does not create a
Vulkan instance or submit GPU work. `kwin_wayland --help` was checked, but no desktop session was
started.

## Acceptance boundary

This is a packaged rootfs candidate and a static/chroot contract **PASS** only. No ADB command or
Android device was accessed, and this rootfs was not installed on a device. No KDE desktop was
started. These results do not establish Mali GPU execution, Wayland presentation, frame delivery,
fence behavior, or GPU/present acceptance.
