# Anland display performance: SurfaceFlinger layer measurement

The default-import device test
proves that alternating GLES and Vulkan content reaches the screen. It does
not measure frame pacing or latency. Anland's consumer uses a SurfaceView;
[Perfetto's FrameTimeline documentation](https://perfetto.dev/docs/data-sources/frametimeline)
explicitly excludes SurfaceView. Do not treat missing app slices as
zero latency or infer timing from the unrelated activity layer.

Use actual presents for the buffer-carrying layer, not just the activity
name. For Anland this is the SurfaceView BLAST layer; VkCube's NativeActivity
can present via a direct window layer instead. While the workload is visibly
active in an exclusive test window, identify the exact layer in
`adb shell dumpsys SurfaceFlinger --list` and read
`dumpsys SurfaceFlinger --latency '<exact layer name>'`. Extract the actual
name rather than passing the ROM's `RequestedLayerState{...}` wrapper.
Save one dump per trial. Do not concatenate ring snapshots or clear global
history. Start each trial with a new surface, capture once in the
steady-state window, and retain the selected layer name, workload, device
boot ID, refresh mode and actual drawable sizes. Empty/all-pending dumps do
not support a performance claim. Confirm the ROM returns the AOSP layout
before interpreting results. On AOSP Android 16, the
[header](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/services/surfaceflinger/SurfaceFlinger.cpp)
is the scheduler's pacesetter vsync period, not a direct measurement of the
panel's scanout.

The [AOSP frame tracker](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/services/surfaceflinger/FrameTracker.cpp)
prints desired, actual and ready times in that order. The
[layer path](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/services/surfaceflinger/Layer.cpp)
can substitute desired time when no ready fence is available. The text
format does not identify that substitution, so rows where ready equals
desired are counted separately and excluded from ready percentiles. That
conservative filter can also exclude a genuine timestamp collision; check
`ready_samples` and `ready_equals_desired` before comparing trials. Empty
ready samples give `NA`. Ready-to-present is a SurfaceFlinger-side
observation, not producer submission-to-display, physical scanout or
touch-to-photon. The summarizer
reports frame-to-frame actual present intervals separately from signed
actual-minus-desired and nonnegative ready-to-present intervals. It drops
unresolved presents, counts duplicates, and refuses out-of-order data.

```sh
python3 scripts/summarize-surfaceflinger-latency.py \
    android-native.layer-latency.txt anland.layer-latency.txt
```

## Same-source Vulkan workload

The [Kubuntu ARM64 build script](../perf/display/build-vkcube-arm64.sh) uses
the `v1.4.328` checkouts of
[Khronos Vulkan-Tools](https://github.com/KhronosGroup/Vulkan-Tools/blob/d643b80d6ba8c191bc289fdda52867c3bb3c190b/BUILD.md)
and Vulkan-Headers. Both targets use the same embedded shaders. The probe
patch logs the actual swapchain extent, present mode, color format, color
space and image count; it adds Wayland fullscreen and honors the frame
limit on Android. Both clients accept `--rgba8` and `--min-images`. The
image-count option sets the requested minimum, not the returned count.
The standalone `org.mmga.displayprobe` APK requires API 31 or newer and
requests no permissions. Its test activity requires the caller to hold
`DUMP`.

Build on Kubuntu with an AArch64 GNU toolchain, a Wayland development prefix,
a compatible host `wayland-scanner`, wayland-protocols, a JDK, Android NDK r27d
(27.3.13750724), and SDK platform 36 and build-tools 36.0.0. Set
`ANDROID_NDK_HOME`, `ANDROID_SDK_ROOT`, `WAYLAND_PREFIX`,
`MMGA_VKCUBE_KEYSTORE` and `MMGA_VKCUBE_KEYSTORE_PASS`. Use a disposable
test-only keystore, not a release key. The output directory must not exist.

```sh
perf/display/build-vkcube-arm64.sh /path/to/Vulkan-Tools /path/to/Vulkan-Headers /path/to/new-output
```

Use FIFO mode (`2`) and a finite frame count on both surfaces. After explicit
device handoff and a clean boot/fault baseline, start the Android APK with:

```sh
adb shell 'am start -W -n org.mmga.displayprobe/.DisplayProbeActivity --es args "--present_mode 2 --rgba8 --min-images 5 --c 360"'
```

For Debian, use the candidate's normal PanVK environment from inside the KDE
Wayland session, with an outer timeout as a second stop condition:

```sh
timeout 15s ./vkcube-debian-arm64 --wsi wayland --fullscreen --present_mode 2 --rgba8 --min-images 5 --c 360
```

Capture the actual buffer-carrying layer while each workload is running.
Match logged drawable sizes and observed display refresh modes when possible.
Check swapchain format and image count and report any differences explicitly.
The dimensions of an Android Activity, the final Anland consumer layer, and
the client Vulkan swapchain are not interchangeable. Alternate trials,
preserve raw dumps, and stop on a changed boot ID or a new GPU fault. Remove
only the probe APK installed for the batch when cleaning up.

For Android-only mode diagnosis, `--refresh-hz` in the VkCube arguments
sends a [per-surface NDK hint](https://developer.android.com/ndk/reference/group/a-native-window).
It defaults to seamless changes; adding `--allow-refresh-transition`
permits brief blanking and is only suitable for an exclusive test. As a
separate control, use the activity extra `--ei preferred_display_hz 50`
to select a matching-resolution window mode. Neither is a mode lock or
changes global settings. Do not combine the controls when diagnosing their
effects. Use the actual SurfaceFlinger mode as the result.

For full-path latency, add a same-frame producer marker and correlate it
with the layer's actual present; these ring statistics alone cannot do that.

The parser was checked with synthetic ring dumps. The Kubuntu build produced
both ARM64 targets; APK signing and 16 KiB alignment passed, and QEMU ran the
Debian binary's help path without opening a GPU. The first
OPD2407 run matched
the explicit swapchain parameters, but observed 60 Hz native and 50 Hz
Anland. It validates capture and rendering, not equal-refresh performance.
The native-only follow-up in the same evidence directory records two
unsuccessful attempts to change Android's active 60 Hz mode to 50 Hz.
