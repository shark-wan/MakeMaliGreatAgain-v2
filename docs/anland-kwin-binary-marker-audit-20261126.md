# Anland KWin Binary Marker Audit - 2026-11-26

## Scope

Read-only audit of artifacts in
`/root/MakeMaliGreatAgain/build/anland/debs.JIlDEcUr/source.gRmtpImD/rootfs/build/`.
No build was rerun and no device or candidate worktree was accessed. The audit ran
on branch `team/anland-build-marker-audit`, based on
`04853c1c5688d9e6dfd17133f96fabf7943635d3`.

## Package Inventory

`dpkg-deb -f` reported these exact fields for all 12 `.deb` files:

| Artifact | Package | Version | Architecture | In checksum manifest |
|---|---|---|---|---|
| `kwin-common-dbgsym_6.3.6-1+deb13u1_arm64.deb` | `kwin-common-dbgsym` | `4:6.3.6-1+deb13u1` | `arm64` | No |
| `kwin-common_6.3.6-1+deb13u1_arm64.deb` | `kwin-common` | `4:6.3.6-1+deb13u1` | `arm64` | Yes |
| `kwin-data_6.3.6-1+deb13u1_all.deb` | `kwin-data` | `4:6.3.6-1+deb13u1` | `all` | Yes |
| `kwin-dev_6.3.6-1+deb13u1_arm64.deb` | `kwin-dev` | `4:6.3.6-1+deb13u1` | `arm64` | No |
| `kwin-wayland-dbgsym_6.3.6-1+deb13u1_arm64.deb` | `kwin-wayland-dbgsym` | `4:6.3.6-1+deb13u1` | `arm64` | No |
| `kwin-wayland_6.3.6-1+deb13u1_arm64.deb` | `kwin-wayland` | `4:6.3.6-1+deb13u1` | `arm64` | Yes |
| `kwin-x11-dbgsym_6.3.6-1+deb13u1_arm64.deb` | `kwin-x11-dbgsym` | `4:6.3.6-1+deb13u1` | `arm64` | No |
| `kwin-x11_6.3.6-1+deb13u1_arm64.deb` | `kwin-x11` | `4:6.3.6-1+deb13u1` | `arm64` | No |
| `libkwin6-dbgsym_6.3.6-1+deb13u1_arm64.deb` | `libkwin6-dbgsym` | `4:6.3.6-1+deb13u1` | `arm64` | No |
| `libkwin6_6.3.6-1+deb13u1_arm64.deb` | `libkwin6` | `4:6.3.6-1+deb13u1` | `arm64` | Yes |
| `xwayland-dbgsym_24.1.6-1_arm64.deb` | `xwayland-dbgsym` | `2:24.1.6-1` | `arm64` | No |
| `xwayland_24.1.6-1_arm64.deb` | `xwayland` | `2:24.1.6-1` | `arm64` | Yes |

`sha256sum -c /root/MakeMaliGreatAgain/build/anland/debs.JIlDEcUr/debs.sha256`
passed for all five entries in that manifest:

| Artifact | SHA-256 |
|---|---|
| `kwin-wayland_6.3.6-1+deb13u1_arm64.deb` | `f531d971916039daeb3b72f69dc62c7856379d63d437ca72c77d197c5c5ae68c` |
| `libkwin6_6.3.6-1+deb13u1_arm64.deb` | `22937113c418ba94e3b1f19020c56e0705b1995dc2b05198e6c3202190e8926e` |
| `kwin-common_6.3.6-1+deb13u1_arm64.deb` | `f42c2623db43d1c7e28af2f2afdcb5557100baf15535738d3bd4985f99913719` |
| `kwin-data_6.3.6-1+deb13u1_all.deb` | `1a63be93dd7630089103da6bb2536454028cd028d9740c7b5650af776ca076a5` |
| `xwayland_24.1.6-1_arm64.deb` | `bd08868b0f98940b6c1b992005803e3ad0e1c443819dc85f517dcdc95398da29` |

The other seven packages are not listed in `debs.sha256`; they were not checksum-verified.

## KWin Marker Audit

Extracted `libkwin6_6.3.6-1+deb13u1_arm64.deb` and inspected
`usr/lib/aarch64-linux-gnu/libkwin.so.6.3.6` with `strings -a -n 1`. The comparison
covered every unique added string literal in
`patches/anland/0002-kwin-transition-diagnostics.patch`. Result: **47 found, 0
missing**. The one-byte minimum retains short literals such as `->`; each check
used fixed-string matching against the extracted `strings` output.

Found literals:

```text
(HDR is explicitly disabled by ANLAND_HDR; turn off HDR in the Android app or remove the environment restriction)
(supported consumer formats: RGBA8888, RGBX8888, BGRA8888, RGBA_1010102)
->
ANLAND_SCENE_DROP_INVALIDATED
Anland session invalidated; source
Anland transport reopen failed; source
AnlandBackend::presentFrame: session target lookup or validation
AnlandEglBackend::addOutput: AnlandEglLayer::importBuffers returned false
HDR rejected: RGBA16F scene framebuffer is unavailable
HDR rejected: cannot allocate a real RGBA16F scene texture, GL error
HDR rejected: final PQ color conversion shader is unavailable
HDR rejected: imported consumer framebuffer is not at least 10bit RGB
as texture
buffer
cannot import anland buffers without a valid device
consumer output rejected: mixed SDR and HDR buffer formats
consumer output rejected: unsupported HAL pixel format
count
dispatchSceneEvents: RENDER_TARGET_READY index is out of range
display_producer fallback callback
dmabuf size disagrees with output mode
entering consumer fallback; source
failed to get dmabuf info for buffer
failed to import dmabuf
frame commit dropped, reason
framebuffer for dmabuf
generation
initialize: consumer session is not connected yet
is not complete
no usable render target; source
onBufferReady: anland_de_backend_pump rejected the consumer acknowledgement
onReconnectTimer: AnlandEglLayer::importBuffers returned false
onReconnectTimer: anland_de_backend_reopen
onReconnectTimer: daemon transport is no longer alive
processInputEvent: anland_device_read_fds failed or returned a short count
processInputEvent: anland_tablet_feed rejected native tablet data
processInputEvent: clipboard/text-input payload exceeds maximum
processInputEvent: resource fd count exceeds kMaxFds
source AnlandEglLayer::createHdrRenderTarget/AnlandHdrEncoder::init
source AnlandEglLayer::createHdrRenderTarget/framebuffer validation
source AnlandEglLayer::createHdrRenderTarget/glTexImage2D
source AnlandEglLayer::importBuffers
source EglBackend::importDmaBufAsTexture
source GLFramebuffer::valid
source anlandConsumerHdrMode
source anlandFramebufferHasColorPrecision
source anland_device_get_fb
```

The separate `patches/anland/0001-consumer-select-pixel-dmabuf.patch` adds the
JNI log literal `no pixel DMA-BUF in gralloc handle (%d fds)`. It is absent from
this KWin ELF as expected because that patch targets the Android consumer, not
`libkwin6`.

This verifies static marker presence in the packaged library; it does not verify
runtime emission or display behavior.
