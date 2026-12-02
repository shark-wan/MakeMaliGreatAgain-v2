# Kbase `SET_FLAGS` 与 PID 命名空间失败路径

日期：2026-11-26。本文基于分析基线 `67271f9` 的已提交运行记录、已固定的 Mesa 构建输入，以及公开的 OnePlusOSS/MediaTek 源码镜像；未连接 ADB、未访问 Android 设备，也未更改内核、容器或驱动。

## 结论

普通 Droidspaces 嵌套 PID namespace 中的 `KBASE_IOCTL_SET_FLAGS: ENOMEM` 与 GPU 内存不足不是一回事。Mesa 已完成 kbase CSF 版本握手；随后 `SET_FLAGS` 创建 kbase context。最近的公开 MT6897/r44p1 源码路径与记录的设备 dmesg 相符：kbase 以 `current->tgid` 调用 `find_get_pid()`，而 Linux 在调用者的 active PID namespace 内解析该编号；解析失败返回 `-ESRCH`。kbase context 创建包装层将失败的空 context 映射成 `-ENOMEM`，因此用户态看到 `Cannot allocate memory`。这与已有 dmesg 的 `Failed to get pid pointer` 和 `Common context initialization failed error = -3` 一致。该源码路径对应关系仍是基于公开源码与运行记录的分析，设备实际加载模块及其构建产物是否对应此源码提交尚未验证。

该 ioctl 位于设备初始化/context 创建路径，不是每帧 submit 热路径。它解释普通 PID namespace 下为何无法创建 GPU context；不能解释 host-PID 路径上观察到的 PanVK compute 时间差异。

## 源码路径

项目构建脚本固定 Mesa 基础提交 `5a07217f034b3e50d8c7c7794f97a2df1742613b`，并从 `panvk-kbase-android` 提交 `cf70e02b918e1864cbcd746a7fefa57b96c673ce` 应用 G615/CSF patch profile（输入摘要 `sha256:9feec2a2a9f35bc0b92b8546efc0d25b71ce9388d531890e3614eea8928f6885`）。kbase 后端不是该 Mesa 基础提交原有的文件：补丁树提供 [`src/panfrost/lib/kmod/kbase_kmod.c`](https://github.com/zenithblue-oss/panvk-kbase-android/blob/cf70e02b918e1864cbcd746a7fefa57b96c673ce/patches/kbase-common/files/src/panfrost/lib/kmod/kbase_kmod.c) 与 [`include/drm-uapi/mali_kbase_ioctl.h`](https://github.com/zenithblue-oss/panvk-kbase-android/blob/cf70e02b918e1864cbcd746a7fefa57b96c673ce/patches/kbase-common/files/include/drm-uapi/mali_kbase_ioctl.h)。本机已构建的 patched tree 中对应路径是 `build/panvk/mesa/src/panfrost/lib/kmod/kbase_kmod.c` 和 `build/panvk/mesa/include/drm-uapi/mali_kbase_ioctl.h`；这些是忽略的构建产物，不应作为仓库源码编辑。

`kbase_kmod_dev_create()` 先尝试 CSF `VERSION_CHECK`（ioctl nr 52），再发 `KBASE_IOCTL_SET_FLAGS`（nr 1，`create_flags = 0`）。只有后者成功才继续映射 tracking page 和创建可用设备。项目记录中的 CSF uAPI 1.21 握手成功、紧接着 `SET_FLAGS` 失败，与这条顺序吻合。

最接近目标设备的公开内核源是 OnePlusOSS MT6897 仓库中的 Mali Avalon r44p1：[`context/mali_kbase_context.c`](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/vendor/mediatek/kernel_modules/gpu/gpu_mali/mali_avalon/mali-r44p1/drivers/gpu/arm/midgard/context/mali_kbase_context.c)、[`context/backend/mali_kbase_context_csf.c`](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/vendor/mediatek/kernel_modules/gpu/gpu_mali/mali_avalon/mali-r44p1/drivers/gpu/arm/midgard/context/backend/mali_kbase_context_csf.c)；ioctl/context 包装在 [`mali_kbase_core_linux.c`](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/vendor/mediatek/kernel_modules/gpu/gpu_mali/mali_avalon/mali-r44p1/drivers/gpu/arm/midgard/mali_kbase_core_linux.c)。对应 OnePlus MT6897 内核仓库提交中的 [`kernel/pid.c`](https://github.com/OnePlusOSS/android_kernel_oneplus_mt6897/blob/c90a943feed12176302cd479087bf7aa955486e4/kernel/pid.c) 与 [`kernel/fork.c`](https://github.com/OnePlusOSS/android_kernel_oneplus_mt6897/blob/c90a943feed12176302cd479087bf7aa955486e4/kernel/fork.c) 展示 PID 编号创建及 namespace 内查找语义。

源码调用链：

1. Mesa `kbase_kmod_dev_create()` 完成 CSF 版本握手，发出 `KBASE_IOCTL_SET_FLAGS`。
2. kbase `kbase_api_set_flags()` 调用 `kbase_file_create_kctx()`，后者创建 context。
3. `kbase_context_common_init()` 保存 `current->tgid` 并用 `find_get_pid()` 查找；当前 PID namespace 无该编号时返回 `-ESRCH`（`-3`）。CSF context init 表将这一步标记为 `Common context initialization failed`，失败后 `kbase_create_context()` 返回空指针。
4. ioctl 包装层把 context 创建失败映射成 `-ENOMEM`，Mesa 以 `strerror(errno)` 打印 `Cannot allocate memory`。

本机记录将设备识别为 OPD2407 / MT6897 / Mali-G615 MC6、Linux 6.1.134、CSF uAPI 1.21；host-PID A/B 记录的原厂驱动版本为 `v1.r44p1`。公开 OnePlusOSS r44p1 源码比 Reno13 Pro 的同 SoC 镜像更贴近目标。版本边界是 Mesa kbase backend 源码注释声明目标范围 `r32p0–r44p0`，而本机原厂记录为 `r44p1`；host-PID 运行证明当前已测到的 UAPI 路径兼容设备，但不证明所有 r44p1 ioctl/结构都已核对。当前记录也没有运行内核/模块 build ID 与源码提交的对应关系，故不宣称已逐字节确认设备加载的内核二进制来自上述提交。

## 性能证据与边界

[`docs/PERF-OFFSCREEN-VULKAN.md`](PERF-OFFSCREEN-VULKAN.md) 记录了同一 offscreen compute workload 的四轮交替 A/B（每轮 20 帧）：原厂 GPU timestamp p50 为 `18.77–20.08 us`，PanVK 为 `198.77–395.92 us`，比值 `10.5–21.1x`。两边记录相同 `timestampPeriod`（`76.923080 ns/tick`）和 64 位有效计数器。PanVK submit-call p50 反而较短（`6.46–11.62 us`，原厂 `32.54–114.08 us`）；`submit+fence` 墙钟约 `0.5–1.2 ms`，不能与 GPU timestamp 混为一谈。

该 A/B 在 host-PID 路径运行，GPU context 创建成功；它与普通 PID namespace 的 `SET_FLAGS` 启动失败是两个独立问题。timestamp 仅覆盖 command buffer 内 marker 区间，不是 Wayland/KWin 端到端延迟。20 个样本的 p50 取较低中间样本（index 9），不是两个中间样本的平均值；原始逐帧日志未随仓库提交，无法重算。频率未锁定，没有逐帧 devfreq、CSF trace 或机器 ISA。因此数据说明这个 workload 上存在性能差异，不足以归因到 ISA、CSF 调度、DVFS 或 `SET_FLAGS`。

主线证据入口：[`RUNTIME-hostpid.md`](../RUNTIME-hostpid.md)、[`docs/PERF-OFFSCREEN-COMPUTE-ANALYSIS.md`](PERF-OFFSCREEN-COMPUTE-ANALYSIS.md)、[`docs/PERF-OFFSCREEN-VULKAN.md`](PERF-OFFSCREEN-VULKAN.md)、[`scripts/build-panvk.sh`](../scripts/build-panvk.sh)。

## 下一步验证

在精确打包的 ext4 rootfs 中，以 host-PID 运行 `vulkaninfo --summary`，只验证 GPU/Vulkan 枚举与初始化，不启动 Anland，也不将此项视为桌面显示验收。该验证尚未运行。

## OPD2407 r44p1 源码补丁（2026-11-28）

[本仓补丁](../patches/kbase/0001-r44p1-reference-context-thread-group-directly.patch)
把 [Droidspaces-Mali 的 r38p1 实现](https://github.com/ravindu644/Droidspaces-Mali/blob/4b8f978c38bd7c0c34a16d588aca362c2c1086d0/patches/kernel/0001-mali_kbase-r38p1-create-contexts-from-inside-a-pid-n.patch)
的 context 引用逻辑移植到 OnePlusOSS MT6897 r44p1 `76792af3`。
现有 `mmdrop()`、`put_task_struct()` 清理路径继续配对。OOM 日志
路径独立于创建 context，本补丁范围限于 context 初始化。

已在 Kubuntu 对固定提交运行 `git apply --check`。实机当前内核为
`6.1.134-android14-11-o-gd252f36df142-dsext`，本机已有构建的
kernel release 为 `6.1.134-android14-11-o-g64347b9905bc`。
重建模块前需核对正在运行的 GKI 输入和模块符号 CRC。
本次只验证源码补丁适用性，未构建模块、刷机或重启，嵌套 PID
namespace 的 GPU 验证仍依赖后续匹配内核候选。
