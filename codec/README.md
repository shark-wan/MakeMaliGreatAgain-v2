# MediaCodec / VA-API findings (OPD2407)

This directory now has two distinct baselines:

1. A direct Android NDK MediaCodec probe that forces a component and checks
   timestamps and buffer layout.  It does **not** add a VA-API driver.
2. A standard Debian libva/FFmpeg test that reaches Android MediaCodec through
   the Termux:VA Unix socket, including hardware AVC decode and encode.

## 1. Direct MediaCodec AVC probe

- Device: OnePlus OPD2407 / MT6897, Android 16 (API 36), kernel
  `6.1.134-android14-11-o-gd252f36df142-dsext`, SELinux Permissive.
- Component: `c2.mtk.avc.decoder`.
- Input: one SPS + PPS CSD and five 96x96 AVC IDR access units.
- Input PTS (microseconds): 100000, 133333, 166666, 199999, 233332.
- Result: 5 picture outputs, each 13824 bytes (96*96*3/2), all five
  output PTS values matched exactly, plus one zero-byte EOS buffer.
- Output format: width=96, height=96, stride=96, slice-height=96,
  color-format=`0x13` (`COLOR_FormatYUV420Planar`, I420), crop
  `0,0-95,95`.
- Low-latency control component `c2.mtk.avc.decoder.lowlatency` passed the
  same checks.
- Each byte-buffer output is at least the I420 size and can be read from
  the CPU.  This probe does not obtain a DMA-BUF fd and does not establish a
  zero-copy MediaCodec output path.

## 2. Standard Debian VA-API through Termux:VA

The successful runtime validation is in
`evidence/vaapi-opd2407-20261125/README.md`.
It uses the existing ready daemon and does not restart it:

- AVC 96x96 decode: VA-API exit 0, five frames, PTS 0..4, `c2.mtk.avc.decoder`,
  memfd-SHM transport.
- AVC 1280x720 decode: VA-API exit 0, 30-frame client output, PTS 0..29,
  `c2.mtk.avc.decoder`, SHM.
- AVC Main encode: VA-API exit 0, 30 frames, `c2.mtk.avc.encoder`, SPS
  `profile_idc=77`.
- AVC High encode: VA-API exit 0, 30 frames, `c2.mtk.avc.encoder`, SPS
  `profile_idc=100`.
- AVC Constrained Baseline encode: MediaCodec returns an unconstrained
  Baseline SPS, which the daemon rejects; this is a real hardware-component
  limitation/validation failure, not a silent software fallback.

The client was forced to `TERMUX_VA_GPU_BACKEND=sw` with llvmpipe surfaces and
the DRM shim.  MediaCodec hardware decoding and encode are therefore proven;
Mali surface rendering and zero-copy PRIME are not.  MediaCodec output is
transported through memfd-SHM, then copied by the bridge into a retained
software-backed Gallium resource.  The installed driver also contains PRIME
code paths, but they were not exercised successfully here; no result in this
commit claims usable MediaCodec-to-Mesa PRIME import or synchronization.

The separate [OPD2407 Surface mapper run](surface/mapper-device-20261128.md)
identified five decode buffers as `NV12` with DRM modifier
`0x0900000000001000`. The pinned PanVK build has no handler for that exact
modifier, and the run did not exercise a nonnegative acquire fence. Keep the
tested SHM route as the fallback; do not relabel the buffer for PRIME2.

The stock GLES sampling run
read 20/20 expected grayscale samples from five decoder-owned AHBs without
mapping the input on the CPU. This opens a producer-side GPU conversion
path. The fenced AB24 handoff
then imported one real decoder-derived frame into Debian Zink for each of
the linear and ARM AFBC modifiers. The separate RGBA target stays on the
GPU up to the diagnostic readback. The five-frame reuse matrix
also passed with linear AB24 and EGL server waits in both directions.
AFBC passed with a Linux CPU wait on the Android producer fence; using an
EGL server wait there instead occasionally read stale data. These probes
do not prove a VA-API PRIME2 export or production latency.
See the [PRIME2 export contract](surface/prime2-interop.md) for the
separate layer, format and lifetime requirements of the client paths.

The direct YV12 handoff
imported all five original decoder DMA-BUFs as three linear R8 views in
Debian Zink on PanVK. All 20 Y/U/V samples matched. Android confirmed the
release sync_file had signaled before returning each MediaCodec output slot.
The 30-frame follow-up
verified 18 callback slot reuses, 120 exact samples and 30 active release
fences reaching successful completion. Each frame used a distinct DMA-BUF,
and all acquire snapshots were already signaled. VA-API PRIME2 export and
presentation remain separate acceptance steps.

### Reproduction

```sh
codec/scripts/run-vaapi-e2e.sh
codec/tests/test-vaapi-e2e-static.sh
```

`run-vaapi-e2e.sh` requires an already-running daemon and its socket.  It
tests five-frame 96x96 decode, 30-frame 720p decode, Main/High hardware encode,
and records the expected Baseline rejection.  See the evidence README for
exact environment and source pins.

## Source basis

The direct probe uses Android NDK API 29 (`AMediaCodec_createCodecByName`,
`AMediaCodec_getName`, `AMediaFormat_getInt32/getRect`) and was compiled with
the local NDK 29.0.13113456 sysroot plus ARM64 clang-19.  The VA-API route uses
Debian libva 2.22.0 and FFmpeg 7.1.5, Termux:VA source pin
`8b3bb8dc87c6f018817da731d5642c644a13d39d` (GPL-3.0), and the upstream-named
Mesa bridge branch `dev/adreno-main`.  No third-party source tree or binary is
copied into this commit; see the evidence README for the exact rechecked pins.
