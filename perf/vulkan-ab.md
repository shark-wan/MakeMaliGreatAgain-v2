# Vulkan 原厂与 PanVK 同机对照

`scripts/run-vulkan-ab.py` 在 Android 原厂 Vulkan loader 和指定的 Droidspaces
PanVK ICD 上运行同一份 SPIR-V。每轮反转执行顺序。探针校验回读，脚本核对两个
二进制打印的内嵌 SPIR-V SHA-256、设备 ID、驱动 ID、Boot ID 和容器 mount
namespace。每个进程分别热身和统计，结束后保留逐帧数据、原始日志、驱动哈希及进程
前后的温度、频率和负载快照。新出现的可识别 GPU fault 会中止整组测试。

先准备 Linux ARM64 Vulkan 头文件和 loader 链接库、ARM64 C 编译器、Android
NDK 以及 `glslangValidator`（x86_64 主机也可用 NDK 自带的 `glslc`）。
`--build` 在测量前生成探针，之后可以复用同一 bundle。下面示例使用本机
x86_64 主机和 ARM64 的 sysroot；`ARM64_LIBDIR` 指向其中包含
`libvulkan.so.1` 的目录。

```bash
CC=aarch64-linux-gnu-gcc \
ANDROID_NDK_ROOT="$NDK" \
LINUX_VULKAN_HEADERS="$VULKAN_HEADERS" \
LINUX_VULKAN_LIBDIR="$ARM64_LIBDIR" \
scripts/run-vulkan-ab.py --build --container mmga-v2 \
  --panvk-icd /usr/share/vulkan/icd.d/mmga-panvk.json --cpu 4
```

ADB 默认使用 `127.0.0.1:5555`，主机可用 `--serial` 指定 USB 序列号。指定
的容器需已运行，ICD manifest 使用容器内绝对路径，其 `library_path` 可使用绝对
路径或相对于 manifest 的文件路径。默认按 Linux UID/GID
9000 运行 PanVK，补充组采用容器 `/dev/mali0` 的 GID。换用其他用户时传入
`--uid`、`--gid` 或 `--groups`。脚本自行清理两侧测试目录。

| 路径 | 比较意义 |
| --- | --- |
| 原厂 Android 与容器 PanVK，默认 compute | 无查询的 `submit_ns` 定位 Vulkan 调用和提交开销。 `wait_ns` 含 kbase 调度、GPU 执行、同步及 CPU 唤醒。 `wall_ns` 覆盖从提交开始到 fence 返回。 |
| 同一任务启用 `--timestamps compute` | Vulkan 阶段标记间的时间可用于同驱动诊断。跨驱动解释前应确认 timestamp 域、标记语义和负载频率。 |
| `--control-icd` 指向同提交、同构建参数的第二个 PanVK ICD | 两个 PanVK 路径复用同一容器、二进制、UID 和 launcher。只更换待验证补丁的构建可定位该补丁组的影响。三路各跑至少六轮可覆盖全部位置。 |
| `--compare-kraid` | 使用同一个构建了 Kraid 的 Mesa ICD，分别设为 `PAN_USE_KRAID=all` 和 `none`，其余条件一致。两侧关闭 Mesa disk shader cache，测量预热后的帧。 |
| `--compare-guest-user MMGA` | 以同一 UID、GID 和补充组，比较宿主 PID 启动器与 Droidspaces 容器 PID。机器须支持容器 PID 下的 Kbase 初始化。身份文件记录两侧 PID namespace，采用较小的首次试跑验证设备状态。 |
| `--compare-pidns` | 复用同一启动器、容器文件系统和用户身份。额外通过 `--fork-pidns` 将对照进程放入新 PID namespace，实测确认 namespace 已切换。取样开始于探针内部，fork 发生在计时之前。 |
| `--dispatches 4` | 每次提交 4 次计算 dispatch，各自写入独立缓冲区切片。使用 `1`、`4`、`16` 分组重跑，观察工作量增长时固定提交与 fence 成本的占比。每组都核对全部输出。 |
| `--workload graphics` | 同一张离屏纹理的渲染、拷贝和回读用于对照 PanVK 图形管线，默认启用 timestamp。 |
| `--workload graphics --graphics-no-timestamps` | 保持渲染、拷贝、barrier 和回读，移除 Vulkan 查询指令及结果读取。与有查询的试验分别运行，使用提交时间和 fence 墙钟检查查询对两端的影响。 |
| `--workload graphics --trace-gpu-frequency` | 在独立 tracefs 实例读取可用 GPU 频率事件。逐帧 `submit_mono_ns` 和 `fence_mono_ns` 使用与追踪一致的 `CLOCK_MONOTONIC`。 |

测量独立 ICD 时，`--library-path` 可指定包所需的额外库目录，
`--drirc-config-dir` 指向该包的 Mesa 驱动默认配置。两项参数对所有 PanVK
试验统一生效，参数与 ICD 库的 SHA-256 写入 `identity.json`。

频率追踪保存原始事件、各 CPU 的缓冲区统计和 Android 内核报告的事件格式。
应检查是否丢失事件，再分析提交到 fence 之间和相邻测试帧之间的时钟变化。
`power/gpu_frequency` 和 MediaTek GED 事件报告状态改变或策略输出，需验证
设备上的事件单位。一次观测不到频率事件的区间仍可能已经运行在某个频率。
[Linux ftrace 的实例与时钟](https://docs.kernel.org/trace/ftrace.html)

现阶段该入口覆盖直接 Vulkan 离屏路径。Zink、Wayland 和 Anland 上屏、视频
及 OpenCL 各自使用对应路径的负载和观测点。项目代码开销的归因应来自只改动
一个变量的对照。原厂与 PanVK 的差距同时包含用户空间驱动、编译、调度及同步
差异。复测时用同一 Android 构建和屏幕状态，固定两端 CPU，保持桌面空闲，
保留原始频率和热状态。试验的前后频率快照只反映采样时刻，分析 GPU 时间时
仍需负载内频率或硬件计数器。配对结果逐轮用进程样本中位数相除。

Vulkan 时间戳语义见 [Khronos Vulkan 规范的 Queries 章节](https://docs.vulkan.org/spec/latest/chapters/queries.html)。
