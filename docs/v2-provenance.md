# v1 到 v2 的代码与来源

v1 在 OPD2407 上打通 Debian 13、Mali Kbase、PanVK/Zink、Anland 5.24、MediaCodec 和 OpenCL。v2 保留这条运行路径，更新 Mesa 和容器底包，并把 Android 启动过程拆成可独立验证的组件。

| 组件 | v1 沿用内容与 v2 改动 | 源码来源 |
| --- | --- | --- |
| PanVK / Zink | v1 在 Mesa 26.3 上补齐 Kbase 等待与同步、CSF helper 地址及无 DRM 节点时的 Wayland Kopper。v2 在 Mesa 27 Kbase 分支沿用 sync-file 释放、CQS 等待和 Kopper 补丁，自带 64-bit helper 修复，MMGA 另补 C11 label 并启用 Kraid。 | [v1 上游补丁基线](https://github.com/zenithblue-oss/panvk-kbase-android/tree/cf70e02b918e1864cbcd746a7fefa57b96c673ce) · [v2 基线、补丁和构建](panvk-v2-source-qualification.md) |
| Kbase / KernelSU | v1 的 OPD2407 内核模块只修正 Kbase context 初始化处的 TGID 参数。v2 沿用该模块，并将设备探测、适配器检查和运行期加载拆开。集成 ZIP 统一调度四个 Android 组件。 | [Droidspaces LKM 的 PID namespace 设计参考](https://github.com/misaka5202/droidspaces-lkm/blob/89cbefcc214e6386fa6ea6fc67dadb22e2b1a064/extra/mali_nsfix/mali_nsfix.c) · [MMGA 内核实现](../kernel/opd2407-mali-pidns/) · [v2 模块](../android/mmga-v2/) |
| Anland | 沿用原版 Anland APK 的 JNI 覆盖、刷新率切换和 fence 修复。v2 把 JNI 生命周期独立出来，移植 KWin 后端到 Ubuntu 26.04 的 KWin / Xwayland 源码包，并在合格驱动上默认选择 DMA-BUF。 | [Anland 5.24 固定提交](https://github.com/SuperTurtleDev/anland/tree/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30) · [JNI 补丁](../patches/anland/) · [KWin / Xwayland 构建](../scripts/build-v2-anland-debs.sh) |
| VA-API / MediaCodec | 沿用 Termux:VA Android daemon 协议和容器侧软管线 VA-API 前端。v2 将 MediaCodec 服务拆为独立组件，加入硬编能力目录、显式 EOS 和可选 HEVC Main 10 P010 回读。 | [Mesa 与 Termux:VA 源码锁](../vaapi/sources.lock) · [桥接补丁](../vaapi/patches/) · [v2 媒体验收](../codec/v2-media-qualification.md) |
| OpenCL | 沿用 clvk/clspv 运行时及 Mali 计算回读。v2 在 Ubuntu rootfs 使用独立 OpenCL ICD，调用同一个 Mesa 27 Vulkan ICD。 | [clvk 与 clspv 源码锁](../opencl/sources.lock) · [打包与验证](../opencl/README.md) |
| 容器镜像 | v1 的 Debian `kde-full` 配方沿用 Goldzxcbug 的构建布局，保留其 MIT 文本。v2 使用签名的 Ubuntu Server ARM64 底包、Kubuntu 元包及 Droidspaces 导入预设。 | [v1 配方与版权](../rootfs/opd2407/kde-full/) · [Droidspaces 导入配置](https://github.com/ravindu644/Droidspaces-OSS/tree/cdadb9eb5d0f86aacffff60776333e6f6b73a30a) · [v2 Ubuntu 配方](../rootfs/ubuntu2604/) |
| 计算基准 | 采用 `panvk-kbase-android` 的 compute 探针为起点，加入提交、等待和回读计时，并让 Android 原厂 ICD 与 PanVK 使用同一计算负载。 | [上游探针](https://github.com/zenithblue-oss/panvk-kbase-android/blob/cf70e02b918e1864cbcd746a7fefa57b96c673ce/tests/compute/compute.c) · [MMGA 探针](../tests/perf/compute-timing.c) · [测量步骤](../perf/vulkan-ab.md) |

MaliBridge、bionic-vulkan-wrapper、malisx2、Tessera 和 vulkan-wsi-layer 提供 Vulkan 转接、Kbase 诊断和 WSI 的对照路线。v2 发行构建采用 PanVK Kbase 和 Mesa 自带的 Wayland WSI。droidspaces-media-decode 用于对照浏览器调用 VA-API 的方法。

## 许可与设备输入

上游源码按各自路径保留许可证与版权。Anland 和 Termux:VA 的项目许可为 GPL-3.0，clvk/clspv 为 Apache-2.0，MMGA 的 OPD2407 内核模块标记为 GPL-2.0-only。Mesa、KWin、Xwayland 及其中的补丁按对应源码文件和包的许可处理。需单独核对未附带许可声明的 MMGA 自有实现及复制文件。

原厂 Android 固件、原版 APK、Mali 内核驱动和厂商 Vulkan ICD 由设备或原始发行方提供。设备构建和性能对照使用这些输入，固定条件见[源码构建说明](v2-source-build.md)。

## 版本记录

v1 的 Debian 13 交付日志与当时的代码一起保存在 `544612deb1d850494d8c5b2050cbf7d39afbd778`。v2.0.0 交付对应 `d0050ebe493478658e6bb793b1d9872b3799eb7d`。当前分支的后续验收、变更与修复见 [v2 开发日志](../READMEv2.0.md)。
