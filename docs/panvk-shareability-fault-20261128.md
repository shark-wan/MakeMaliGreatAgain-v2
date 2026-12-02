# OPD2407 的 PanVK GPU_SHAREABILITY_FAULT

完整 CSF 补丁栈的 Anland/KWin 测试 首次保留了可解码的 `GPU_SHAREABILITY_FAULT`。故障状态 `0x20c00488` 携带有效地址，但 ASID 无效。r44p1 的 `kbase_mmu_gpu_fault_interrupt()` 在 ASID 无效时把同一状态和地址交给全部用户 address space 的 fault worker。随后终止 KWin、其他图形进程及其 CSF group。KWin 的等待和 fence 超时属于这个故障链，具体发出访问的 context 仍未知。[OnePlusOSS r44p1 fault 处理源码](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/vendor/mediatek/kernel_modules/gpu/gpu_mali/mali_avalon/mali-r44p1/drivers/gpu/arm/midgard/mmu/backend/mali_kbase_mmu_csf.c)

DroidDeck 的记录把 G610 的 shareability fault 和 GPU 队列超时列为未解决问题，并另行记录了已修复的 CSF helper 地址截断。当前固定的 PanVK profile 和 Droidspaces-Mali 的 Git HEAD 分别仍是 `cf70e02b918e1864cbcd746a7fefa57b96c673ce` 和 `4b8f978c38bd7c0c34a16d588aca362c2c1086d0`。Droidspaces-Mali 已上屏的方案使用 libhybris。它的 Plasma 修复针对 libhybris Wayland event queue 和 Android WSI 的 surface 生命周期，当前 PanVK/Zink 路径使用 Mesa 的 EGL/Vulkan WSI。[DroidDeck 日志](https://github.com/The412Banner/droiddeck-nonadreno-drivers/blob/421d99e4ef2b2cf0e2e51728bdc28225fc38c51a/PROGRESS_LOG.md) · [Droidspaces-Mali 的 Plasma 记录](https://github.com/ravindu644/Droidspaces-Mali/blob/4b8f978c38bd7c0c34a16d588aca362c2c1086d0/story/07-zink-for-the-whole-session.md)

先前从 KWin fdinfo 读到 Android 端的五个输出 buffer 来自 `mtk_mm-uncached`，尺寸 2800×2000，pitch 11200，分配大小 22401024。既有的 离屏测试 覆盖 `system` 和 `mtk_mm`，其默认测试尺寸是 64×64。扩展后的 [Zink EGLImage 探针](../tests/zink-dmabuf.c) 能分别控制 heap 与尺寸，检查 native fence 和首末像素。用同一 ICD 对照 `system` 与 `mtk_mm-uncached`，再把尺寸从 64×64 改为 2800×2000，能单独检验 exporter 和尺寸。由 Android gralloc 分配并在另一个 GPU context 使用的同一 buffer 需要另行对照。[既有 gralloc FD 采样](anland-live-display-debug-20261127.md)

当前 Mesa 的 kbase DMA-BUF import 默认请求 `BASE_MEM_COHERENT_SYSTEM`，并有 `PANVK_KBASE_IMPORT_CLEAR` 和 `PANVK_KBASE_IMPORT_SET` 诊断开关。r44p1 在设备支持 CPU coherent 时可为前者设置 inner/outer shareable PTE。GPU uncached 会走独立的 MEMATTR 分支并去掉 shareability bits。这些开关会影响进程内的多类导入，现阶段保留驱动默认值。[OnePlusOSS r44p1 region flags](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/vendor/mediatek/kernel_modules/gpu/gpu_mali/mali_avalon/mali-r44p1/drivers/gpu/arm/midgard/mali_kbase_mem.c)

## 记录故障虚拟地址对应的 BO

OPD2407 `.700` 的 tracefs 自带 `mali_mmu_page_fault_grow` 和 `dma_fence` 事件。前者记录普通 MMU 页增长，后者可提供 fence timeline 和序号。当前 tracefs 事件缺少普通 DMA-BUF import 的 VA、inode、exporter 和标志组合。运行中的 `mali_kbase_mt6897_r44` 未暴露模块 BTF。2026 年 12 月 1 日实机记录

在 ARM64 上用 `MMGA_BUILD_PANVK_BO_TRACE=1 scripts/build-panvk.sh` 生成诊断版。构建目录的 `BUILD-PROVENANCE.txt` 会记录可选补丁哈希。仅为要观察的进程设置 `PANVK_KBASE_BO_TRACE=1`，从该进程启动时采集 stderr 日志，并保留 Android boot ID、容器 PID namespace 与宿主 PID 对照。正常构建默认不应用诊断补丁。[源码](../patches/panvk/0006-trace-kbase-bo-lifetime.patch)

`event=alloc` 记录 `mmap` 后的 `gpu_va`、映射 `bytes`、ioctl 返回值 `ioctl_va`、请求及返回标志、DMA-BUF inode 与可从 fdinfo 读取的 exporter。`ioctl_va` 可以是 `mmap` cookie。`event=free_begin` 记录释放开始的时刻；该记录本身无法证明内核已撤销映射。用同一 boot 的时钟锚点、进程身份、`ctx_fd` 和 `handle` 配对，按 `gpu_va <= fault_va < gpu_va + bytes` 查找故障前仍可能存活的对象。`ctx_fd` 是进程本地描述符，无法直接和故障日志中的 AS 编号对应。地址重合给出候选对象，内核实际 PTE 和发起上下文仍需独立证据。
