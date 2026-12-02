# OPD2407 MediaCodec gralloc metadata

On 2026-11-28 at 11:22 UTC, the ARM64 probe built on Kubuntu loaded the
MTK Stable-C mapper (HAL version 5 and ABI version 5) via Android's SP-HAL
loader. It imported and freed its own diagnostic handle for a 16x16
control buffer and for five private AImageReader output buffers from
`c2.mtk.avc.decoder`. FourCC, modifier, allocation size and plane
layout queries succeeded for 5/5 decoded frames. The PTS also matched
for 5/5. No new matching Android kernel faults were seen in the before
and after snapshots. No Vulkan, EGL, scanout or VA surface import ran.

| Mapper field | RGBA control | AVC output (all five frames) |
|---|---|---|
| FourCC | `AB24` | `NV12` |
| Modifier | `0x0000000000000000` | `0x0900000000001000` |
| Allocation size | 1,024 B | 32,768 B |
| Plane 0: offset / pitch / sample dimensions / size | 0 / 64 / 16x16 / 1,024 | 3,840 / 128 / 128x128 / 24,448 |
| Plane 1: offset / pitch / sample dimensions / size | none | 24,448 / 128 / 64x64 / 8,320 |

The native handle carried one `vdec_bs_frame` dma-buf per frame
(`fstat` size 32,768 B), plus `gralloc_extra` and a metadata memfd.
The image view was 96x96; the mapper reported padded planes. The
mapper-reported plane-0 size is not a valid non-overlapping extent when
added to the plane start: it would extend past the plane-1 offset.
Treat those offsets and sizes as raw mapper metadata, not a proven
linear layout. The Debian DRM header assigns modifier vendor byte
`0x09` to Allwinner and its defined tiled modifier has payload `1`,
not `0x1000`. Do not substitute that modifier or linear NV12. A
consumer must demonstrate support for the exact pair, correct pixels
and synchronization before this can become a PRIME2 export path.
There was no nonnegative acquire fence in this run.

## Pinned PanVK import boundary

The patched OPD2407 build `build/panvk/source.DyzsEk0f/mesa` is based on
Mesa `5a07217f034b3e50d8c7c7794f97a2df1742613b`. Its
`src/panfrost/lib/pan_format.h` `PAN_SUPPORTED_MODIFIERS` does not list
`0x0900000000001000`. Independently, `src/panfrost/lib/pan_mod.c`
`pan_mod_get_handler` matches ARM AFBC/AFRC, ARM U-interleaved and
Interleaved 64K, and linear; none matches this value.
`panvk_get_mod_format_caps` in `src/panfrost/vulkan/panvk_physical_device.c`
returns no capabilities without a handler. This is a source-level rejection,
not an attempted import on the GPU.

The pinned Mesa DRM header and [Linux v6.18 UAPI][drm-fourcc] agree that
ARM uses vendor byte `0x08`, Allwinner `0x09`, and standard MTK `0x0b`.
Neither Allwinner's documented tile nor the standard MTK 16L32S tile is
an ABI match for the mapper value. Changing the number does not change
the memory layout; keep the verified SHM/CPU-copy path for this output.

The next useful comparison is to query the mapper with the same AVC
fixture and a different consumer allocation request. The earlier YUV
reader result only checked the image view and CPU mapping, not the DRM
modifier. If the native output remains private, a separate option is to
first verify that stock Android Vulkan can sample the original AHB
(`VK_ANDROID_external_memory_android_hardware_buffer`), then export a
separate DMA-BUF with a supported modifier. A conversion like that would
add a GPU pass, so it would need independent pixel, fence and latency
validation and must not be counted as direct zero-copy import.

## Reproduction

Use the Android NDK API 35 environment from the regular surface probe.
Set `MMGA_MAPPER_HEADERS_DIR` to a directory containing both pinned
headers below under their include paths. The default build remains
unchanged when the variable is unset.

| Header relative to the include root | SHA-256 |
|---|---|
| `android/hardware/graphics/mapper/IMapper.h` ([AOSP header][mapper]) | `6ceeb9954652cc7fd3988a1e0ecb474f9be75fb59699a12e5c5b839cdf210442` |
| `cutils/native_handle.h` ([AOSP header][handle]) | `af0277ffd3756c4c1047071742c362ef1b3f036552eefad98980266fc4660e9c` |

```bash
MMGA_MAPPER_HEADERS_DIR=/absolute/path/to/headers codec/surface/build-surface-reader-probe.sh
codec/scripts/generate-avc-fixture.sh /tmp/mmga-mapper-fixture.h264
```

In a disposable Android device directory, run the output
`surface-mapper-probe --mapper-control`, then
`surface-mapper-probe FIXTURE.h264 c2.mtk.avc.decoder private`, each
under a short timeout. Check kernel faults before and after; this probe
does not submit GPU work. On the build host, inspect the logs with
`codec/surface/decode-mapper-log.py FILE.log`. The decoder uses the
mapper wire format implemented by [AOSP Gralloc4][gralloc], including
the height field that is not listed in the metadata enum comment.

Raw logs, decoded JSON, input hashes and fault checks are under
[`../evidence/mapper-opd2407-20261128T112228Z/`](../evidence/mapper-opd2407-20261128T112228Z/).

[mapper]: https://android.googlesource.com/platform/hardware/interfaces/+/5688f7eb1e117ed26e642a695de300b7683acb87/graphics/mapper/stable-c/include/android/hardware/graphics/mapper/IMapper.h
[handle]: https://android.googlesource.com/platform/system/core/+/68be0c2c0006a0740d0b1809abe4717308f90d15/libcutils/include/cutils/native_handle.h
[gralloc]: https://android.googlesource.com/platform/frameworks/native/+/2827a4a16b0340ecd07c2d5a6c89991799b362bb/libs/gralloc/types/Gralloc4.cpp
[drm-fourcc]: https://github.com/torvalds/linux/blob/v6.18/include/uapi/drm/drm_fourcc.h
