# MakeMaliGreatAgain

MakeMaliGreatAgain 为 Android 上的 Droidspaces Linux 容器接入 Mali GPU。v2.0 在 Ubuntu 26.04 ARM64 运行 KDE Plasma Wayland，经 Anland 5.24 显示桌面，并通过 Android MediaCodec 提供硬件视频编解码。

## 设备支持

v2.0.0 已在 OnePlus Pad（OPD2407，天玑 8350 / Mali-G615）上验证。安装要求匹配的 ColorOS 固件、原厂 Mali Kbase 模块、KernelSU、Droidspaces 7.2.0 和原版 Anland 5.24。其他 Mali 设备可先采集 GPU、Kbase UAPI、页大小和内核标识，再做实机资格验证。[设备配置与移植步骤](docs/mmga-v2-driver-selection.md)

其他 Mali 设备先准备可恢复的原厂启动镜像和 root ADB，运行能力探针，再按 GPU、Kbase UAPI、页大小和内核 ABI 选择 Mesa 和 Android 模块。即使同为 G615，OPD2407 的 Kbase 内核适配和 JNI 也需要设备匹配。[其他 Mali 设备的准备与刷入教程](docs/v2-device-install.md#其他-mali-设备)

| 功能 | OPD2407 实测 |
| --- | --- |
| Vulkan、OpenGL 和 GLES | Mesa 27 PanVK + Kraid、Zink。通过 Wayland 绘制、Xwayland GLX 像素回读和 610 秒 Vulkan/Zink 并发测试。 |
| 桌面显示 | KWin/Plasma 经 Wayland DMA-BUF 和 Anland 上屏，由 Android 管理物理显示。 |
| OpenCL | clvk 通过 65,536 元素计算和回读。 |
| 视频与音频 | FFmpeg 经 VA-API 调用 MediaCodec，验证了 AVC、HEVC、VP9 和基础 AV1 硬解，以及 AVC Main/High 和 HEVC Main 硬编。mpv 硬解与 Anland 双向 PCM 通过测试。 |

Chrome 是 v2.0.0 的默认浏览器，发行验收中的视频走软件解码。Chrome GPU 沙箱内硬解、部分 AV1 码流、完整 Vulkan / OpenCL CTS 和容器内 DRM/KMS 直出仍待验证或实现。[媒体验收](codec/v2-media-qualification.md) · [GPU 能力范围](READMEv2.0.md#2026-12-02--vulkan-百分比与-linux-gpu-能力核查)

## 构建和安装

v2.0.0 的公开源码和构建产物说明在 [GitHub Release](https://github.com/shark-wan/MakeMaliGreatAgain-v2/releases/tag/v2.0.0)。Ubuntu 容器使用下方的构建步骤在本地组装。

首次安装和升级前，按机型核对启动条件，并保留可启动的旧容器和模块。[OPD2407 刷入与回滚](docs/v2-device-install.md#opd2407-刷入)

1. 在 Linux 构建机准备签名校验过的 Ubuntu Server ARM64 底包、四组容器运行包，以及 OPD2407 的 Kbase、Anland JNI 和 MediaCodec 构建产物。[源码和构建输入](docs/v2-source-build.md)
2. 用 KernelSU Manager 安装单个集成 v2 ZIP 并重启 Android。保留原版 Anland 5.24 APK，让模块加载匹配的 JNI。
3. 在 Droidspaces 以 `mmga-v2` 为容器名导入完成校验的 rootfs。为稀疏 ext4 镜像选择至少 16 GiB。首次进入 Plasma 后修改镜像预置的账户密码。[安装和验收](docs/mmga-v2-rootfs-release.md)

容器启动后，从构建机运行验收脚本。它默认连接 `127.0.0.1:5555` 的 root ADB，也可用 `--serial` 指定 USB 设备。

```bash
scripts/test-mmga-v2.sh mmga-v2 build/guest-report
```

## 性能

同一台 OPD2407 上，只切换 Wayland WSI 的缓冲区路径，Zink 从 SHM 的 18–19 FPS 升至 DMA-BUF 的 83–87 FPS，Android 实际呈现间隔 p95 从约 48.5 ms 降至 20.8 ms。[WSI 对照](evidence/opd2407-ubuntu2604-v2-20261201/display-pacing-wsi-ab/README.md)

以同机 Android 原厂 Vulkan 为 100%，离屏图形探针在两种查询设置下分别达到 100.4% 和 100.1%，逐轮范围均跨 100%。每次提交 4 次和 16 次 dispatch 的计算负载分别达到 80.6% 和 72.7%。[图形 A/B](perf/evidence/opd2407-v2-final-graphics-ab-20261202/README.md) · [计算 A/B](evidence/opd2407-vulkan-ab-v2-20261201/README.md)

## 开发

- [v1 到 v2 的代码、设计和第三方来源](docs/v2-provenance.md)
- [许可证与上游代码](docs/v2-licenses.md)
- [v2.0 开发日志](READMEv2.0.md)
- [Vulkan 原厂对照复测](perf/vulkan-ab.md)
