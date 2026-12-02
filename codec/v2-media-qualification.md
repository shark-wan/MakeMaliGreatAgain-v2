# v2 媒体验收

## OPD2407 基线

| 路径 | Debian 13 v1 实测 | Ubuntu 26.04 v2 验收 |
| --- | --- | --- |
| FFmpeg 8-bit 解码 | AVC High、HEVC Main、VP9 Profile 0、AV1 Main。两种 SHM 握手各输出 30 帧，紧密 NV12 逐帧匹配软件解码。 | MediaTek 四个 decoder 在两种 SHM 模式输出各 30 帧，逐帧匹配 NV12 软件回读。 |
| FFmpeg 8-bit 编码 | H.264 Main、High 与 HEVC Main；`c2.mtk.avc.encoder` 和 `c2.mtk.hevc.encoder` 输出可独立软件解码的 30 帧。 | MediaTek 编码器输出各 30 包，profile 和像素格式匹配，软件回读得到各 30 帧。 |
| MPV | `vaapi-copy` 使用 `c2.mtk.avc.decoder`，导出 30 帧图像。 | 图像回读通过。实际 Anland 播放用 Zink、`vaapi-copy`，MPV video output 与 decoder 各 0 掉帧。 |
| 10-bit | OPD2407 原生 HEVC Main 10、VP9 Profile 2、AV1 Main 10 可得到匹配参考的 P010。交付 VA bridge 使用 NV12，拒绝这些 profile 或位深。 | 单独协商 P010 格式和 stride，再验收像素和导出。 |

导入验收 ·
编解码器声明 ·
P010 实测 ·
[VA 位深限制](../vaapi/10bit-decode.md) ·
Ubuntu 实测

OPD2407 上，CodecStore 目录使已配对的桥接组件拒绝 VP9 Profile 0 和
H.264 Constrained Baseline 的 EncSlice。AV1 仅有解码资格。其他设备
以其 codec 目录和实际码流验收为准，能力矩阵保留它们的声明结果。
CodecStore 兼容矩阵

## FFmpeg 与 MPV 复测

在 Kubuntu 生成四个固定规格的测试码流，也可复用同一生成器的 v1 资产及校验清单。

```bash
codec/scripts/run-vaapi-decode-matrix.sh generate build/mmga-codec-fixtures
```

在已启动桌面与 v2 KernelSU 媒体组件的容器内以 `MMGA` 运行。命令使用
仓库内的脚本和可读的测试资产，输出目录须为新目录。

```bash
codec/scripts/run-v2-vaapi-matrix.sh /path/to/codec-fixtures /path/to/results
```

`results.tsv` 汇总两种 SHM 请求、三种硬编和 mpv。解码详细结果及
逐帧校验位于 `decode-0/` 和 `decode-1/`。脚本要求 FFmpeg 输出 VA
surface 后执行 `hwdownload`，校验 30 帧 NV12 的字节数和哈希。
编码使用明确的 VA encoder，由 FFprobe 验证 codec、profile、尺寸和
像素格式，FFmpeg 严格软件解码生成 30 帧哈希。`vainfo.txt` 保留设备通告，单项失败时脚本
继续运行其余项目，最后返回非零。mpv 通过 `--ao=null` 执行视频验证，
产出 PNG、哈希和禁用软件回退时的播放器日志。

OPD2407 实机验收同时保存本次运行新增的 Android daemon 日志
`/data/adb/modules/mmga_v2/components/media/run/daemon.log`。对照 `MediaCodec decoder:`
和 `selected encoder:` 中的 MediaTek codec，并核对 `SHM handed over`
和 `SHM memfd sent over control socket`。`TERMUX_VA_SHM_ON_CONTROL`
记录的是请求。缺少 daemon 的实际握手及 codec 记录时，结果只覆盖 guest
回读。为避免混入其他会话，在同一轮关闭其他使用该 socket 的媒体应用。
[v2 安装](../docs/mmga-v2-rootfs-release.md)

桌面播放使用 MPV `--vo=gpu --gpu-api=opengl --gpu-context=wayland`，
通过 Zink 接入同一 PanVK。MPV 0.41.0 可用 `--term-status-msg` 记录
`time-pos/full`、`frame-drop-count` 和 `decoder-frame-drop-count`。
`frame-drop-count` 反映 MPV video output 的掉帧。Android SurfaceFlinger
实际呈现及 Anland 合成提交需另取显示端证据。使用不含音轨的 AVC 样片，
保留 Wayland buffer 提交、播放器片尾、bridge codec 和输出帧数。
[MPV 0.41.0 属性](https://github.com/mpv-player/mpv/blob/v0.41.0/DOCS/man/input.rst#L2223-L2263) ·
[MPV 0.41.0 选项](https://github.com/mpv-player/mpv/blob/v0.41.0/DOCS/man/options.rst)

OPD2407 可从 Kubuntu 运行已安装桥接的完整验收。ADB 默认连接
`127.0.0.1:5555`，USB 模式可传 `--serial`。脚本暂存并核对测试输入，
以 `MMGA` 运行测试，导回 Ubuntu 结果和当轮新增的 Android 日志。验收
关联两种 SHM 模式各四个 MediaTek 解码会话、三个编码 profile 及 mpv
解码会话，每个会话须交付 30 帧或 30 包。

```bash
codec/scripts/run-mmga-v2-media.sh mmga-v2 build/mmga-codec-fixtures build/mmga-media-results
```

保持 Anland 前台，用浏览器测试共用的 300 帧 H.264 MP4 验收桌面播放。
脚本继承当前 KWin 的缓冲区传输模式，并记录 MPV 掉帧、Mesa Wayland
缓冲区提交和同一 MediaCodec 会话交付的 300 帧。

```bash
codec/scripts/run-mmga-v2-desktop-media.sh mmga-v2 mpv /path/to/avc-300.mp4 build/mmga-mpv-display
```

## Chrome 和 Firefox

- v1 Chromium 156.0.8078.114 的默认轮在 Anland 上播放 300 帧 AVC，
  同一 GPU 进程映射 PanVK 和 VA DSO，Android 输出 300 帧。GPU
  `Seccomp=0`，renderer 为 `Seccomp=2`。早启 GPU sandbox 的对照
  进入软件回退。Ubuntu 的 Google Chrome 158 ARM64 需要用本机桌面用户、
  默认 sandbox、Wayland 和私有设备视图复验。至少检查实际
  `chrome://media-internals` 解码器、`chrome://gpu` renderer、GPU PID 的
  `Seccomp` 与 DSO 映射、daemon 的 MediaTek 记录和页面片尾及丢帧。
  OPD2407 Chromium 对照 ·
  [浏览器验收与设备视图](../clients/browser/vaapi-acceptance.md)
- v1 Firefox 的专项 ESR 153.7.0 和 VA `-7` 候选以 RDD `Seccomp=2`
  交付 125 帧 B 帧样片及 300 帧 CFR 样片，CFR 页面掉 22 帧。发行
  Chromium/Chrome/Firefox 的软件播放、包安装和 VA 初始化均可独立成功，
  硬解以同次实际帧计数为准。
  Firefox 显式 EOS 验收

2026-12-01 的本地官方 Chrome APT 安装包为 `google-chrome-stable`
`158.0.8127.88-1`，架构 `arm64`，SHA-256 为
`6c7439981240ba7fb05c3534b4aa3ea3104ce388f300c2bbdf66884f8c554098`。
安装包包含 `/usr/bin/google-chrome-stable`、`google-chrome.desktop`
及 setuid `chrome-sandbox`。

Chromium 对应的 `158.0.8127.88` 源码在 pre-sandbox VA 初始化中接受
`--hardware-video-device-path` 成功打开的 fd，`drmGetVersion` 无结果时会记录
强制设备警告。常规设备枚举仍要求 PCI render node。该版本的 Linux GPU
初始化默认在 GL 之后尝试启用 sandbox，GPU 已有多个线程时可能跳过
seccomp。普通 Linux 的 GPU broker 采用通用设备规则，ChromeOS ARM 的
Mali 规则走另一入口。验收据此分别核对实际 VA 设备、GPU 进程的 seccomp
和 MediaCodec 交付帧数。
[VA 初始化](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/media/gpu/vaapi/vaapi_wrapper.cc#1615) ·
[GPU 启动](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/gpu/ipc/service/gpu_init.cc#506) ·
[进程线程检查](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/sandbox/policy/linux/sandbox_linux.cc#363) ·
[GPU broker](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/content/common/gpu_pre_sandbox_hook_linux.cc#622)

OPD2407 上，先启动 Ubuntu 26.04 Anland Plasma，确认 v2 KernelSU
媒体组件已为同一容器发布 socket，并关闭其他使用该 socket 的媒体应用。
从 Kubuntu 传入 300 帧 H.264 MP4 和新的结果目录。

```bash
clients/browser/scripts/run-mmga-v2-chrome.sh mmga-v2 /path/to/avc-300.mp4 /path/to/new-results
```

省略序列号时使用 ADB TCP `127.0.0.1:5555`，USB 模式传 `--serial`。
脚本加入桌面服务的挂载命名空间，在子命名空间遮蔽 V4L2 字符节点后以
`MMGA` 启动两轮，使用同一份经校验的样片。`acceptance.json` 关联当前
播放的 GPU PID、内核 sandbox 状态、实际驱动映射和当轮 MediaCodec
日志。证据目录保留原始浏览器输出与内核日志守护结果。

OPD2407 可以追加单一 DRM 对照。脚本先检查设备号、读写、libdrm 和
GBM。显式轮把该地址交给 Ozone 合成，VA 设备仍为 `/dev/mali0`。

```bash
clients/browser/scripts/run-mmga-v2-chrome.sh \
  --render-node-override /run/mmga-droidspaces-desktop/drm/card0 \
  mmga-v2 /path/to/avc-300.mp4 /path/to/new-drm-results
```

最终归档的 OPD2407 对照恢复 GPU 合成、DMA-BUF 主窗口、
`VaapiVideoDecoder` 和 MediaCodec 300 帧，页面掉帧为 0。GPU 进程仍为
`Seccomp=0`，严格 Chrome 验收返回非零。该参数只在验收运行生效。
DRM 对照

Ubuntu 浏览器硬解的首个独立候选沿用上一轮实机验证过的 Firefox ESR
153.7.0 ARM64 EOS 归档。它复用固定 socket 的 RDD broker、应用自身的
RDD seccomp 和现有 MediaCodec SHM。默认浏览器继续由 Google APT 安装
并关联 Chrome。现有 Chromium 156 四路径补丁只完成 GBM/EGL 早期访问。
继续适配 Chromium 需要针对当前图形包和 DRM 路径更新权限，并验证
由 broker 建立的运行期 VA 会话。
Firefox Debian 基线 ·
Chrome 158 源码核查

先启动 Anland Plasma，关闭其他正在使用 MediaCodec 桥接的应用。
在 Kubuntu 准备 `ffprobe`、已锁定的 ARM64 Firefox 归档及 Chrome
使用的 300 帧 AVC 样片，也可复用 Debian Firefox 的 300 帧基线样片。

```bash
clients/browser/scripts/run-mmga-v2-firefox.sh mmga-v2 \
  build/opd2407-kde-delivery/firefox-eos-candidate/firefox-153.7.0-mmga-explicit-eos-linux-aarch64.tar.xz \
  /path/to/avc-300.mp4 /path/to/new-firefox-results
```

脚本通过 ADB TCP `127.0.0.1:5555` 运行，可用 `--serial` 指定 USB。
临时 Firefox 从归档校验后解包，以 `MMGA` 在桌面挂载命名空间下的私有
设备视图运行。结果要求 Wayland surface 提交、页面播完、同一 RDD PID
在 `Seccomp=2` 下逐帧交付 300 个预期 PTS，以及 Android 对应 SHM
会话交付 300 帧。OPD2407 的 Ubuntu 首轮使用已安装的 VA `-7`，通过
640×360 AVC 验收并记录 9 帧掉帧。该轮的 RDD、Wayland 和 MediaCodec
日志可离线复验。Ubuntu Firefox 首轮证据
· [源码重建与分发条件](../clients/browser/firefox-ubuntu-optional.md)

也可在已隔离 V4L2 字符节点的 Anland Plasma 会话中以 `MMGA` 单独运行
以下探针。结果路径及同名 `.wayland.log` 须未创建。`xdg-mime` 核对默认
HTTPS 浏览器，DevTools 使用继承的私有管道，临时 profile 随脚本退出
清理。WebGL 和视频样片均在本地载入。

```bash
xdg-mime query default x-scheme-handler/https
python3 clients/browser/scripts/verify-chromium-wayland-https.py \
  --qualify-chrome --avc-fixture /path/to/avc-300.mp4 --expect-frames 300 \
  /path/to/chrome-default.json
TERMUX_VA_SHM_ON_CONTROL=1 DMD_VA_CONTIGUOUS_DMABUF=1 \
  mmga-vaapi /run/mmga-vaapi/termux-va.sock \
  python3 clients/browser/scripts/verify-chromium-wayland-https.py \
  --qualify-chrome --mali-vaapi --avc-fixture /path/to/avc-300.mp4 --expect-frames 300 \
  /path/to/chrome-mali.json
```

第一轮使用默认图形后端，核对 WebGL 2 像素回读、Wayland surface
提交、AVC 片尾及 renderer `Seccomp=2`。第二轮用 `mmga-vaapi` 选择桥接
驱动和 Unix socket，显式请求 ANGLE Vulkan 和 `/dev/mali0` 的 VA-API。
验收要求实际 renderer 为 Mali/PanVK，同一 GPU
进程映射 PanVK 与 MMGA VA DSO 且 `Seccomp=2`，浏览器报告使用平台
视频解码器。两轮均保留 Chromium 的默认 sandbox 启动顺序。测试前
必须在桌面的私有设备视图中隐藏 V4L2 字符设备。

`webgl`、`gpu_info` 和 `media` 分别记录像素与 renderer、Chrome GPU
诊断及播放器的解码属性。`gpu_info` 是播放前的 GPU 缓存快照。片尾后
进入 `chrome://gpu/?skip-dawn-info` 请求解码能力，随后保存最多等待两秒的
`gpu_info_after_video_capability_request`。通过与否仍以实际播放和 daemon
证据判定。Kubuntu 同版本浏览器在播放前首次返回空清单，主动查询后返回
9 个解码 profile。[Chromium GPU WebUI](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/content/browser/gpu/gpu_internals_ui.cc#702) ·
[Mojo 解码配置查询](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.88/content/browser/gpu/gpu_data_manager_impl_private.cc#749)

`playback_process_status` 保存在播放中对 GPU
和 renderer PID 的 `/proc` 采样，`avc` 包含总帧数、已呈现帧数和掉帧。
若进程保护拒绝读取 GPU DSO 映射，报告保留该错误，需从同一轮的 Android
root 视图按 PID 核对。最终硬解还需与 daemon 日志中本次的 `MediaCodec
decoder:` 及 `session end: … frames out` 对照。

## Anland 音频

Anland 5.24 的 KWin 后端把 PipeWire `anland-speaker` 收到的 S16LE PCM
经 Unix `SOCK_SEQPACKET` 发送给 Android AAudio 播放。反向由 Android
AAudio 读取麦克风 PCM，经同一连接交给 PipeWire `anland-mic`。v1 实测
两个虚拟设备存在，向 stereo sink 送音频成功。Ubuntu v2 实测从平板
内置扬声器播放的四个标记可由内置麦克风复现。Termux:VA 和 VA-API 的
codec 路径处理视频。
v1 实机记录 ·
v2 PCM 实测 ·
[Anland 设置手册](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/doc/UserManual/anland_settings_guide.md#L306-L340)

OPD2407 运行时 codec 目录把 AAC、Opus 的编解码都列为软件实现。
ALAC、IMA/MS ADPCM 三个 decoder 带厂商硬件标志，音频 encoder 无一
带此标志。Kubuntu 的 FFmpeg AAC、Opus 软件编码和解码回读已通过，
Ubuntu 客体中的复测以及音画同步单独验收。
运行时 codec 目录

保持 Anland 在前台并启用它的麦克风转发，确认平板使用内置扬声器与麦克风。
在 Kubuntu 可用同一入口运行。录制期间保持环境安静，测试目录只导回
标记分析和 FFmpeg 日志，录音和信号留在临时目录并在退出时清除。

```bash
codec/scripts/run-mmga-v2-desktop-media.sh mmga-v2 audio build/mmga-pcm-loopback
```

需要保存录音时，在 Plasma 会话的终端用 `MMGA` 运行以下命令。
探针保存约七秒麦克风音频。

```bash
python3 codec/scripts/run-v2-anland-audio.py --run /path/to/new-results
python3 codec/scripts/run-v2-anland-audio.py --verify /path/to/results/mic.wav
```

探针使用 PipeWire 的 PulseAudio 入口向 `anland-speaker` 播放四个
48 kHz stereo S16LE 标记，并从 `anland-mic` 采集 48 kHz mono S16LE。
`result.json` 记录识别的频率和相对录音开始的时间。只有完整有序的标记
序列通过，静音、少帧和乱序均失败。录音时间含前导等待，不用于计算端到端
延迟。独立定位时使用外部录音机核对扬声器播放，再用外部声源向平板播放
同一 `speaker.wav` 并核对 `anland-mic`，避免把录音和放音故障混为一处。

## 本地验证

Kubuntu 生成四个固定规格的测试码流，FFprobe 验证 profile、尺寸、
像素格式和帧数，`sha256sum` 校验全部通过。使用模拟 VA 客户端与 Unix
socket 验证全通过和单项失败路径。

Kubuntu x86_64 的同版本 Chrome 在默认 Wayland 会话中完成 WebGL 2
红色像素回读、300 帧 AVC 播放到片尾及 `VaapiVideoDecoder` 采集。Intel
GPU 进程实测 `Seccomp=0`，renderer 为 `Seccomp=2`。

Kubuntu PipeWire 1.6.2 的隔离会话用 `module-null-sink` 模拟
`anland-speaker`，用 `module-remap-source` 将 sink monitor 接到
`anland-mic`。按实时速率向 PulseAudio 播放后，探针连续三次录到完整
序列 `697, 1209, 941, 697`。`--verify` 通过加噪并衰减的样本，静音、
缺标记和乱序样本均返回 1。
