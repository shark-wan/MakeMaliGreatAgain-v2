# MakeMaliGreatAgain

MakeMaliGreatAgain 为 Android 上的 Droidspaces Linux 容器接入 Mali GPU。v2.0 在 Ubuntu 26.04 ARM64 运行 KDE Plasma Wayland，经 Anland 5.24 显示桌面，并通过 Android MediaCodec 提供硬件视频编解码。

## 设备支持

v2.0.0 已在 OnePlus Pad（OPD2407，天玑 8350 / Mali-G615）上验证。安装需要匹配的 ColorOS 固件、原厂 Mali Kbase 模块、KernelSU、Droidspaces 7.2.0 和原版 Anland 5.24。[OPD2407 设备配置](docs/mmga-v2-driver-selection.md)

其他 Mali 设备先准备原厂启动镜像和 root ADB，再用能力探针匹配 GPU、Kbase UAPI、页大小和内核 ABI。即使同为 G615，也要单独核对 Kbase 适配和 Anland JNI。[其他 Mali 设备的准备与刷入](docs/v2-device-install.md#其他-mali-设备)

| 功能 | OPD2407 v2.0.0 实测 |
| --- | --- |
| Vulkan、OpenGL 和 GLES | Mesa 27 PanVK + Kraid、Zink。通过 Wayland 绘制、Xwayland GLX 像素回读和 610 秒 Vulkan/Zink 并发测试。 |
| 桌面显示 | KWin/Plasma 经 Wayland DMA-BUF 和 Anland 上屏，由 Android 管理物理显示。 |
| OpenCL | clvk 通过 65,536 元素计算和回读。 |
| 视频与音频 | FFmpeg 经 VA-API 调用 MediaCodec，验证了 AVC、HEVC、VP9 和基础 AV1 硬解，以及 AVC Main/High 和 HEVC Main 硬编。mpv 硬解与 Anland 双向 PCM 通过测试。 |

v2.0.0 默认使用 Chrome，验收中的视频走软件解码。浏览器硬解需要独立复测。部分 AV1 码流、完整 Vulkan 和 OpenCL CTS、容器内 DRM/KMS 直出仍待验证或实现。[媒体验收](codec/v2-media-qualification.md) · [GPU 能力范围](READMEv2.0.md#2026-12-02--vulkan-百分比与-linux-gpu-能力核查)

## 构建和安装

旧版预构建 rootfs 已撤回。v2.0.0 Release 仍提供源码、OPD2407 KernelSU 安装包和校验清单。[v2.0.0 Release](https://github.com/shark-wan/MakeMaliGreatAgain-v2/releases/tag/v2.0.0)

1. 用当前源码和签名校验过的 Ubuntu Server ARM64 底包构建 rootfs。候选配方沿用 Goldzxcbug 的 KDE 包表，安装简体中文、Fcitx5 拼音和 Mozilla APT 版 Firefox。[源码和构建输入](docs/v2-source-build.md)
2. 按固件和设备配置核对模块。在 KernelSU Manager 安装 OPD2407 ZIP，保留原版 Anland 5.24，再重启 Android。[刷入与回滚](docs/v2-device-install.md#opd2407-刷入)
3. 在 Droidspaces 新建 `mmga-v2`，导入校验过的 rootfs，为稀疏 ext4 镜像选择至少 16 GiB。首次进入 Plasma 后修改预置密码，验收前保留原容器。[安装和验收](docs/mmga-v2-rootfs-release.md)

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
