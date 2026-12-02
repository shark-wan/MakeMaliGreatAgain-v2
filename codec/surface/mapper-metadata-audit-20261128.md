# OPD2407 MediaCodec buffer metadata entry points

Read-only audit on 2026-11-28. No codec, mapper or GPU process was launched.
It follows the [AImageReader results](README.md): the MediaCodec output
has an MTK private AHardwareBuffer format and one identified video
dma-buf; that does not yet identify a Linux plane layout.
The later [device metadata run](mapper-device-20261128.md) established
the actual mapper results, but not a working Linux import.

## Android observations

- `/vendor/etc/vintf/manifest.xml` declares HIDL
  `android.hardware.graphics.mapper@4.0::IMapper/default` with
  32/64-bit passthrough transport.
- `/vendor/lib64/hw/mapper.mediatek.so` resolves to the MT6897 mapper.
  Its dynamic symbols also contain `AIMapper_loadIMapper` and
  `ANDROID_HAL_MAPPER_VERSION`, the Stable-C entry points. The HIDL
  declaration and ELF exports are separate facts; neither proves that a
  test process can initialize either route or import a codec buffer.
- Android `libnativewindow.so` exports
  `AHardwareBuffer_getNativeHandle`. Android `libui.so` exports
  `GraphicBufferMapper::getPixelFormatFourCC`, `getPixelFormatModifier`,
  `getAllocationSize` and `getPlaneLayouts`. The last API has a C++
  vector parameter; prefer typed platform headers rather than recreating
  its ABI via symbol mangling. These are host-only diagnostics, not
  portable NDK or Debian application dependencies.

| Android file | SHA-256 |
|---|---|
| `/vendor/lib64/hw/mt6897/mapper.mediatek.so` | `184f340cf3557dcb544e3a870004272c44a789436d94fdf05110adb0c8393069` |
| `/system/lib64/libui.so` | `b5d5052d4cf2c3ca0a698dc44e7809255948258c6df835163db2b821b34eb83f` |
| `/system/lib64/libnativewindow.so` | `1de29b63082dd1a1679889684cbe9ede51485b108bc2036abbe68288b6f0ccd7` |

The AOSP [Stable-C mapper header][mapper-header] defines
`getStandardMetadata` and permits metadata to change between frames.
For a diagnostic run, query each AImage after the acquire fence passes
the existing validation. Record the result of each metadata call and
preserve a failed loader/import/metadata query as a failure boundary;
do not silently substitute an inferred layout.

Before emitting a VA DRM PRIME2 descriptor, validate FourCC, modifier,
dimensions, allocation size, plane offsets and pitches, the actual
plane-to-dma-buf object mapping, and decoder image lifetime. Then prove
an import, correct pixels, and a real fence/lifetime transition. Retain
the byte-buffer fallback until a consumer proves those conditions.

[mapper-header]: https://android.googlesource.com/platform/hardware/interfaces/+/5688f7eb1e117ed26e642a695de300b7683acb87/graphics/mapper/stable-c/include/android/hardware/graphics/mapper/IMapper.h
