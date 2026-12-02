# VA-API PRIME2 export contract

The five-frame AB24 probe proves a Mesa import of a separate RGBA AHB.
It does not export a VA surface and must not substitute RGBA memory for
an application's NV12 request. The exact format and layout govern the
consumer contract, independently of whether the DMA-BUF can be shared.

## Consumer paths reviewed

| Source | What the reviewed export path requires |
| --- | --- |
| FFmpeg 7.1.5, `vaapi_map_to_drm_esh` | Synchronizes readable surfaces, requests PRIME2 with separate layers, and copies each object and layer into `AVDRMFrameDescriptor`. The receiving filter or renderer still needs to support the exact layer formats and modifiers. |
| Firefox GTK, `GetVAAPISurfaceDescriptor` / `DMABufSurfaceYUV` | Exports read-only PRIME2 with separate layers, calls `vaSyncSurface`, then imports the per-plane objects through its YUV surface pool. Treat matching YUV layer formats and exact modifier imports, rather than an AB24-only test, as the gate for this path. |
| Chromium, `ExportVASurfaceAsNativePixmapDmaBuf` | Synchronizes then requests read-only PRIME2 with separate layers. The reviewed FourCC switch accepts NV12, P010, IMC3, and ARGB in this path, but not `VA_FOURCC_RGBA`, which would describe the tested RGBA/AB24 target. ARGB and RGBA must not be interchanged. |

Reviewed on November 28, 2026. Browser source snapshots are not claims
about either installed browser version or about a successful playback run.
Blob IDs record the exact source files:

- [FFmpeg n7.1.5 `libavutil/hwcontext_vaapi.c`](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavutil/hwcontext_vaapi.c): `95aa38d9d25e80061b5b8b34da57e2a5f214d7fe`.
- [Firefox `FFmpegVideoDecoder.cpp`](https://github.com/mozilla/gecko-dev/blob/master/dom/media/platforms/ffmpeg/FFmpegVideoDecoder.cpp): `031727a20c52eaaec7158f1d75773610ca6c2002`.
- [Firefox `DMABufSurface.cpp`](https://github.com/mozilla/gecko-dev/blob/master/widget/gtk/DMABufSurface.cpp): `030de348fe0c007e78e255dcee9c0c19279f8dd2`.
- [Chromium `vaapi_wrapper.cc`](https://github.com/chromium/chromium/blob/main/media/gpu/vaapi/vaapi_wrapper.cc): `dbb178838f967ecff4a0b5523c51e4646c7a55cb`.
- [libva 2.22.0 `va_drmcommon.h`](https://github.com/intel/libva/blob/2.22.0/va/va_drmcommon.h): definition of the PRIME2 descriptor and the separate/composed layer contract.

## Bridge behavior to preserve

- Keep the tested MediaCodec byte-buffer and SHM path available. The
  Termux:VA protocol reviewed at `c339000f6a8bbb3f3a6fa5d7165282215e68bf83`
  offers socket and SHM transfer modes; the AB24 probe's socket is not
  that protocol. A disabled or unnegotiated new transfer must not change
  these existing modes.
- For the first hardware PRIME2 playback candidate, prefer truthful
  NV12 for AVC. Derive each plane's DRM format, offset, pitch and object
  index from the producer metadata and verify the live object length.
  A separate-layer NV12 export has a single Y plane and a single
  interleaved chroma plane, each in its own layer. They may refer to
  the same DMA-BUF or to separate, individually verified objects.
  Honor composed exports only when that exact layout is supported.
  The decoder's current private NV12 modifier and the probed YU08
  allocation are not interchangeable with a compatible NV12 target.
- Exported object FDs are owned by the VA caller, while surface and
  buffer reuse remain the bridge's responsibility. PRIME2 itself has
  no acquire or release fence field. The bridge must make producer
  completion visible through VA surface synchronization and honor
  downstream access before reusing the buffer. Do not assume a caller
  closing an exported FD or returning from `vaSyncSurface` releases a
  GPU import. Internal frame-numbered fences are not a substitute for
  this external lifecycle.
- Validate the hardware path with a colored fixture and actual
  `VA_EXPORT_SURFACE_SEPARATE_LAYERS` requests before claiming Firefox
  or Chromium support. Keep hardware decoder selection, both chroma
  channels, PTS, object identity/lifetime and fallback use observable.
  Measure end-to-end latency with the diagnostic CPU readback removed.

The current AFBC EGL result
does not qualify for a default export path. The successful bounded
linear AB24 import is an RGBA interoperability baseline, not an NV12
implementation.

## First browser candidate: linear NV12

Use even coded and visible dimensions for the first candidate. Match
the whole-surface FourCC `VA_FOURCC_NV12`; for separate layers use Y
`DRM_FORMAT_R8` then interleaved U,V `DRM_FORMAT_GR88`, with one
plane each. For the first one-object implementation both planes
reference object 0, whose modifier must be `DRM_FORMAT_MOD_LINEAR`.
Check that both pitches cover the coded width in bytes and the last
rows end within the live object; the Y span must not overlap the UV
span. Use the real allocator layout, not the visible height to
compute the UV offset. A composed request, if implemented, returns
one `DRM_FORMAT_NV12` layer with these same two planes.

The software PRIME2 control is useful even when the hardware GPU
is on hold: it can validate VA client requests, returned descriptors,
FD ownership and byte-for-byte plane content without an EGL/Vulkan
context. It must not count as a GPU import or a browser playback pass.
Firefox and Chromium acceptance each require explicit hardware
decoder evidence and the PRIME2 import path, along with correct
visible dimensions, timing and color. A successful video element
alone does not detect silent fallback.

Build the color fixture on Kubuntu:

```bash
MMGA_FIXTURE_PATTERN=nv12-chroma-chart codec/scripts/generate-avc-fixture.sh /tmp/nv12-chart.h264
ffmpeg -v error -r 30 -i /tmp/nv12-chart.h264 -map 0:v:0 -c copy \
  -movflags +faststart /tmp/nv12-chart.mp4
set -o pipefail
ffmpeg -v error -i /tmp/nv12-chart.mp4 -map 0:v:0 -pix_fmt nv12 -f rawvideo - |
  python3 codec/scripts/verify-nv12-chart.py
```

The 1280x720 limited-range BT.709 chart rotates four different Y/U/V
triples over 30 frames. The checker uses the center of each quadrant:
120 triple checks, sensitive to a swapped UV order or stale frames.
It expects a tightly packed NV12 dump. It does not inspect DRM metadata,
replace the client PTS trace, or constitute a latency measurement.

Kubuntu FFmpeg `8.0.1-3ubuntu2` passed 30 frames and 120 Y/U/V triples;
all 30 MP4 PTS were distinct and monotonic (0 through 0.966667 s).
The verifier rejected the NV21 version at the first sample and rejected
a truncated dump. The generated gray fixture remained byte-identical.
The tested, untracked H.264 and MP4 files are staged with their
`SHA256SUMS` on the Debian host at
`/root/mmga-sessions/nv12-chroma-chart-20261128/`.

## Planar decoder DMA-BUF and consumer plane order

The 128×128 block-model handoff
passed on the original linear decoder object without a bridge pixel copy.
This sample supports separate R8 views with Y/V/U offsets `0/16384/20480`
and pitches `128/64/64`. A PRIME2 producer can describe those views in
Y/V/U order for `VA_FOURCC_YV12`, or test a logical `VA_FOURCC_I420`
surface with Y/U/V layer references `0/20480/16384` into the same object.
Both descriptors need their own matching composed-layer handling if
advertised. `VA_FOURCC_IMC3` requires equal pitches, which this sample does
not have. [libva 2.22.0 format definitions](https://github.com/intel/libva/blob/2.22.0/va/va.h)

| Consumer source | Consequence for the same planar object |
| --- | --- |
| FFmpeg n7.1.5 | `vaapi_map_to_drm_esh` copies the separate layers in the descriptor's order and retains a reference to the source frame. The DRM-to-VA and legacy translation table has no YV12 entry. This supports testing direct export first with a consumer that understands its plane order. |
| MPV 0.40.0 | `hwdec_vaapi` explicitly swaps the two texture views for `VA_FOURCC_YV12` after import. A color chart through `--hwdec=vaapi` can check whether the selected interop and renderer accept the views. [Source](https://github.com/mpv-player/mpv/blob/v0.40.0/video/out/hwdec/hwdec_vaapi.c) |
| Firefox 153.7.0 ESR | The GTK importer preserves descriptor layer order. WebRender maps layer indices 0, 1 and 2 to Y, Cb and Cr, while `GetFormat()` maps both `VA_FOURCC_YV12` and `VA_FOURCC_I420` to `YUV420`. This code path would swap chroma for a standard YV12 descriptor. A separate-layer I420 view uses the existing Y/Cb/Cr order. |
| Chromium reviewed snapshot | `ExportVASurfaceAsNativePixmapDmaBufUnwrapped` rejects YV12 and I420 despite having a `kYV12` shared-image format for its separate IMC3 path. A zero-copy planar client requires explicit support in this exporter. Truthful NV12 via GPU chroma interleave is a common-format alternative and requires an additional GPU operation. |

The Firefox plane-order audit uses the local `firefox-153.7.0esr.source.tar.xz`
pin from the RDD acceptance.
The checked blobs are `widget/gtk/DMABufSurface.cpp` at `4f88f0c2472ce28ac97493765dfb63ca091cd5e2`,
`gfx/layers/opengl/DMABUFTextureHostOGL.cpp` at `13a124b5fe43da05a7b298cbc3f53107565a1893`,
`gfx/webrender_bindings/RenderDMABUFTextureHost.cpp` at `d878f91af1d27d4481b80a821f831efeaeb91520`,
and `gfx/wr/webrender/res/yuv.glsl` at `9fcf9f7b83c2f514443b8386c49baa977619077e`.
The MPV check uses `video/out/hwdec/hwdec_vaapi.c` at
`45ecd53883ee2d7599f2132ec2b7a44bf9d2d48e`.
The Chromium and FFmpeg blob IDs match the source pins above.

PRIME2 carries object FDs and layout only. The offscreen test's custom
release message cannot be assumed for browsers or MPV. A VA surface
lifetime alone does not establish completion of an external GPU import.
An implementation must verify downstream ownership and synchronization
with the real clients before reusing decoder storage. Retain the working
SHM path when a client or candidate layout cannot meet this contract.

## Opt-in YV12 PRIME2 handoff

The `--prime2` diagnostic adds a VA external import and separate-layer
export to the existing 128×128 MediaCodec handoff. Java checks that the
per-frame output crop covers the reported HardwareBuffer dimensions. The
mapper checks those dimensions against the linear YV12 plane geometry and
requires the 128×128 fixture before sending a verified crop tag.
Libva imports one object with three R8 layers ordered Y/V/U. The receiver
checks the export's live DMA-BUF identity and size together with all layer
formats, object indices, pitches and offsets. It then destroys the VA
surface, closes the received FD and imports only the distinct, validated
export FD into Zink/PanVK. The VA step uses the isolated Termux:VA softpipe
backend for external object import and export.

The socket retains the existing acquire and release sync_file exchange.
The mapper acknowledges Java after the consumer's release fence signals.
`MMGA_YV12_PROBE_BACKPRESSURE=1` delays the first release reply for 150 ms
and checks that another packet did not arrive during the delay. This
exercise covers one outstanding frame in the diagnostic protocol. The
production Termux:VA decoder transport and application synchronization
require separate verification.

### Kubuntu control

Use the Debian ARM64 sysroot and the isolated Termux:VA Mesa candidate.
`va_lib` denotes the directory containing `dri/termuxva_drv_video.so`.
On Kubuntu the Python launcher makes a native udmabuf allocation and
passes the FD into the ARM64 process under QEMU.

```bash
out=$(mktemp -d)
aarch64-linux-gnu-gcc --sysroot="$sysroot" -isystem "$sysroot/usr/include/libdrm" \
  -O2 -Wall -Wextra -Werror -std=c11 \
  codec/surface/{probe-yv12-prime2,block-model-yv12,yv12-prime2}.c \
  -o "$out/probe-yv12-prime2" -lva -lva-drm
python3 codec/surface/run-yv12-prime2-control.py \
  "$out/probe-yv12-prime2" "$sysroot" "$va_lib" /dev/dri/renderD128
```

On November 29, 2026 this passed 21 exports on libva 1.22 and the isolated
softpipe driver built from `07cd3a1148a88aa8b939c48ddab5fb2fb03c2b94`.
Each returned FD held the same 28,672-byte DMA-BUF with `0/16384/20480`
offsets and `128/64/64` pitches. Y/V/U values `27/183/91` matched at the
first and last active bytes of the planes. The FD count held at six after
each iteration and after rejecting five records with missing crop proof,
overlap, insufficient pitch, a false byte length or a false inode. The
last export also passed after the source FD and VA display were closed.

### OPD2407 handoff

Build the Android artifacts with `build-block-model-probe.sh` and cross-link
the Linux importer on Kubuntu. Use the runner and the boot, container,
helper and PanVK hashes described in the
30-frame GPU handoff.

```bash
aarch64-linux-gnu-gcc --sysroot="$sysroot" -isystem "$sysroot/usr/include/libdrm" \
  -O2 -Wall -Wextra -Werror -std=c11 \
  codec/surface/{import-yv12,ab24-handoff,ab24-egl-fence,block-model-yv12,yv12-prime2}.c \
  -o "$out/import-yv12" -lEGL -lGLESv2 -lva -lva-drm
MMGA_YV12_PRIME2=1 MMGA_YV12_PROBE_BACKPRESSURE=1 \
  MMGA_YV12_RETIRE_BEFORE_REPLY=1 MMGA_YV12_FRAMES=30 \
  MMGA_YV12_VA_LIBDIR="$container_va_lib" codec/surface/run-yv12-handoff.sh \
  "$jar" "$jni" "$worker" "$out/import-yv12" "$chart" "$evidence"
```

`container_va_lib` contains the isolated VA driver and its
`libtva_drm_shim_wayland.so`. Run without `MMGA_YV12_PRIME2` and
`MMGA_YV12_PROBE_BACKPRESSURE` to check the original raw DMA-BUF handoff.

The OPD2407 results
cover the 30-frame PRIME2 and raw handoffs and rejection of a 126×128
visible crop backed by 128×128 planes.

### Opt-in 126×128 fixture

Set `MMGA_YV12_FIXTURE_RIGHT_CROP=1` with `MMGA_YV12_PRIME2=1` and
`MMGA_YV12_FRAMES=30` to run the reviewed right-cropped AVC chart.
The runner verifies the fixture SHA-256 both locally and after staging.
Its SPS crops two luma columns off the right of a progressive 128×128
image and establishes an origin of `0,0`. Frame-by-frame MediaCodec
crop validation still applies to the 126×128 HardwareBuffer.

The mapper reads the physical dimensions from gralloc `PLANE_LAYOUTS`
and checks allocation bounds before projecting the crop into each
plane. At the established origin the 126×128 Y and 63×64 V/U views keep
the real pitches and offsets. On OPD2407, gralloc `CROP` reports an
exclusive right edge of 126 for Y and a full physical width of 64 for
both chroma planes. The fixture accepts that specific metadata when
both chroma rectangles match their full physical planes. It also
accepts exact per-plane crops, all three default full-plane
rectangles or a mapper `UNSUPPORTED` status. It rejects conflicting
metadata. Unknown origin, odd 4:2:0 coordinates and out-of-bounds
views remain outside the supported fixture.

The 126×128 OPD2407 run
records the device's raw crop metadata, reference samples, PTS, exact
FD identity and release order. The regular PRIME2 probe still rejects
the cropped input. Run the Kubuntu control with
`--planes "$out/cropped-plane-layouts.bin"` to check the crop
projection, exported descriptor and visible boundary against the
captured plane geometry.
