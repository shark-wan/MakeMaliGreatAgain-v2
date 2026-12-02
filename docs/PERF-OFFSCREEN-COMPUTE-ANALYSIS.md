# Offscreen compute 性能差异诊断

日期：2026-11-26；检查基线：`00d0748de09f38da2e76b99d1316ee96a3b189bf`，分支 `perf/offscreen-vulkan-diagnosis`

## 摘要

2026-11-25 的同源 compute A/B 记录显示，在固定的 Mali-G615 offscreen workload
上，PanVK 的 GPU timestamp 中位数为原厂 Android Mali 的 **10.5–21.1 倍**。
这证明该 workload 的 GPU 时间存在显著差异，不证明 PanVK 的 ISA、CSF 调度或
DVFS 中任何一项是根因。PanVK 各轮自身也有明显波动；现有记录没有与每帧时间戳
配对的 GPU 频率、调度 trace 或 machine-ISA dump，不能据此作根因归属。

## 检查范围与证据状态

本分析对照了：

- [compute probe](../tests/perf/compute-timing.c) 与
  [compute shader](../tests/perf/compute_recurrence.comp)
- [构建脚本](../scripts/build-compute-perf.sh)、原厂和 PanVK 执行脚本
- [既有 A/B 记录](PERF-OFFSCREEN-VULKAN.md)
- [既有 graphics timing 诊断](PERF-OFFSCREEN-GRAPHICS.md)

此 worktree 没有 `build/` 目录。忽略的构建目录中没有可复核的
`compute_recurrence.spv`、生成的 SPIR-V header、probe binary、原始逐帧日志、输出
dump 或 Mali machine-ISA / PanVK shader dump。既有 A/B 文档记录了这些产物当时的
路径和摘要，但原始文件不在本 worktree，因此本文将测量数字作为已提交的实验记录，
不声称从原始样本重新计算或独立验证了中位数、散布和 hash。

构建脚本从同一个 `.comp` 文件生成一份 SPIR-V header，再分别编入 Android 和
glibc binary；既有记录也报告两边输出 hash 与 dump 相同。这建立了同源 workload
的设计依据，但当前缺少 SPIR-V 文件及其 SHA-256，无法在本 checkout 中重新核对
实际测试所用字节。即使 SPIR-V 完全相同，两个驱动仍会各自编译为不同的目标 ISA。

## Workload 事实

按已提交的 probe 与 shader 源码，单个 dispatch 的输入固定为：

- 一个 16 KiB storage buffer，共 4096 个 32-bit word；前后各 2048 word。
- `1024 × 1 × 1` workgroup，每个 workgroup 的 `local_size_x=4`，共 4096 个
  invocation。
- 前 2048 个 invocation 直接返回；后 2048 个 invocation 各读取对应的前半区
  word，执行 256 步 `uint` 递推
  `v = v * 1664525 + 1013904223`，再写入后半区。
- 因而每次 dispatch 有 2048 个输出，各自具有 256 步数据依赖链；输入和输出区域
  分离，warmup 与测量帧重复使用同一 buffer。
- 输入、输出及 CPU 参考值都会校验。probe 不创建 graphics pipeline、image、WSI
  或 DMA-BUF，也不在 GPU timestamp 区间内做 CPU readback。

这是一条窄而确定的整数 compute microbenchmark，不代表通用 compute、3D 渲染、
Zink、Wayland present 或端到端桌面延迟。递推链具有串行数据依赖；它能暴露该代码
形态下的执行延迟，却不能单独代表吞吐型 shader 的行为。

## 测量记录

既有记录使用 2 个 warmup 和每次运行 20 个测量帧，按 arm → PanVK 交替四轮。表中
数字是记录的每轮 GPU `p50`、每轮 `vkQueueSubmit` 墙钟 `p50` 和比值：

| 轮次 | 原厂 GPU p50 | PanVK GPU p50 | PanVK / 原厂 | 原厂 submit p50 | PanVK submit p50 |
|---|---:|---:|---:|---:|---:|
| 1 | 19.31 µs | 393.62 µs | 20.4× | 107.69 µs | 11.62 µs |
| 2 | 18.77 µs | 395.92 µs | 21.1× | 32.54 µs | 6.77 µs |
| 3 | 20.08 µs | 387.08 µs | 19.3× | 114.08 µs | 6.46 µs |
| 4 | 18.85 µs | 198.77 µs | 10.5× | 80.00 µs | 9.46 µs |

两边记录的 `timestampPeriod` 均为 `76.923080 ns/tick`、有效位数均为 64，故表中
比较的是同一单位换算后的时间差；这里比较 duration，不要求两个驱动的 timestamp
计数器 epoch 相同。时间戳在 command buffer 中位于 pipeline/descriptor bind 之前
及 dispatch 之后，区间反映 GPU 时间线上两个 timestamp 之间的命令执行与等待，
不是 shader 的纯 ALU cycle 计数。它不包含 CPU `vkQueueSubmit` 调用时间或
`vkWaitForFences` 的 CPU 墙钟时间。

probe 对 20 个值报告 `p50` 时，排序索引是
`floor((n - 1) * 50 / 100)`；`n=20` 时取 0-based index 9，即较低的中间样本，
而不是两个中间样本的平均值。逐帧日志缺失，无法评估这一取值约定对各轮数字的
影响，也无法计算置信区间。

正确性记录为 8/8 次通过，输出 FNV hash 为 `e448262a52476ba9`，16 KiB dump 的
SHA-256 为
`2066acb5e9f105a011c33694047c57b410acac3e2a0b9b8e75f82860fd9f6`。这些是既有文档
记录的结果；本 worktree 没有 dump 可再次比对。

## 可以得出的结论

- 对这个固定 workload，记录中的 PanVK GPU timestamp 每轮均高于原厂；比值范围是
  **10.5–21.1×**，不能只挑前三轮概括，也不应把它外推为桌面帧延迟。
- 原厂 GPU p50 四轮维持在 `18.77–20.08 µs`；PanVK 从前三轮的
  `387.08–395.92 µs` 变到第四轮的 `198.77 µs`。PanVK 自身轮间变化是需要解释的
  现象，但不是某一种根因的证据。
- 记录中的 PanVK `vkQueueSubmit` p50 低于原厂；这与 GPU timestamp 的差异是不同
  指标。submit 较快不能证明 GPU 执行效率较高，也不能解释 GPU timestamp 的差异。
- 既有报告称 `submit+fence` 墙钟约为 `0.5–1.2 ms`，与 GPU timestamp 不是同一
  区间。该墙钟不能代替 GPU 时间，也不能据此拆分 CPU、GPU 和调度成本。
- 既有记录报告测试期间没有写入频率或 thermal 设置，并记录了约 `25.0–28.6 °C`
  的起止热区读数；probe 代码只采集整次运行开始和结束时的最高热区，没有每帧 GPU
  `cur_freq`。热区读数或热区名称变化不能单独证明频率变化、降频或 DVFS 是原因。

## 根因仍未知

| 方向 | 当前能确认的事实 | 缺少的证据，因此不能下的结论 |
|---|---|---|
| 目标 ISA / shader codegen | 两个实现接收同源 shader 的设计相同；PanVK 与 ARM proprietary driver 会分别编译 shader。 | 没有本次构建的 SPIR-V、PanVK 生成 ISA / 编译统计，也没有原厂驱动的对应 ISA。无法判断循环展开、指令选择、寄存器压力、spill 或调度差异。即便取得 PanVK ISA，也未必能取得闭源原厂驱动 ISA。 |
| CSF / GPU 调度 | 目标设备使用 Mali-G615；GPU timestamp 显示两 marker 之间存在长短差异。 | 没有 PanVK/Kbase/CSF trace、队列等待、抢占或硬件计数器。无法把 marker 间隔归因于 CSF 调度、队列争用、命令处理或 shader 本身。 |
| DVFS / thermal | PanVK 的第四轮时间较前三轮短；记录只有运行前后热区读数，未修改频率。 | 没有按帧配对的 GPU devfreq `cur_freq`、governor 和 thermal 状态。未写频率不等于频率固定；轮间差异不能证明时钟升降或 thermal throttling。 |
| cache / 其他运行状态 | 每帧重复同一小型 buffer 和递推 workload。 | 没有 cache 计数器、同一时段的其他 GPU 使用量或调度 trace。无法排除 cache 状态及其他运行时因素，也无法量化其影响。 |

因此，当前准确结论是“**已观察到 workload 特定的 GPU 时间差异，根因未定**”。
特别是 10.5–21.1× 不能直接写成“PanVK ISA 慢”“CSF 有问题”或“DVFS 导致”。

## 后续诊断所需证据

这些是未来诊断所需输入；本次检查没有连接 ADB、访问设备或运行 GPU workload：

1. 保存本次使用的 `.comp`、SPIR-V、两个 probe binary、逐帧日志和 hash，使测量输入
   与结果可以复核；记录 Mesa commit、profile 和构建选项。
2. 对 PanVK 收集 shader compiler 各阶段的 dump、目标 ISA 和寄存器/spill 统计；若
   原厂驱动无法导出 ISA，就明确记录这一可观测性边界，不以 SPIR-V 代替机器码。
3. 后续受控 A/B 中只读采集每帧附近的 GPU devfreq `cur_freq`、governor、thermal
   读数和系统负载，与同一帧 GPU timestamp 对齐；不需要为诊断写频率或 thermal 设置。
4. 保留逐帧原始值并对等长样本报告中位数定义、分位数和离散度，以确认 PanVK 的
   轮间变化是否可复现。
