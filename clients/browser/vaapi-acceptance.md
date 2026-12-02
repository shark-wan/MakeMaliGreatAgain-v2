# OPD2407 浏览器 VA-API 验收边界

## 上游入口

- Debian Firefox ESR 153.7.0 的 `platform.ini` 指向 Mozilla 源码
  `a9effd9e521653405f0ffd311e8edf90bde92237`。该版本在
  [DMABufDevice::Init](https://hg.mozilla.org/releases/mozilla-esr153/file/a9effd9e521653405f0ffd311e8edf90bde92237/widget/gtk/DMABufDevice.cpp#l251)
  读取 `MOZ_DRM_DEVICE`。GTK [FFmpegVideoDecoder](https://hg.mozilla.org/releases/mozilla-esr153/file/a9effd9e521653405f0ffd311e8edf90bde92237/dom/media/platforms/ffmpeg/FFmpegVideoDecoder.cpp#l864)
  在启用软件 WebRender 时禁用硬解，并要求 VA-API 提供 PRIME2 separate
  layers。首轮可用 pixman Weston 验证软件对照和设备初始化。Firefox 仍需以
  WebRender GL 后端实际处理 YUV 导入帧。
- 同版 [GTK 图形探针](https://github.com/mozilla-firefox/firefox/blob/FIREFOX_153_7_0esr_RELEASE/widget/gtk/GfxInfo.cpp#L788)
  在编入 `MOZ_ENABLE_V4L2` 时检查 `/dev` 下以 `video` 开头的名称。
  [FFmpeg 解码初始化](https://github.com/mozilla-firefox/firefox/blob/FIREFOX_153_7_0esr_RELEASE/dom/media/platforms/ffmpeg/FFmpegVideoDecoder.cpp#L958)
  可在 VA-API 不成功时尝试 V4L2。OPD2407 上有已记录的内核 panic；不以配置
  VA-API 代替设备隔离。通用 AVC 脚本只允许隔离环境中的 Firefox 软件对照。
- 既有 Chromium 私有提取版为 156.0.8078.108。该版本的
  [VaapiWrapper](https://github.com/chromium/chromium/blob/156.0.8078.108/media/gpu/vaapi/vaapi_wrapper.cc#L1629)
  单独处理 `--hardware-video-device-path`。常规枚举只接收 PCI render
  node。该 override 只改变 VA display 的 fd，Wayland/GBM 图形设备选择另有
  入口。
- Firefox [RDD 策略](https://hg.mozilla.org/releases/mozilla-esr153/file/a9effd9e521653405f0ffd311e8edf90bde92237/security/sandbox/linux/broker/SandboxBrokerPolicyFactory.cpp#l968)
  提供标准 GL 设备和库路径。MediaCodec bridge 的 Unix socket、Mali fd
  与 dma-heap 访问分别需要通过实际进程日志验证。

## Firefox RDD 候选

Firefox ESR 153.7.0 的
[`firefox-termux-va-rdd-broker.patch`](patches/firefox-termux-va-rdd-broker.patch)
叠加在 `firefox-explicit-vaapi-without-v4l2.patch` 上。构建也包含
[`firefox-rdd-software-egl.patch`](patches/firefox-rdd-software-egl.patch)，
通过环境变量让 RDD 使用 Debian EGL 和 llvmpipe 验证原始 DMA-BUF。
构建使用 ARM64 GTK Wayland、`--disable-v4l2`，运行时用 `mmga-hostpid-exec
--vaapi-devices` 提供私有 `/dev`，并保留 RDD sandbox。先在该私有环境中
以实际浏览器 UID 验证没有 `/dev/video*`。通过以下环境启用 broker
候选：

```sh
TERMUX_VA_BRIDGE=1
TERMUX_VA_SHM_ON_CONTROL=1
TERMUX_VA_SOCKET=/run/mmga-vaapi/termux-va.sock
MOZ_DRM_DEVICE=/dev/mali0
MOZ_MMGA_RDD_SOFTWARE_EGL=1
```

Firefox 父进程所在的容器中要先创建同一 codec 文件系统 socket，并限制
其可写权限。RDD broker 允许连接这个路径，允许访问 `/dev/mali0` 和
只读打开 `/dev/dma_heap/system`。现有 RDD 策略继续处理 DMA-BUF，另
允许 `DMA_HEAP_IOCTL_ALLOC`。控制 socket 会传递 memfd，无需 abstract
socket。Kubuntu 的配置检查已覆盖精确路径、其它路径、默认环境、
V4L2 构建、关闭 Wayland 和 amd64。
`SandboxBrokerMisc.ConnectFilesystemSocketOnly` 的运行结果仍待记录。

OPD2407 实测中，MediaCodec 用 `c2.mtk.avc.decoder` 输出 300 个
SHM 帧，RDD 在 `NoNewPrivs=1`、`Seccomp=2` 下接受 300 个 VA 帧。
RDD 的软件 EGL 和 WebRender 的 Zink/PanVK 均绑定原始线性 NV12
DMA-BUF 的 R8 和 GR88 平面，Anland 显示浏览器视频画面。无 Canvas
采样的 10 秒 AVC 在 14.253 秒后到达片尾，页面累计 300 帧、掉 266 帧。
实机硬解证据 ·
轻量时序

在 Kubuntu 上使用 Debian 13 amd64 构建环境，启用 arm64 multiarch 并
准备 ARM64 GTK、ALSA、PulseAudio、DBus、NSPR 和 libdrm 开发包。
构建使用 Debian 的 `cargo-web`、`rustc-web`、`cbindgen-web`、
`pkgconf:arm64`、Clang/LLD 22 和 WASI Clang 19。WASI C++ 使用
`libc++-dev-wasm32` 和 `libclang-rt-dev-wasm32`。

```sh
clients/browser/scripts/build-firefox-arm64.sh \
    /path/to/firefox-153.7.0esr.source.tar.xz /path/to/local/build
```

脚本校验 Mozilla 发布 tarball 的 SHA-256，按顺序应用三份补丁。构建
目录可以续用，`MMGA_FIREFOX_JOBS` 默认是 2。在 Debian 13 客体的
ARM64 configure 中已确认 `MOZ_ENABLE_VAAPI`、`MOZ_WAYLAND`、
`MOZ_SANDBOX`、`MOZ_USING_WASM_SANDBOXING` 和 `ENABLE_TESTS`
启用，`MOZ_ENABLE_V4L2` 未定义。

## 验收判据

- 以非 root 用户和默认浏览器 sandbox 运行，记录解码进程
  `NoNewPrivs` 和 `Seccomp`。
- 在同一次隔离播放中关联页面帧进度、浏览器的 VA-API 解码帧、daemon
  选择的实际 MediaTek codec，以及 renderer 对帧的接受结果。
- 先验证线性 NV12 的 PRIME2 separate layers。记录
  dma-heap 导出前的 CPU plane copy。真正的 Anland GPU 导入和延迟单独
  复验。

导入后若 RDD 记录 `vaExportSurfaceHandle failed`，可给
[`run-opd2407-firefox-wayland.sh`](scripts/run-opd2407-firefox-wayland.sh)
的 AVC 命令追加 `--diagnose-dmabuf`。`evidence/dma-heap.log` 记录同一桌面
UID、补充组、SELinux context 和私有 `/dev` 中 640×368 NV12 分配的
`open`、`DMA_HEAP_IOCTL_ALLOC`、`fstat`、`F_DUPFD_CLOEXEC` 和 `mmap` 结果。
该探针在 RDD sandbox 外运行，通过后仍需检查 RDD broker 和 VA surface
导入。选项为 AVC 轮设置 `DMD_VA_LOG=1`，导出日志进入
`evidence/firefox.stderr.log`。手动对照可用 `DMD_VA_CONTIGUOUS_DMABUF=1`
启用连续 NV12 或以 `=0` 选择分 plane 资源。

2026-11-30 的 enforcing 导入使用的 VA bridge 及四个 Debian libva DSO
与 2026-11-29 通过轮对应 rootfs 的文件逐字节一致。两份 rootfs 的
`mmga-vaapi` 均为 `27.0.0~devel+git07cd3a1-6`，libva 各包均为
`2.22.0-3`。两轮 RDD stderr 均记录 VA-API 1.22.0 与
`__vaDriverInit_1_22`。两份 rootfs 的校验结果见
共同 DSO 校验和。

## Chromium 受控入口

`run-browser-avc.py --chromium-bin PATH` 可单独运行 Chromium。
传入 `--fixture PATH` 可复用在 Kubuntu 生成的 MP4；
`CHROMIUM_PRIVATE_LIB` 可指向随私有提取版提供的依赖目录。
对照可指定 `--chromium-va-device /dev/mali0 --chromium-device-group
droidspaces-gpu`，并使用 VA-API 的私有驱动、shim 和 daemon
socket 环境。该参数采用 SwiftShader 图形渲染，保持默认 sandbox，
用于观察浏览器是否打开指定 VA device。使用显式 VA 设备前，调用方需
用 mmga-hostpid-exec --vaapi-devices 提供私有 /dev。通用探针发现
任何 /dev/video* 条目或无法枚举 /dev 时会在启动前拒绝该轮。Anland/GBM
导入需要在有硬件 compositor 的单独会话复验。

在 OPD2407 的 Anland 5.24 KDE Wayland 上，已用 PanVK 默认 import
复验 Chromium 156.0.8078.108。两种 SHM 握手各由 MediaCodec 输出 300
帧，页面均到达片尾，最终画面采样一致。GPU 进程实际映射 VA DSO，
进程主线程报告 NoNewPrivs=1、Seccomp=0，同时记录初始化时已有多个
线程。尚需验证 GPU 解码进程的 seccomp 和修补版的 BT.709 像素。
实机对照和进程日志

通用 Chromium 探针的 seccomp_activated 保留全日志语义。
seccomp_activated_process_types 按进程类型列出启用日志，
vaapi_decoder_processes 按 PID 关联 VA 初始化和 seccomp 启用日志。
实机验收仍需在播放中采样解码进程的 /proc。

Chromium 156.0.8078.108 可通过 --gpu-sandbox-start-early 选择已有的
GPU 启动顺序。该开关设置 gpu_sandbox_start_early，并在 Ozone GPU 和
GL 初始化前运行 PreSandboxStartup 与 EnsureSandboxInitialized。Chromium
源码把 ARM Mali 初始化 GL 时创建线程列为使用此顺序的原因。实机基线
日志中的多线程警告对应 InitializeSandbox 的提前返回，发生在
StartSeccompBPF 之前。

提前启动的实机对照沿用 Anland Wayland、默认 PanVK import 和同一个
control socket fixture。GPU 进程记录启用 seccomp-bpf，但随后因
dri_gbm.so 和 libEGL.so.1 权限失败退出，页面未调用 MediaCodec。
后续候选需同时验证 Mali renderer、VA decoder 的实际 PID 与
Seccomp=2、MediaCodec 的 300 个输出帧和页面片尾。
提前启动实机对照

[Mali GPU broker 候选](patches/chromium-wayland-mali-gpu-broker.patch)为
Linux ARM64 VA-API 构建增加路径匹配。浏览器显式选择 /dev/mali0 时，
该规则只读放行 Debian libEGL 和 MMGA Mesa 的两个固定 GBM 安装路径。
Kubuntu 已检查补丁可应用，并用 Chromium 156 的 Clang 22 编译参数、
VA-API 开启和 V4L2 关闭的配置单独构建 broker 对象。ThinLTO 的两个
模块均为 aarch64-unknown-linux-gnu。完整 Chromium 链接、其余驱动
依赖的访问和实机硬解仍待验证。

Kubuntu 的 Debian 13 amd64 KVM 交叉编译使用宿主架构的 Debian `brotli` CLI，
由 [ARM64 构建入口](scripts/build-chromium-arm64.sh) 为 libphonenumber
元数据生成步骤开启。此前该步骤试图在 amd64 编译机执行 ARM64 Brotli 并
返回 `Exec format error`。复验已生成压缩元数据并继续编译 Chromium。
构建复验

[命令行到 GPU preference](https://github.com/chromium/chromium/blob/156.0.8078.108/content/public/browser/gpu_utils.cc#L83) ·
[GPU 初始化顺序](https://github.com/chromium/chromium/blob/156.0.8078.108/gpu/ipc/service/gpu_init.cc#L445) ·
[多线程初始化处理](https://github.com/chromium/chromium/blob/156.0.8078.108/sandbox/policy/linux/sandbox_linux.cc#L365) ·
[GPU broker 文件权限](https://github.com/chromium/chromium/blob/156.0.8078.108/content/common/gpu_pre_sandbox_hook_linux.cc#L629)
