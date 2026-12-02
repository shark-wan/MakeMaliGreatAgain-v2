# 许可证与上游代码

MMGA 自有且未另行标注的代码和文档采用 [MIT](../LICENSE)。有 SPDX、版权头、随附许可证或来自上游的代码，按各文件和上游项目的许可处理。

| 路径 | 许可和来源 |
| --- | --- |
| [kernel/opd2407-mali-pidns](../kernel/opd2407-mali-pidns/) | 模块源码标记为 GPL-2.0-only。Droidspaces LKM 的设计参考见[来源说明](v2-provenance.md)。 |
| [patches/panvk](../patches/panvk/)、[Mesa VA-API 补丁](../vaapi/patches/) | 保留 Mesa 源文件的许可和版权。Mesa 多数文件采用 MIT，具体以源码为准。 |
| [patches/anland](../patches/anland/)、[Termux:VA 补丁](../vaapi/patches/) | Anland 和 Termux:VA 采用 GPL-3.0。KWin 和 Xwayland 的发行源包带有各自的版权和许可文件。 |
| [opencl/patches](../opencl/patches/) | clvk 和 clspv 采用 Apache-2.0。LLVM 和其他 OpenCL 构建输入以固定上游版本的许可为准。 |
| [clients/browser/patches](../clients/browser/patches/)、[VA-API 测试补丁](../vaapi/tests/) | Firefox、Chromium 和 FFmpeg 补丁涉及的上游代码按各文件的许可处理。 |
| [codec](../codec/)、[vaapi/tests](../vaapi/tests/) | 探针、测试和脚本按各文件 SPDX 处理，包含 GPL-3.0-or-later 和 MIT。 |
| [Debian KDE 配方](../rootfs/opd2407/kde-full/)和 [Ubuntu KDE 包表](../rootfs/ubuntu2604/install-gold-kde.sh) | 保留上游 Goldzxcbug 的 [MIT 文本](../rootfs/opd2407/kde-full/LICENSE-Goldzxcbug)与[版权说明](../rootfs/opd2407/kde-full/NOTICE)。 |
| [tests/perf/compute-timing.c](../tests/perf/compute-timing.c) | 保留 panvk-kbase-android 作者的 MIT 声明。 |

通用许可文本见 [LICENSES](../LICENSES/)。设备厂商固件、原版 APK、Mali 模块和厂商 Vulkan ICD 由设备或原始发行方提供。需要的固定构建输入见[源码构建说明](v2-source-build.md)，v1 到 v2 的归属见[项目来源](v2-provenance.md)。
