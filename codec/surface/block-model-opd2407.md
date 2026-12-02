# OPD2407 MediaCodec block-model layout probe

The [Surface capture](mapper-device-20261128.md) returned `NV12` with modifier
`0x0900000000001000`. The block-model probe checks whether MediaCodec can
return a different decoder-owned allocation when configured without a Surface.
It uses `c2.mtk.avc.decoder`, holds each codec output slot through mapper
inspection, then closes the HardwareBuffer before releasing the slot.

The November 29, 2026 device runs
reported linear `YV12` in all five frames for each of the default,
semiplanar and flexible YUV color requests. The same single DMA-BUF carries
Y, V and U. The output `MediaFormat` color value varied with the request
while the actual mapper layout stayed the same.

The default-color pixel check
read the visible Y, V and U bytes from the same DMA-BUF and matched 69,120
bytes against FFmpeg's software decode.

## Layout evidence

- The OPD2407 `mapper.mediatek.so` with SHA-256
  `184f340cf3557dcb544e3a870004272c44a789436d94fdf05110adb0c8393069`
  exposes `drm_modifier_from_handle` at `0x20130`. The instructions at
  `0x20168`–`0x20174` construct `0x0900000000001000` for private flag bit
  19 when bits 16–18 are clear. The bit 16 branch produces an ARM AFBC
  modifier with vendor byte `0x08` at `0x2025c`. Reproduce with
  `aarch64-linux-gnu-objdump -d --start-address=0x20130 --stop-address=0x20348 mapper.mediatek.so`.
- OnePlusOSS MT6897 modules at `76792af3e1fefabd34be6dd684bfc9facc4d5b17`
  list separate `MT21CS`, `MT21CSA`, `NV12_AFBC` and `NV12_HYFBC` formats in
  `mtk-v4l2-vcodec.h`. The VCP driver's `SET_PARAM_UFO_MODE` case directly
  breaks, and `mtk_vcodec_dec.c` assigns `vdec_bs_frame` during DMA-BUF
  attachment. The observed modifier's tile or compression layout remains
  unidentified. Chromium `139.0.7258.154` defines its MT21 software
  decompressor for MT8173. [OnePlusOSS modules][mtk] · [Chromium source][mt21]
- Mesa `5a07217f034b3e50d8c7c7794f97a2df1742613b` rejects multi-planar
  AFBC in `panvk_image_can_use_mod`. The observed `YU08` allocation
  uses one memory plane and ARM AFBC `0x0800000000000141`. The pinned
  PanVK build has no Vulkan mapping for that packed YUV420 format and does
  not advertise that modifier. The Gallium compute detile implementation
  handles the separate `DRM_FORMAT_MOD_MTK_16L_32S_TILE` layout. A separate
  NV12 VA-API descriptor requires `R8` luma and `GR88` chroma imports.
  [PanVK image source][panvk] · [Gallium modifier conversion][detile] · [PRIME2 requirements](prime2-interop.md)

## Block-model reproduction

AOSP `android-16.0.0_r1` selects `GraphicOutputBuffers` for graphical
block-model output and requests `C2MemoryUsage::CPU_READ` when the output
Surface is absent. JNI wraps the Codec2 graphic block by cloning its gralloc
handle into the Java HardwareBuffer. The CPU-readable usage is negotiated
with the codec. The device determines the resulting FourCC and modifier.
[AOSP Codec2 output setup][ccodec] · [AOSP MediaCodec JNI][jni]

## GPU access boundary

The probe configures a null Surface and calls the native decoder through
MediaCodec. Its JNI library depends on `libandroid.so`, `libdl.so`, and
`libc.so`. It transfers the HardwareBuffer over an inherited private Unix
socket to a native process. The worker checks that the HardwareBuffer ID
survived transfer, checks the live DMA-BUF FD, reads mapper metadata, and
releases the received handle before acknowledging the frame. The Java
probe holds the assigned decoder slot through this acknowledgement. It
creates no EGL or Vulkan context and never calls a HardwareBuffer pixel lock.

Codec2 still uses a gralloc output pool and the vendor decoder service.
In the pinned OPD2407 mapper, `import_buffer` duplicates the three handle
FDs and maps the third FD at `0x15a5c`. The previous Surface trace identifies
that FD as `gralloc_shared_memory`. `free_buffer` calls `ge_release` and
unmaps the metadata. The only direct `ioctl` call found in the mapper text
is in `allocator_allocate` at `0x1adfc`. The mapper also links `libged.so`,
`libgpud.so`, and `libgralloc_extra.so`. The offline review covers the
probe and its available mapper binary. It leaves Mali device access by the
vendor decoder, allocator and transitive libraries unverified.

## Build and run

On Kubuntu, with `ANDROID_SDK_ROOT` pointing to API 36 and build-tools
36.0.0, `ANDROID_NDK_HOME` pointing to NDK r27d and `MMGA_MAPPER_HEADERS_DIR`
pointing to the [pinned mapper headers](mapper-device-20261128.md#reproduction):

```sh
work=$(mktemp -d)
codec/surface/build-block-model-probe.sh "$work/probe"
codec/scripts/generate-avc-fixture.sh "$work/fixture.h264"
ffmpeg -v error -r 30 -i "$work/fixture.h264" -map 0:v:0 -c:v copy "$work/fixture.mp4"
```

The Kubuntu build passed the strict Java and C checks and produced ARM64
JNI and native worker ELFs with 16 KiB segment alignment. The generated
MP4 contains five 96×96 AVC frames with no B frames. On the reserved
OPD2407 boot, select one color request per run:

```sh
ANDROID_SERIAL=SERIAL MMGA_BLOCK_BOOT_ID=BOOT_ID \
  codec/surface/run-block-model-probe.sh "$work/probe/block-model-probe.jar" \
  "$work/probe/libmmga_block_model_probe.so" "$work/probe/block-model-mapper" \
  "$work/fixture.mp4" "$work/run-default"
```

The launcher records the command, boot IDs, input hashes, exit status,
kernel logs, fault matches, and decoded mapper records. It installs no
package and removes the staged inputs and their unique directory on
exit. The exact device command, with `run` set to the staging directory, is:

```sh
CLASSPATH="$run/probe.jar" timeout -k 2s 25s \
  /system/bin/app_process64 /system/bin org.mmga.codec.BlockModelProbe \
  "$run/probe.so" "$run/mapper-worker" "$run/fixture.mp4" c2.mtk.avc.decoder 0 5
```

Compare color requests `0` (omitted), `0x7f420888` (flexible YUV420) and `21`
(`COLOR_FormatYUV420SemiPlanar`) in separate invocations with
`MMGA_BLOCK_COLOR`. The same Java entry point accepts `vendor
c2.mtk.avc.decoder` to enumerate supported vendor parameters before output
configuration. The in-process mapper experiment
stopped at frame 1 when ART refused to load a vendor loader dependency.
The worker starts as a standalone ARM64 executable and loads the mapper
before the Java probe starts decoding. To decode an individual log, run
`codec/surface/decode-mapper-log.py LOG`.

Require `component=c2.mtk.avc.decoder`, `hardware=true`, five output PTS
matching the five unique input timestamps, a live DMA-BUF and all four
mapper fields for each frame, then `BLOCK_MODEL_RESULT=PASS submitted=5
inspected=5 eos=1`. This validates metadata and decoder output ownership
for the run.

## Optional YV12 pixel check

Produce the packed `yuv420p` reference on Kubuntu from the same MP4.

```sh
ffmpeg -v error -nostdin -threads 1 -c:v h264 -i "$work/fixture.mp4" \
  -map 0:v:0 -pix_fmt yuv420p -fps_mode passthrough -f rawvideo "$work/reference.yuv"
ANDROID_SERIAL=SERIAL MMGA_BLOCK_BOOT_ID=BOOT_ID \
  MMGA_BLOCK_YUV_REFERENCE="$work/reference.yuv" \
  codec/surface/run-block-model-probe.sh "$work/probe/block-model-probe.jar" \
  "$work/probe/libmmga_block_model_probe.so" "$work/probe/block-model-mapper" \
  "$work/fixture.mp4" "$work/run-yv12-pixels"
```

The check requires one linear YV12 DMA-BUF with three non-overlapping
8-bit planes and even dimensions. It derives the visible row spans from
mapper offsets and pitches. It waits for implicit writer fences
with `poll(POLLIN)` and uses `DMA_BUF_IOCTL_SYNC` before and after reading
the read-only mapping. The Java caller holds the output slot until the
worker acknowledges that it has finished comparing the pixels. The
reference must follow the fixture's presentation order. The cache ioctl
does not establish explicit GPU ownership or signal a consumer fence.
[Linux DMA-BUF documentation][dma-buf]

## DMA-BUF storage lifetime

The 30-frame handoff
observed 12 MediaCodec callback indices and 30 distinct DMA-BUF `(dev, ino)`
pairs. AOSP `android-16.0.0_r1` assigns a free `FlexBuffersImpl` slot to each
new client wrapper. `JMediaCodec::getOutputFrame` clones the gralloc handle
into a new `GraphicBuffer`. Use the DMA-BUF identity to track backing objects
across callbacks. [Codec2 slot handling][slots] · [MediaCodec JNI][jni]

For graphical output without a Surface, AOSP starts with the `GRALLOC`
allocator and can accept a component override. The default pool-mask value
enables `ION` and `BUFFERQUEUE`. An excluded allocator or failed pool creation
can lead to `BASIC_GRAPHIC` (pool ID 1), whose `fetchGraphicBlock` calls
`newGraphicAllocation` on each fetch. The device's Codec2 logs can establish
which pool it configured. [Codec2 pool selection][ccodec] · [Default mask][c2store]
· [Basic pool ID][poolid] · [Basic pool implementation][c2buffer]

The OPD2407 storage controls
each produced 30 distinct linear YV12 DMA-BUFs, including in the metadata-only
run. All 60 matching sysfs entries were absent in the post-exit snapshots. The device's
pool-mask property was unset and the collected Codec2 logs omitted the pool ID.

Run the same 30-frame fixture in two modes using the
handoff build and chart.

```sh
MMGA_BLOCK_STORAGE_TRACE=1 MMGA_BLOCK_FRAMES=30 \
  codec/surface/run-block-model-probe.sh "$probe_jar" "$probe_so" "$mapper" \
  "$chart" "$work/metadata-only"
MMGA_BLOCK_STORAGE_TRACE=1 MMGA_YV12_FRAMES=30 MMGA_YV12_RETIRE_BEFORE_REPLY=1 \
  codec/surface/run-yv12-handoff.sh "$probe_jar" "$probe_so" "$mapper" \
  "$importer" "$chart" "$work/retire-before-reply"
```

Use the existing reserved-device and isolated-container environment variables.
Leave `MMGA_BLOCK_YUV_REFERENCE` unset for the metadata control. For the GPU
control, Linux completes the sample readback, deletes the input textures,
destroys their EGLImages and closes the DMA-BUF FD before transferring the
release sync_file. Android then waits for the fence and releases its handles
and slot. The readback synchronizes the draw for this diagnostic.

`codec2.log` records PID-scoped Codec2 messages. `storage.txt` records the
configured property and the sysfs state of each inode after the Android
probe exits. The worker records `live=yes` when the matching sysfs entry is
readable during ownership. An inode observed live and then absent shows
that its exported DMA-BUF object was released by the second observation.
An unavailable live entry leaves that inode's release unobserved.

### Retained FD after the decoder slot is returned

Use the 30-frame YV12 chart and a packed FFmpeg reference with distinct pixel
content in every frame. The worker checks the first three frames while their
slots are held and duplicates exactly those three DMA-BUF FDs. The worker
releases its `AHardwareBuffer` references and unmaps the inputs before
acknowledging each inspected frame. Java closes its handle and immediately
returns each slot while the duplicate remains open in the worker. The worker
re-reads the retained FDs after output EOS before `codec.stop()`, and again
after `codec.release()`. Each read checks every visible Y/V/U byte against the
software reference for the original frame.

```sh
ffmpeg -v error -nostdin -threads 1 -c:v h264 -i "$chart" \
  -map 0:v:0 -pix_fmt yuv420p -fps_mode passthrough -f rawvideo "$work/reference.yuv"
MMGA_BLOCK_RETAIN_YV12=1 MMGA_BLOCK_STORAGE_TRACE=1 MMGA_BLOCK_FRAMES=30 \
  MMGA_BLOCK_YUV_REFERENCE="$work/reference.yuv" \
  codec/surface/run-block-model-probe.sh "$probe_jar" "$probe_so" "$mapper" \
  "$chart" "$work/retained-yv12"
```

The launcher requires at least one callback reuse of each retained frame's
slot index after all three FDs have been held and detects any later output
with a retained DMA-BUF identity. `retained.txt` counts codec inputs
submitted after all three slots were returned, additional outputs, their
distinct object count, the held object bytes and exact Y/V/U byte counts at
each checkpoint. The readback
checks this fixture and decoder configuration. Browser ownership and
production timing require separate measurements. The OPD2407 retained-FD run
submitted 15 new inputs after all three slots were returned. Each held
slot was reused twice, with zero retained-object aliases and zero byte
mismatches across all three checkpoints.

## Candidate acceptance and isolation

- For linear `YV12`, validate the actual Y, V and U row ranges before
  importing the three planes as `R8` layers over one DMA-BUF. Verify the
  U/V assignment with the [BT.709 chart](prime2-interop.md#first-browser-candidate-linear-nv12),
  compare the output with a reference decode and keep the decoder slot
  until the consumer is finished. Verify producer completion and consumer
  release across slot reuse. Any required conversion to NV12 adds a pass
  and needs its own latency measurement.
- For linear `NV12`, match the mapper plane offsets, pitches and allocation
  size to live DMA-BUF object bounds. Verify the `R8` and `GR88` layer
  imports and their Y/U/V content with the [BT.709 chart](prime2-interop.md#first-browser-candidate-linear-nv12).
  Keep the decoder slot until its Linux consumer is finished. Verify
  producer completion and consumer release during reuse, as the Java
  `OutputFrame` interface exposes no acquire fence and the PRIME2
  descriptor cannot carry a release fence.
- For a private modifier, keep the exact values and use only a consumer
  proven to implement that layout. A separate GPU conversion target needs
  its own NV12 format, modifier, chroma and fence evidence. Classify the
  conversion as an additional GPU pass when measuring the path. The
  existing SHM decode remains the verified fallback.
- The native Surface probe's `--mapper-control` exercises allocation and
  mapper queries without starting a decoder. The block-model worker moves
  the explicit probe queries outside ART. The framework's gralloc import
  and vendor codec allocation continue in their original processes.

[mtk]: https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/tree/76792af3e1fefabd34be6dd684bfc9facc4d5b17/vendor/mediatek/kernel_modules
[mt21]: https://chromium.googlesource.com/chromium/src/+/refs/tags/139.0.7258.154/media/gpu/v4l2/mt21/mt21_decompressor.h
[panvk]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/5a07217f034b3e50d8c7c7794f97a2df1742613b/src/panfrost/vulkan/panvk_image.c
[detile]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/5a07217f034b3e50d8c7c7794f97a2df1742613b/src/gallium/drivers/panfrost/pan_mod_conv_cso.c
[ccodec]: https://android.googlesource.com/platform/frameworks/av/+/refs/tags/android-16.0.0_r1/media/codec2/sfplugin/CCodecBufferChannel.cpp
[slots]: https://android.googlesource.com/platform/frameworks/av/+/refs/tags/android-16.0.0_r1/media/codec2/sfplugin/CCodecBuffers.cpp
[c2store]: https://android.googlesource.com/platform/frameworks/av/+/refs/tags/android-16.0.0_r1/media/codec2/vndk/C2Store.cpp
[c2buffer]: https://android.googlesource.com/platform/frameworks/av/+/refs/tags/android-16.0.0_r1/media/codec2/vndk/C2Buffer.cpp
[poolid]: https://android.googlesource.com/platform/frameworks/av/+/refs/tags/android-16.0.0_r1/media/codec2/core/include/C2Buffer.h
[jni]: https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/media/jni/android_media_MediaCodec.cpp
[dma-buf]: https://docs.kernel.org/driver-api/dma-buf.html
