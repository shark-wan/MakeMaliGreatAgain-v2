# OPD2407 最终 Ubuntu 归档的图形 A/B

2026-12-02 北京时间，在同一 Android boot 和最终 Ubuntu `mmga-v2` 容器上，分别做启用和关闭 Vulkan timestamp query 的两组图形对照。每组六轮，以均衡顺序比较 Android 原厂 r44p1、Mesa 27 Kraid 开启和关闭。每次固定 CPU 4，预热 20 帧、采集 30 帧并回读同一组 320×180 RGBA_UINT 渲染结果。两组三路共 36 个进程、1,080 个测量帧均通过，两个探针程序使用同一份 SPIR-V，两个 PanVK 路径共用发行 ICD。

下表为配对逐轮中位数的比值，括号内为六轮范围。

| 对照 | 带 timestamp | 关闭 timestamp |
| --- | ---: | ---: |
| Kraid 开启 ÷ 原厂，提交到 fence 墙钟 | 0.996×（0.975–1.050×） | 0.999×（0.993–1.023×） |
| Kraid 开启 ÷ 原厂，CPU 队列提交 | 0.423×（0.416–0.428×） | 0.453×（0.421–0.474×） |
| Kraid 开启 ÷ 原厂，GPU timestamp 区间 | 2.358×（2.334–2.400×） | — |
| Kraid 开启 ÷ 关闭，提交到 fence 墙钟 | 1.004×（0.974–1.071×） | 1.003×（0.976–1.048×） |
| Kraid 开启 ÷ 关闭，GPU timestamp 区间 | 0.989×（0.980–1.093×） | — |

两种测法的墙钟比均跨 1，CPU 队列提交则持续低于原厂。带查询时，PanVK 记录的 render 标记区间中位是原厂的 2.579×，copy 标记区间为 1.901×。关闭查询会移除 GPU 标记，墙钟关系基本相同。GPU 标记区间仅覆盖该探针选用的阶段，其跨驱动差异仍可能包含标记执行与同步实现。该离屏负载排除了 Zink、KWin 和 Anland 的显示链路。

36 个 trace 的缓冲区和每 CPU 丢失统计均为零。按 Kbase 设备级通知，265 MHz 占两组已知 submit→fence 时间的 98.0% 与 94.8%。同一通知流也在部分进程记录了更高频率，起始状态未知时段保留在原始汇总中。没有单 context 的物理频率驻留数据。

[带查询的逐轮配对](queried/paired-ratios.tsv) · [关闭查询的逐轮配对](no-queries/paired-ratios.tsv) · [带查询的时钟对齐](queried/frequency-alignment.json) · [关闭查询的时钟对齐](no-queries/frequency-alignment.json) · [复测方法](../../vulkan-ab.md)
