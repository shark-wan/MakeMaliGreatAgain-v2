# MediaCodec 硬件编码能力

现有 OPD2407 归档可用 `c2.mtk.hevc.encoder` 输出 HEVC Main。VP9 Profile 0 仍在 `vainfo` 中声明 `VAEntrypointEncSlice`，直到 MediaCodec 创建会话才失败。同一设备的 VP9 硬件解码已验证。能力过滤以 Android 的 codec 目录为准。HEVC 与 VP9 编码证据

候选补丁由两个构建脚本的 `MMGA_VA_ENCODER_CATALOG=1` 共同启用。Android daemon 保持 API 29 的最低构建目标，在 API 36+ 动态解析 CodecStore。daemon 启动时按 MIME 和 profile 枚举编码器，只把 `AMediaCodecType_HARDWARE_ACCELERATED` 当作硬件编码。编码会话按 MIME、profile 和尺寸重新筛选并用 canonical name 创建组件。原有 AVC SPS 检查保留，HEVC Main 与 VP9 Profile 0 在 CodecStore 路径显式传入对应 profile。NV12 输入、码率控制、实时资源和实际输出仍由会话验证。[Android NDK CodecStore](https://developer.android.com/ndk/reference/group/media) · [AOSP Android 16 实现](https://android.googlesource.com/platform/frameworks/av/+/android-16.0.0_r1/media/ndk/NdkMediaCodecStore.cpp)

Mesa 每个 VA display 使用已有控制 socket 查询一次。请求为 v3 的六字段握手，使用保留 codec ID，响应返回已知和已确认硬件两组 profile 位图。确认缺少硬编时，Mesa 从 profile、entrypoint 和 attributes 查询中去掉编码能力，并拒绝相应的 `vaCreateConfig`。daemon 在建立会话前也拒绝该编码 ID。旧 daemon 拒绝保留 ID；旧 Mesa 继续使用原有消息；数据帧和 SHM 协议沿用原有路径。

API 29–35、缺少 CodecStore 符号、目录为空、查询错误和通信失败时保留历史声明及会话行为。需要在 API 29–35 提供权威目录时，可以通过 Android Java `MediaCodecList(REGULAR_CODECS)` 读取 `MediaCodecInfo.isHardwareAccelerated()` 与 profile/level，并复用同一协议。单次创建、配置或启动失败都不能判定某个 profile 在设备上不存在。Vendor XML 只作为诊断证据。[Android SDK MediaCodecInfo](https://developer.android.com/reference/android/media/MediaCodecInfo#isHardwareAccelerated())

启用候选时，需要含 API 36 CodecStore 声明的 NDK 头。编译目标仍为 Android API 29。Clang 17 的 C11 模式支持官方头中 fixed underlying type 枚举所用的语法扩展。[Android NDK CodecStore 头](https://android.googlesource.com/platform/frameworks/av/+/android-16.0.0_r1/media/ndk/include/media/NdkMediaCodecStore.h)

OPD2407 上，合并版 daemon 结束会话后从 `main` 返回，`libmediandk.so` 的 CodecStore 静态 `std::vector<AMediaCodecInfo>` 析构触发 SIGABRT。Android 16 的 CodecStore 实现持有进程级静态容器，bionic `exit` 在 `_exit` 前运行 `__cxa_finalize`。实机回溯 · [CodecStore 源码](https://android.googlesource.com/platform/frameworks/av/+/android-16.0.0_r1/media/ndk/NdkMediaCodecStore.cpp#35) · [bionic exit](https://android.googlesource.com/platform/bionic/+/android-16.0.0_r1/libc/bionic/exit.cpp)

构建开关同时应用 [退出补丁](patches/termux-va-codecstore-shutdown.patch)。用过 CodecStore 的进程在关闭 listener、移除 socket、完成原有会话 drain 后刷新 stderr 并 `_exit`，保留原退出码。启动期间 `listen` 失败时也先清理 socket 和 listener。进程退出释放实例锁，API 29–35 等未调用 CodecStore 的路径按原方式返回。补丁适用本进程的析构故障，编码和解码的帧处理路径不受影响。

OPD2407 的旧版 daemon 在空闲监听与 AVC 硬编结束后均以 SIGABRT 134 退出，修复版均以 0 退出。两版都移除 socket，且 AVC 码流逐字节一致。实机退出对照

## 验收

1. 在新旧 Mesa 和 daemon 的四种组合上验证查询和初始化。覆盖旧 daemon 拒绝、空掩码、截断或不一致响应。用另一台有 VP9 硬编的设备验证 `VAProfileVP9Profile0:VAEntrypointEncSlice` 依然可用；软件编码器独占的 profile 不应触发该 entrypoint。
2. 在 OPD2407 上记录 daemon 的 `known`、`hardware` 位图和 `vainfo`。VP9 Profile 0 应保留 `VAEntrypointVLD`。显式调用 `vaCreateConfig(VAProfileVP9Profile0, VAEntrypointEncSlice)` 应返回 `VA_STATUS_ERROR_UNSUPPORTED_ENTRYPOINT`，且 daemon 不应创建 VP9 编码实例。
3. 继续用原有 720p/30 帧输入验证 AVC Main、AVC High、HEVC Main。每项记录 MediaCodec 组件名、`ffprobe` 输出 profile 和软件回读的 30 帧。比较四格式硬解的 NV12 逐帧哈希，覆盖抽象 socket SHM 和控制 socket SHM。记录 `vaInitialize` 能力查询耗时，并检查每个 VA display 只发一次查询。
4. 在编码资源耗尽或尺寸、码率不支持时验证单次失败。释放资源后重测并确认 `vainfo` 声明保持一致、可支持配置可以重新创建。
