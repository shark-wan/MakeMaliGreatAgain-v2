# Optional VA bridge packaging

This directory packages an explicitly imported Debian/Android ARM64 VA bridge
without modifying system Mesa, Debian packages, the root README, or device
state. The staged bridge is a separate prefix; only the chosen VA process
should receive it via environment.

The Kubuntu source candidate
uses a separate ARM64 VA target with softpipe. It passed the OPD2407
FFmpeg AVC decode, Main/High encode and MPV `vaapi-copy` smoke. The
external ELF staging commands and their original hashes remain below.

The [10-bit decode audit](10bit-decode.md) records the `-6` package's
VLD/RTFormat limits, lossless HEVC/VP9/AV1 fixtures and the MediaCodec
P010 validation procedure.

The AV1 film grain reproduction
records loss of per-frame grain parameters in reconstructed OBU and
incorrect routing of the separate VA display surface.
The optional grain guard
rejects VA requests for grain synthesis and records the Ubuntu FFmpeg
software and frame-side-data paths.
The experimental grain output candidate
preserves grain in reconstructed OBU and routes the single bridge output
to the grain-applied display surface.
The inheritance fixture
also produced matching pixels for a stream that inherits film grain from a
reference slot. Independent OBU decoding reproduced failures
on alternate-reference fixtures with and without grain.

## Provenance and pins

Upstream source references inspected in the local read-only cache:

- `lfdevs/termux-va`: `8b3bb8dc87c6f018817da731d5642c644a13d39d`
- `lfdevs/mesa-for-android-container`: `88bc9c3320a5e58bfebe6874be9a8dfd96c2b977`
  (`adreno-main`).
- Candidate VA branch: `test/termux-va/protect-reordered-outputs`,
  `07cd3a1148a88aa8b939c48ddab5fb2fb03c2b94`.

The installed ELF inputs are accepted only as **verified external ELF inputs**:

| file | SHA-256 | Build ID |
| --- | --- | --- |
| `libgallium-27.0.0-devel.so` | `60399cbe322811e16d2af689b2eeacb726a20538cce965e9d328b3f9894c516b` | `f0e1d820535fc7c28b2a17c9f15901c071e8812b` |
| `libtva_drm_shim_wayland.so` | `7b01a617a561c8fdfdde3847ec774421e8c01b9aa54d4d3df90e70047169bb68` | `5960ee057a73e02d373c748aab2589c665bbb2b0` |

`dri/termuxva_drv_video.so` is staged as the relative symlink
`../libgallium-27.0.0-devel.so`. The bridge is an AArch64 ELF shared object
with SONAME `libgallium-27.0.0-devel.so` and exports
`__vaDriverInit_1_22`. The shim has SONAME
`libtva_drm_shim_wayland.so`.

### Not proven

- The two Debian ELFs have **no dpkg owner** and their exact source-level
  rebuild is **NOT PROVEN**. No Meson build was pinned or reproduced here.
- The local Android daemon source differs from termux-va HEAD by a seven-line
  decoder-name diagnostic; its byte-for-byte rebuild from the pin is also
  **NOT PROVEN**. `patches/termux-va-decoder-name-log.patch` records the
  source delta, not a claim of binary identity.
- No daemon was started, no device was contacted, and no VA decode/encode
  end-to-end test is claimed. The existing daemon/probe evidence remains the
  only available runtime path for coordinator-scheduled reuse.

## Reproduce staging and checks

```sh
vaapi/scripts/stage-runtime.sh /tmp/mmga-vaapi-runtime-<unique>
vaapi/scripts/check-runtime.sh /tmp/mmga-vaapi-runtime-<unique>
vaapi/tests/test-package.sh
```

`stage-runtime.sh` refuses a non-empty destination and verifies SHA-256,
Build ID, AArch64 type, SONAME, VA init symbol, and the symlink layout. It
writes an isolated runtime manifest under
`usr/share/doc/mmga-vaapi/runtime-manifest.txt`. Use a unique destination;
the scripts never delete an existing directory.

The optional Android daemon build is:

```sh
vaapi/scripts/build-daemon.sh \
  /root/MakeMaliGreatAgain/CanKaoProjects/lfdevs/termux-va \
  /tmp/mmga-vaapi-daemon-build
```

It verifies the termux-va commit and applies only the recorded local
diagnostic patch. It requires an Android NDK; no NDK binary is committed.

## Control socket SHM candidate

Set `MMGA_VA_SHM_ON_CONTROL=1` for both `build-daemon.sh` and
`build-mesa-candidate.sh`. Enable the mode for a specific client with
`TERMUX_VA_SHM_ON_CONTROL=1`. The decoder sends the memfd using
`SCM_RIGHTS` on the existing filesystem socket. Frame messages and the
shared-memory slots have the same layout in both SHM modes. Existing
builds and clients continue to use the legacy handshake by default.

The OPD2407 decode comparison
verified 30 matching AVC frames in each SHM mode. Firefox RDD still needs
a broker policy for the codec socket and device access.

## Runtime selection

Use an isolated driver path for the VA process:

```sh
LIBVA_DRIVER_NAME=termuxva \
LIBVA_DRIVERS_PATH=/tmp/mmga-vaapi-runtime-<unique>/usr/lib/aarch64-linux-gnu/dri \
LD_LIBRARY_PATH=/tmp/mmga-vaapi-runtime-<unique>/usr/lib/aarch64-linux-gnu \
vainfo
```

Do not prepend the staging prefix globally to system services. The staged
bridge's SONAME is distinct from the system Mesa/Gallium libraries, so it
does not replace PanVK/Zink DSOs; however, only a scoped environment avoids
changing the graphics stack for unrelated applications. Loading
`termuxva_drv_video.so` and exporting its VA init symbol does not prove a
successful daemon handshake. A real VA init remains blocked until a running
bridge is assigned; a second daemon must not be started.

## Verification logs

- `evidence/staging-20261125.log`
- `evidence/package-check-20261125.log`
- `evidence/package-test-20261125.log`
- `evidence/provenance-boundary-20261125.log`

No third-party binary is tracked by this commit.

## Source-built Debian 13 rootfs package

Build and package on Kubuntu against the Debian 13 ARM64 sysroot:

```sh
MMGA_VA_LINEAR_PRIME2=1 vaapi/scripts/build-mesa-candidate.sh \
  "$MESA_SOURCE" "$DEBIAN13_ARM64_SYSROOT" "$OUTPUT"
VAAPI_DEB_REVISION=3 vaapi/scripts/package-mesa-candidate.sh \
  "$OUTPUT" "$MESA_SOURCE" "$PACKAGE"
```

Set `ROOTFS_VAAPI_DEB` to the package alongside the other inputs to
`scripts/build-rootfs.sh`. Use `REQUIRE_VAAPI=1` with
`scripts/verify-rootfs.sh` to require the installed package, its private
loader paths, and matching runtime checksums.

The Debian package installs the VA driver under
`/usr/lib/aarch64-linux-gnu/mmga-vaapi/dri`. Run a specific client against an
existing Android daemon socket:

```sh
mmga-vaapi /path/to/termux-va.sock vainfo --display drm --device /dev/mali0
mmga-vaapi /path/to/termux-va.sock mpv --hwdec=vaapi-copy --vaapi-device=/dev/mali0 /path/to/video.mp4
```

Run as the desktop user with access to the chosen socket and Mali device.
An experimental build with `MMGA_VA_LINEAR_PRIME2=1` can export decoded
linear NV12 DMA-BUFs when `DMD_VA_CONTIGUOUS_DMABUF=1` is set. The export
also needs access to `/dev/dma_heap/system` and includes a CPU plane copy.
The plane copy preserves padding and uses one `memcpy` when both pitches
equal the visible row width in bytes. The host regression exercises compact
and padded NV12 rows with matching and differing pitches through the helper
used by both the mapped upload and the direct DMA-BUF write.

```sh
CC=clang-17 vaapi/tests/test-copy-plane-stride.sh "$OUTPUT/mesa-source"
```

The VA driver selects its own softpipe backend while the KDE graphical
session can keep `GALLIUM_DRIVER=zink`. Browser compositor integration
requires the separate [browser acceptance checks](../clients/browser/vaapi-acceptance.md).
