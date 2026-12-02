# VA-API 10-bit 解码边界

2026 年 11 月 29 日在 Kubuntu 上使用 QEMU ARM64、Debian 13 libva 1.22
和实际 `-6` 包的 Termux:VA DSO 核对 VLD。DSO 的 SHA-256
`aa26118aff7fc0ce4d596efac774b3f57ced1e886b166a93f21e53f895a3e41b`
与已上机包一致。
VA 查询结果 ·
OPD2407 包哈希

| 码流 | `-6` 的配置与 FFmpeg 7.1.5 控制 |
| --- | --- |
| HEVC Main 10 | `VAProfileHEVCMain10` 不在列表。创建 VLD 返回 `VA_STATUS_ERROR_UNSUPPORTED_PROFILE`。FFmpeg 记录 Main 10 VA 选择失败。 |
| VP9 Profile 2 | `VAProfileVP9Profile2` 不在列表。创建 VLD 同样返回 `VA_STATUS_ERROR_UNSUPPORTED_PROFILE`。FFmpeg 记录 VP9 Profile 2 VA 选择失败。 |
| AV1 Main 10-bit | 8-bit 与 10-bit 共用 `VAProfileAV1Profile0`。默认 VLD 成功，RTFormat 只有 8-bit YUV420，显式 YUV420_10 返回 `VA_STATUS_ERROR_UNSUPPORTED_RT_FORMAT`。FFmpeg 7.1.5 仍以默认配置创建了 8-bit 目标并尝试连接 daemon。 |

FFmpeg 使用空的私有 socket 路径做连接负例。三组未输出 VA 帧，
也未启动 daemon 或访问平板。AV1 的连接尝试说明仅检查 profile
或 RTFormat 不能防止客户端以 NV12 提交 10-bit AV1。
FFmpeg 日志

## 映射与传输

- 固定的 Mesa 候选 `07cd3a1` 中，`va_private.h` 有三种 VA profile
  的类型转换。能力由 `tva_bridge.c` 的 `tva_profile_supported()`
  和 `tva_screen_is_video_format_supported()` 决定，分别限定 HEVC Main、
  VP9 Profile 0、AV1 Main 和 NV12 解码输出。通用 VA frontend 有 P010
  FourCC 和 plane format 转换，线性 bridge 解码分配器只支持 NV12。
- Termux:VA `8b3bb8d` 的 decoder v3 握手只发送 codec family、宽高、传输方式。
  `FMTDESC_WORDS` 只传 buffer 宽高、stride、slice height 和 crop。
  inline 和两种 SHM 握手都依赖同一 NV12 布局，未协商 bit depth、
  format 或逐 plane pitch/offset。桥接以一个字节为 crop 横向偏移单位，
  不能直接解析具有 16-bit 样点的 P010。
- daemon 按 MIME 创建 MediaCodec decoder，未请求 P010 和 10-bit profile。
  输出枚举只定义 NV12/I420，`COLOR_FormatYUVP010` 的 `0x36` 会走
  未知色彩格式分支，AV1 假定为 I420，其余 codec 假定为 NV12。
  该路径没有保真 10-bit 输出合同。此前 OPD2407 的 8-bit 硬件回归
  不能确定三个格式在设备上的 10-bit 输出能力。
  [源码固定版本](sources.lock) · 8-bit 实机回归

## 当前过滤策略

按解码器解析出的序列 bit depth 选择 VA，HEVC 和 VP9 继续用
VLD profile 边界。AV1 Main 仅将已确认的 8-bit 序列交给当前 bridge。
对 10-bit 或 bit depth 未知的输入，使用软件解码（如 FFmpeg 的
`-c:v libdav1d`），并在序列参数变化后重新选择路径。仅依赖容器
字符串里的 `Main` 会复现上表的 AV1 情况。

新的 Mesa 候选在安装 Termux:VA decoder hooks 的 VA driver 上检查
`VADecPictureParameterBufferAV1.bit_depth_idx`。位深索引非 0 时，
`handlePictureParameterBuffer()` 在调用通用 AV1 处理器、创建
decoder 和发起解码连接前返回 `VA_STATUS_ERROR_UNSUPPORTED_RT_FORMAT`。
FFmpeg 7.1.5 以 8-bit VA 目标提交 Main 10-bit 的第一帧即可触发
该检查。离线对照确认 8-bit 仍建立原有解码连接路径，普通 Mesa driver
仍向原生 decoder 传入 10/12-bit 参数。合并候选的 encoder catalog
查询发生在 `vaInitialize()`，独立于解码帧提交。客户端仍负责软件回退。
Kubuntu 候选对照

OPD2407 在同一 Debian 13 `-6` 容器用私有 DSO 复验。两版的 AV1
Main 8-bit 均输出 30 帧 NV12，逐字节匹配 `libdav1d`。已安装 `-6`
接受 Main 10-bit 并输出 30 帧 8-bit NV12，候选在首帧返回状态 14，
解码连接和输出帧均为 0。
OPD2407 实机对照

## 原生 MediaCodec 诊断

2026 年 11 月 29 日 OPD2407 实机确认 HEVC Main 10、VP9 Profile 2 和
AV1 Main 10-bit 的 MediaTek C2 硬件解码器显式请求 P010 后，各 30 帧
PTS 和可见像素完整匹配软件参考。三个默认 color format 对照均输出
8-bit `YUV_420_888`，尽管 MTK V4L2 为六次都报告 `bitdepth:10` 和
内部 `P01H` 单平面。ByteBuffer 结果为桥接新增 P010 提供输入依据，
Surface 导出与 VA-API 传输需独立验证。
OPD2407 矩阵与日志

先绕开 VA bridge，使用同一组三个夹具。对每种 MIME 记录硬件 decoder
名称、`isHardwareAccelerated()`、目标 profile 和 P010 color format
是否由 CodecList 列出。使用 `createByCodecName()` 选择硬件项，依次
请求对应 profile 和 `COLOR_FormatYUVP010`。使用容器中的配置数据与
时间戳输入完整样本，等输出 EOS。记录输入/输出 PTS 和每次输出格式变化。

如得到 `ImageFormat.YCBCR_P010`，读取 Image 的 crop、rowStride 和
pixelStride，检查 4:2:0 偶数坐标及每平面最后一个可见样点位于
buffer 内。逐行输出紧密 P010LE，16-bit 小端 Y 后接交错 U/V，
与同一软件参考 `chart.p010le` 比较全部 30 帧。HardwareBuffer
路径需另行验证 mapper FourCC、modifier、plane geometry、DMA-BUF
身份和同步。只拿到色彩格式枚举、NV12/I420 或实现私有布局时，记录
实际结果并保留软件路径。

Kubuntu 上准备 Android SDK API 36、build-tools 36.0.0、JDK 和
FFmpeg，再构建探针和夹具。取得 OPD2407 使用窗口后，设置预留序列号和
该设备当前的 boot ID。ADB shell 需已经以 root 运行。

```bash
out=$(mktemp -d build/p010-probe.XXXXXXXX)
codec/scripts/generate-10bit-fixtures.sh "$out/fixtures"
ANDROID_SDK_ROOT=/path/to/android-sdk \
  codec/scripts/build-media-codec-p010-probe.sh "$out/probe"
ANDROID_SERIAL="$reserved_serial" MMGA_P010_BOOT_ID="$reserved_boot_id" \
  codec/scripts/run-media-codec-p010-probe.sh \
  "$out/probe/media-codec-p010-probe.jar" "$out/fixtures" "$out/device"
```

每种码流在具名 MediaTek C2 硬件解码器上运行两次，分别显式请求 P010
与采用默认 color format，两次均指定对应的 10-bit profile。探针走同步
ByteBuffer 模式，`getOutputImage()` 返回公开三平面 Y、U、V 时按 crop 和
stride 打包。runner 从同一输入流用 FFprobe 提取独立 PTS，核对输入及输出
时间戳、EOS 和所有可见样点。输出的 `matrix.tsv` 区分逐位匹配、8-bit
图像、保存在 P010 中但低两位截断、其他像素偏差、布局未验证、配置拒绝、
解码器缺失及运行错误。显式 P010 任一项未逐位匹配，或任一模式运行出错或
超时，runner 返回非零。单项解码失败后仍运行余项，boot ID 变化或 kernel
预检失败立即中止。六次正常解码预计约 20–45 秒，各次 Android 探针的
超时为 24 秒。每次运行保存原始日志、P010 数据、校验结果及 kernel 快照。

后续 bridge 应以独立能力标志协商 P010，显式传格式、字节 pitch 和
plane offset，按已校验的 frame size 扩展 slot 上限。验证 P010
VLD 和下载之后，再验证 PRIME2 separate R16/GR1616 或 composed
P010 原对象导出。现有 v3 NV12 wire 路径可继续作为 8-bit 基线。

## v2 HEVC Main 10 验收顺序

Ubuntu v2 候选 `mmga-vaapi` `27.0.0~devel+git07cd3a1-7` 的包内
`build-inputs.txt` 记录了 AV1 位深过滤补丁。桥仍只提供 NV12 解码。
`tva_profile_supported()` 只接受 HEVC Main 与 VP9 Profile 0。
`tva_screen_is_video_format_supported()` 只报告 NV12 解码格式。
`tva_copy_frame()` 和 `tva_copy_frame_direct()` 都用字节单位的
`crop_left` 计算平面偏移，线性 DMA-BUF 分配器只识别 NV12。
通用 VA frontend 已有 P010 格式和 Main 10 profile 映射。

首轮沿用 HEVC Main 10 夹具和 `c2.mtk.hevc.decoder`，使用 NDK
`AMediaExtractor` 与 `AMediaCodec`。声明 HEVC Main 10 和色彩格式
`0x36`，从 `AMediaCodec_getOutputBuffer()` 读取解码数据并核对
`AMediaCodec_getBufferFormat()` 给出的 crop、stride 与 slice height。
2026 年 12 月 1 日 OPD2407 Android API 36 实测原 128×128 夹具通过
全部 30 帧 PTS、EOS 和全部 P010LE 样点校验。30 帧的
`info.offset=0`，`info.size=out_size=49152`，字节 pitch 为 256，
slice height 为 128，UV 从第 32768 字节开始。
NDK 实机日志与校验

后续使用带行对齐余量和裁剪的尺寸核对 Y、UV 偏移。在 Android API 35
及以下，NDK 文档指定以 `AMediaCodecBufferInfo.size` 为准并忽略
`offset`，`getOutputBuffer()` 的 `out_size` 从 API 36 起有效。
现 daemon 使用 `ob + info.offset` 且按 `out_size` 检查边界。
[Android NDK MediaCodec API](https://developer.android.com/ndk/reference/group/media#amediacodec_getoutputbuffer)

在 Kubuntu 用 NDK 构建 `hevc-p010-ndk`。以本文的 128×128 HEVC
夹具运行，不需要修改 KernelSU、MediaCodec daemon 或 Linux 容器。
将探针与已校验的夹具放在 Android 的临时目录。以下命令使用已预留的
`serial`、Android 临时目录 `stage` 及 Kubuntu 上的 `fixtures` 和 `out`。

```bash
ANDROID_NDK_HOME=/path/to/ndk codec/scripts/build-hevc-p010-ndk-probe.sh "$out/probe"
(cd "$fixtures" && sha256sum --check --strict SHA256SUMS)
adb -s "$serial" push "$out/probe/hevc-p010-ndk" "$stage/"
adb -s "$serial" push "$fixtures/hevc-main10.mp4" "$stage/"
adb -s "$serial" shell "cd '$stage' && chmod 0500 hevc-p010-ndk && \
  timeout -k 2s 24s ./hevc-p010-ndk hevc-main10.mp4 decoded.p010le" >"$out/ndk.log" 2>&1
adb -s "$serial" pull "$stage/decoded.p010le" "$out/decoded.p010le"
python3 codec/scripts/check-media-codec-p010.py --ndk "$fixtures/hevc-main10.pts.json" \
  "$fixtures/chart.p010le" "$out/ndk.log" "$out/decoded.p010le" c2.mtk.hevc.decoder p010
```

探针对 P010 UV 平面采用待验证的 `stride × slice height` 起址，记录
实际 format、crop、pitch 与缓冲区长度，并在写入前核对每平面的可见范围。
该布局只有通过独立软件参考比对后才能作为这组码流的实机证据。校验器的
`--ndk` 分支核对实际返回的解码器名称。硬件标志由现有原生诊断提供。

同一 NDK 探针也接受 `codec/scripts/generate-10bit-fixtures.sh --hevc-crop
NEW_FIXTURE_DIRECTORY` 生成的夹具。其可见区域为 194×130，HEVC SPS
中的编码区域为 208×144，右侧和下侧各裁掉 14 个 luma 样点。FFmpeg
软件回读的 30 帧 P010LE 共 2,269,800 字节，SHA-256 为
`b13d64af733cc0f2a0613c37ff79beed5a2cc9ddf77ff9df8a3c1e90f9158ecf`，
与生成的参考逐字节一致。实机运行时将上述 `fixtures` 指向新目录，
从日志判断 MediaCodec 是否输出大于 388 字节的 pitch 或大于 130 行的
slice。此夹具的起始 crop 偏移为 0，非零起始偏移目前由 UBSan 布局测试覆盖。

确认 NDK 输出后，先让隔离的 daemon 与 VA DSO 以显式能力协商 HEVC
Main 10 和 P010。新格式传输携带可见尺寸、每平面字节 pitch、offset
和有效长度。按声明的最大尺寸核算 SHM slot，并校验最后一个可见样点
仍在本帧范围内。VA guest 只应在 daemon 声明可用且实际 P010 probe
通过时通告 `VAProfileHEVCMain10` 和 `VA_RT_FORMAT_YUV420_10`。用
FFmpeg `hwdownload,format=p010le` 回读 30 帧，与软件参考逐帧比较。
用现有 8-bit 矩阵复查原协议和旧 daemon 互通，再分别验证 P010
PRIME2、VP9 Profile 2 与 AV1 Main 10。AV1 沿用现有位深拒绝条件，
直至能按画面位深与已协商的 surface 格式一致性放行。

## 复现软件参考和 VA 查询

```bash
codec/scripts/generate-10bit-fixtures.sh "$out/fixtures"
aarch64-linux-gnu-gcc --sysroot="$sysroot" -O2 -Wall -Wextra -Werror -std=c11 \
  vaapi/tests/probe-10bit-config.c -o "$out/probe-10bit-config" -lva -lva-drm
qemu-aarch64 -L "$sysroot" -E LIBVA_DRIVER_NAME=termuxva \
  -E LIBVA_DRIVERS_PATH="$va_lib/dri" -E TERMUX_VA_BRIDGE=1 \
  -E TERMUX_VA_GPU_BACKEND=sw -E LD_PRELOAD="$va_lib/libtva_drm_shim_wayland.so" \
  "$out/probe-10bit-config" /dev/dri/renderD128
```

`va_lib` 是从 `-6` 解出的私有库目录。三个 128×128 夹具共用
限范围 BT.709 的无损 10-bit 4:2:0 彩条。三种软件解码各 30 帧，均
与原始 1,474,560 字节 planar reference 完全匹配。P010 参考逐样点
检查了高十位和 U/V 排列，Y/U/V 分别有 368,640/94,208/92,160 个
样点可区分截断为 8-bit 的结果。VP9 WebM 的毫秒时间基不同，
比较 PTS 时分别使用每个夹具的 FFprobe JSON。
软件结果 ·
P010 参考验证 ·
夹具哈希

已有 ARM64 FFmpeg 7.1.5 控制只启用 raw HEVC 和 IVF demuxer。
用 Kubuntu FFmpeg 对测试资产执行 `-map 0:v:0 -c:v copy`。
HEVC 加 `-bsf:v hevc_mp4toannexb -f hevc`，VP9 和 AV1 加
`-f ivf`。将上例的 QEMU 环境交给该 FFmpeg，另设
`TERMUX_VA_SOCKET` 为不存在的私有路径，使用
`-vaapi_device /dev/dri/renderD128 -hwaccel vaapi -hwaccel_output_format vaapi`、
`-c:v hevc|vp9|av1` 及 `-vf hwdownload,format=p010le`。校验日志中的
VLD 选择与连接记录。
工具哈希

## HEVC Main 10 实验桥接

可在 `-7` 的完整 VA 补丁栈上叠加 `MMGA_VA_HEVC_P010=1` 候选。
应用设置 `TERMUX_VA_HEVC_P010=1`，Android daemon 在 API 36 及以上
以 `TERMUX_VA_HEVC_P010_DECODER=c2.mtk.hevc.decoder` 启动。VA
显示实例在收到 daemon 的 `TVAD` 能力标志后开放 Main 10 VLD 和 P010
image。使用 v3 codec ID 11、P010 帧格式描述、带输入索引的 inline 或
控制 socket SHM。P010 中间路径仍有 staging copy。Android daemon
和发布 VA 包的默认构建继续使用 8-bit NV12。

Kubuntu 上九项对照通过。模拟 daemon 和实际 ARM64 DSO 之间的 inline
与 SHM 回读均完整匹配 30 帧参考。OPD2407 上使用 Ubuntu 26.04 FFmpeg
8.0.1 和私有候选跑通了 MediaCodec 到 VA 的 128×128 Main 10 P010，
同一候选也通过 1280×720 Main NV12 对照。两种传输各 30 帧逐字节
匹配软件参考，四组均在尾部空闲 drain 后观察到 terminal EOS。
Kubuntu 协商、回读和畸形输入对照 ·
OPD2407 端到端证据

含 conformance window 的码流需要编码尺寸与裁剪信息参与 VA SPS
重建，当前候选拒绝可见尺寸与编码尺寸不一致的 Main 10。待验证
项目包括裁剪桥接、P010 PRIME2、VP9 Profile 2、AV1 Main 10、API 35
及以下和 4096×2176 候选上限。

在预留 OPD2407 设备窗口中运行私有 daemon 和 DSO。容器应为 Ubuntu 26.04
ARM64，使用普通 `MMGA` 账户解码。默认 ADB TCP 为 `127.0.0.1:5555`，
可用 `--serial` 指定 USB，shell 可通过 `su -c` 获得 root。构建输入
为启用了 P010 与 decoder timing 的候选。

```bash
codec/scripts/run-vaapi-decode-matrix.sh generate "$out/8bit-fixtures"
vaapi/tests/run-hevc-p010-device.sh --serial "$reserved_serial" "$container" \
  "$candidate_daemon" "$mesa_build" "$out/fixtures" "$out/8bit-fixtures/hevc.hevc" "$out/device"
```

四个实机用例各用一个独立会话，逐字节核对 30 帧回读，对应 daemon
组件名称、传输和帧 ID。runner 单列实际收到 MediaCodec terminal EOS 的
会话。FFmpeg 输入读到 EOF 并输出满 30 帧时，仍可能直接关闭 VA
context。Android 与容器的 boot、namespace 和临时路径由 runner 核对，
原有 VA socket 在前后需要维持同一个 inode。
