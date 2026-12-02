# OPD2407 GPU 频率事件

OPD2407 的 Android 16 内核在 tracefs 公布以下三种事件。字段来自实机 tracefs，单位和发出时机来自 OnePlusOSS 的 OnePlus Pad Android 16 分支 `oneplus/mt6897_b_16.0.0_oneplus_pad`，锁定提交 `76792af3e1fefabd34be6dd684bfc9facc4d5b17`。

| 事件 | 字段 | 发出时机 |
| --- | --- | --- |
| `power/gpu_frequency` | `state` 为 kHz，`gpu_id` 为 Kbase 时钟索引 | Mali r44p1 时钟管理器把以 Hz 表示的速率传给监听器，并除以 1000 发出 tracepoint。GPU active 时发出已知速率，idle 时可发出 `state=0`。 |
| `ged/GPU_DVFS__Frequency` | `virtual_stack`、`real_stack`、`real_top` 均为整数 MHz | 常规路径读取 GED 的 stack/top getter，除以 1000。GPU 低于最低 OPP 时，getter 可沿用上次 OPP。FDVFS 路径用 GPUEB SRAM 批读均值作为 `virtual_stack`，另外两列读取当前 gpufreq 的 stack/top。 |
| `ged/GPU_DVFS__Policy__Frame_based__Frequency` | `target` 和 `floor` 为 kHz，`target_opp` 为 OPP 索引 | 帧策略在发起 DVFS commit 前记录计算目标、当轮降频下限和选定的 OPP。 |

源码位置

- [Mali r44p1 Kbase active/idle 事件与 kHz 换算](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/vendor/mediatek/kernel_modules/gpu/gpu_mali/mali_avalon/mali-r44p1/drivers/gpu/arm/midgard/backend/gpu/mali_kbase_clk_rate_trace_mgr.c#L239-L321)
- [GED 事件字段定义](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/kernel/kernel_device_modules-6.1/drivers/gpu/mediatek/ged/include/ged_tracepoint.h#L36-L55)及[帧策略字段](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/kernel/kernel_device_modules-6.1/drivers/gpu/mediatek/ged/include/ged_tracepoint.h#L162-L181)
- [常规与 FDVFS 事件分支](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/kernel/kernel_device_modules-6.1/drivers/gpu/mediatek/ged/src/ged_dvfs.c#L1234-L1259)及[常规路径的 OPP 回退](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/kernel/kernel_device_modules-6.1/drivers/gpu/mediatek/ged/src/ged_gpufreq_v2.c#L432-L491)
- [GPUEB 批读与缺样回退](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/kernel/kernel_device_modules-6.1/drivers/gpu/mediatek/ged/src/ged_eb.c#L594-L680)及[以 MHz 表示的 OPP 上限](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/kernel/kernel_device_modules-6.1/drivers/gpu/mediatek/ged/src/ged_gpufreq_v2.c#L96-L109)
- [帧策略频率计算、选定 OPP 和 commit](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/kernel/kernel_device_modules-6.1/drivers/gpu/mediatek/ged/src/ged_dvfs.c#L2190-L2289)及 [GPUFREQ 的 OPP kHz 定义](https://github.com/OnePlusOSS/android_kernel_modules_and_devicetree_oneplus_mt6897/blob/76792af3e1fefabd34be6dd684bfc9facc4d5b17/kernel/kernel_device_modules-6.1/drivers/gpu/mediatek/gpufreq/v2/include/gpufreq_v2.h#L215-L222)

分析时按时钟索引使用 Kbase 的状态变化事件，并保留第一条已知状态之前的未知区间。GED 策略事件提供目标变化的时间点，GED FDVFS 批读采样混合了一个区间内的历史频率。估算驻留需要核查实际启用的事件来源、trace 缓冲区丢失状况和起始状态。

将 `run-vulkan-ab.py --workload graphics --trace-gpu-frequency` 的原始目录
交给离线分析脚本。脚本按每次提交与 fence 的 `CLOCK_MONOTONIC` 时间对齐，
并分开统计 trace 全部事件与测量窗口内的事件。

```bash
python3 perf/analyze-opd2407-frequency.py "$vulkan_ab_output" >frequency-summary.json
```

`kbase_state_by_clock_index` 累计各 Kbase 通知状态覆盖的提交到 fence 时间。
`unknown_ns` 保留第一条 Kbase 通知之前的时间，`idle_ns` 单列状态 0。
采集没有任何 Kbase 通知时，时钟映射为空。缓冲区遗失事件时，保留原始事件
数量与丢失计数，对齐统计设为 `null`。GED 事件单独计数，避免将策略目标与
实际状态混算。trace 文本的时间戳通常精确到微秒，窗口包含提交边界并排除
fence 边界。此公开 trace 反映整个设备的时钟通知，无法将事件归属到特定 Vulkan
队列。[Linux ftrace 计数器与输出格式](https://docs.kernel.org/trace/ftrace.html)

OPD2407 原厂与 Kraid 的两轮图形短测
保留了六次进程的原始 trace、计数和时钟对齐结果。可确定状态的提交到 fence
区间都对应 Kbase 的 265 MHz 通知。
