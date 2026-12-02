# 同源离屏 Vulkan compute timing probe

## 交付范围

- `tests/perf/compute-timing.c`：固定 16 KiB storage buffer、1024 个 workgroup、
  `local_size_x=4`、2048 个输出 lane 的整数递推负载；输入、CPU 参考值和 GPU
  输出都校验。
- `tests/perf/compute_recurrence.comp`：Android Mali 与 Debian PanVK 共用同一份
  SPIR-V，不使用图形管线、WSI 或 DMA-BUF。
- `scripts/build-compute-perf.sh`：JOBS=1；生成 glibc 与 Android bionic 两个
  二进制，记录 SPIR-V/二进制 sha256。
- `scripts/run-compute-perf.sh`：`build`、`device-info` 可离线运行；`arm` /
  `panvk` 只有在 `MMGA_GPU_SLOT_ACK=1` 时才会进入执行路径。
- `patches/perf/0001-compute-timing.patch`：对固定参考仓
  `tests/compute/compute.c` 的最小补丁，增加固定输入、timestamp query pool
  和 submit/wait 墙钟。

## 可复现命令

```bash
cd /root/mmga-sessions/perf
./scripts/run-compute-perf.sh build
./scripts/run-compute-perf.sh device-info
```

GPU 段已在总指挥分配的独占时段执行；下节记录实际 arm/panvk 交替 A/B，
而不是待执行的模板命令：

```bash
MMGA_GPU_SLOT_ACK=1 MMGA_FRAMES=20 MMGA_WARMUP=2 ./scripts/run-compute-perf.sh arm
MMGA_GPU_SLOT_ACK=1 MMGA_FRAMES=20 MMGA_WARMUP=2 ./scripts/run-compute-perf.sh panvk
```

使用 `--timestamps broad|compute|per-dispatch|off` 做计量对照。默认 `broad` 保留
top-of-pipe 到 bottom-of-pipe 的基线。`compute` 在 dispatch 前后写入
`VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT` 时间戳。`per-dispatch` 在批首和
每次 dispatch 后写入相同阶段的时间戳，GPU 统计覆盖整批。`off` 关闭
timestamp query，保留 submit 和 fence 墙钟。各模式执行同一 dispatch 和输出校验。
运行脚本通过 `MMGA_TIMESTAMPS` 选择模式。

`--barrier none|execution|memory` 控制相邻 dispatch 之间的显式依赖。
`none` 是默认值。`execution` 加入 compute → compute 执行等待，`memory`
额外指定 shader write → shader read。各 dispatch 仍使用独立 SSBO slice，
这样可以测量显式依赖的成本。包装器对应变量为 `MMGA_COMPUTE_BARRIER`。
1.4 GHz 真机对照

批处理版本可通过 `MMGA_COMPUTE_DISPATCHES` 选择一次 submit 内的独立 dispatch 数
（1–64），用 `MMGA_RECURRENCE_LOCAL_SIZE` 构建指定工作组（4、16、32、64、128）。
构建和运行都传入相同的 workload 与工作组设置。以下构建和运行选项组合可
复现本轮的递推优化和同频带宽测试。运行包装器分别用 `arm` 和 `panvk` 模式，
按实际设备传入 `ANDROID_SERIAL` 和 PanVK stage。

```bash
MMGA_RECURRENCE_LOCAL_SIZE=64 ./scripts/run-compute-perf.sh build
MMGA_RECURRENCE_LOCAL_SIZE=64 MMGA_COMPUTE_DISPATCHES=64 ./scripts/run-compute-perf.sh arm
MMGA_COMPUTE_WORKLOAD=vector-add ./scripts/run-compute-perf.sh build
MMGA_COMPUTE_WORKLOAD=vector-add MMGA_COMPUTE_MEMORY_TYPE=0 ./scripts/run-compute-perf.sh panvk
```

affine 递推可在构建与运行时设置 `MMGA_RECURRENCE_UNROLL=8`，将每次
循环展开为 8 步，共执行 256 步。默认值为 `1`，对应原始 shader。

```bash
export MMGA_RECURRENCE_LOCAL_SIZE=64 MMGA_COMPUTE_DISPATCHES=64
export MMGA_TIMESTAMPS=off MMGA_RECURRENCE_UNROLL=8
./scripts/run-compute-perf.sh build
./scripts/run-compute-perf.sh arm
./scripts/run-compute-perf.sh panvk
```

沿用上节的 GPU 运行环境变量。带宽对照用一次 96 MiB vector-add，默认
在计时外上传和读回。探针输出 `PERF-MEMORY` 行，列出各 memory type 的标志
和对 storage buffer 的兼容性。按各侧实际的 type 编号分别传入
`MMGA_COMPUTE_MEMORY_TYPE`；省略时使用第一个兼容的主机可见类型。
OPD2407 固定频点矩阵

固定 Mesa 的 CSF 实现把 broad 模式的起点写入 vertex/tiler 和 compute
subqueue，终点写入 fragment 和 compute subqueue。比较 narrow compute
时间戳和无 query 的墙钟，可以测试多 subqueue 取样是否影响测得的差距。
实机分析须保留各侧的逐轮回读、boot ID、内核故障窗口和运行顺序。

Kubuntu 上用 llvmpipe 跑通三种模式：同一 queue family，每种模式
5 个测量帧；三份 16 KiB 回读一致，`off` 不报告 GPU 时间。Android
API 34 和 Debian ARM64 两个探针由 Clang/LLD 17 编译，使用同一个
通过 `spirv-val --target-env vulkan1.1` 的 affine SPIR-V（SHA-256
`c846763850887831c78e9c9430c72230fdc14657f724ca1a6a5a39f546728808`）。
下列文件已传到 Debian 的
`/root/MakeMaliGreatAgain/build/perf/timestamp-probe.m88ZqVcC/` 并核对哈希；
还没有在 OPD2407 上运行这两个探针。

| ARM64 探针 | SHA-256 |
| --- | --- |
| `compute-timing-android-arm64` | `6cb0656beda5ab614a0db61dc905a73f23525fdef6844303a0af5aff9bdb4e6d` |
| `compute-timing-debian-arm64` | `e4f18f24d606d6f737bcce4d86a97662f021a1996c062b2b74fb4fc4635ca743` |

## 验证记录

- OPD2407 设备只读信息已落在 `build/perf/device-info-*.txt`：OPD2407、
  MT6897、Android 16、内核 6.1.134、`/dev/mali0` 与
  `/dev/dma_heap/system` 存在；SELinux 当前为 Permissive。
- 本机 llvmpipe 已验证 probe 的输入、输出和 timestamp 路径可用；该结果不构成
  Mali/PanVK 性能数据。
- Android 交叉编译使用本机 clang-19 + NDK sysroot + 显式
  `-resource-dir`/`-rtlib=compiler-rt`；`qemu-x86_64` 路径因 binfmt 解释器
  缺失未采用。

## Droidspaces-Mali 参考评估

固定提交
`4b8f978c38bd7c0c34a16d588aca362c2c1086d0` 的缓存位于
`/root/MakeMaliGreatAgain/build/anland/droidspaces-mali-reference`。可复用的
部分是其 KMD PID-namespace 修补、DRM render-node 说明、libhybris Vulkan
DMA-BUF 导出/导入与 Wayland sync 补丁；不能作为本分支性能基线的原因是：它
基于 Mali-G57/MT6835、Zink+libhybris，而当前主线是 Mali-G615 上的 PanVK
on kbase，且该仓的 glmark 数字包含超时/部分场景，没有 GPU timestamp 或同源
A/B 语义。其 `session/mali-gpu.env` 可作为环境参考，不复制为本分支默认配置。

## 边界

本 probe 只测 offscreen compute 的 GPU timestamp、submit syscall 墙钟和
fence 完成墙钟；不推导 Wayland 提交、合成延迟、显示帧率或回压。下表 A/B
数字只覆盖本 probe 的 compute 执行区间与短时提交/完成成本，不能当作
KDE Wayland 上屏性能或端到端延迟。

## 真机 A/B 结果（OPD2407，2026-11-25 09:30–09:32Z，独占 6 分钟时段）

命令：`MMGA_GPU_SLOT_ACK=1 MMGA_FRAMES=20 MMGA_WARMUP=2 ./scripts/run-compute-perf.sh arm|panvk`
依次交替 arm → panvk 四轮。每组均为 16 KiB SSBO、1024×1×1 workgroup、
`local_size_x=4`、2048 输出 lane × 256 步整数递推。

| 轮次 | arm GPU 中位数 | panvk GPU 中位数 | panvk/arm GPU 比 | arm submit 中位数 | panvk submit 中位数 |
|---|---:|---:|---:|---:|---:|
| 1 | 19.31 µs | 393.62 µs | 20.4× | 107.69 µs | 11.62 µs |
| 2 | 18.77 µs | 395.92 µs | 21.1× | 32.54 µs | 6.77 µs |
| 3 | 20.08 µs | 387.08 µs | 19.3× | 114.08 µs | 6.46 µs |
| 4 | 18.85 µs | 198.77 µs | 10.5× | 80.00 µs | 9.46 µs |

四轮 GPU 比值范围为 **10.5–21.1×**；不能把第 4 轮的低值排除后概括成统一
倍数。

- arm = stock Bionic `/system/lib64/libvulkan.so` → `vulkan.mali.so`，
  `driver_id=9`（`VK_DRIVER_ID_ARM_PROPRIETARY`），`v1.r44p1`。
- panvk = runtime `c9c3be7` host-PID 入口 + `source.7Qqq6gXI/stage`，
  `driver_id=20`（`VK_DRIVER_ID_MESA_PANVK`），Mesa `26.3.0-devel`。
- 两个驱动 `timestampPeriod=76.923080 ns/tick`、`timestampValidBits=64`，
  使用同一时间基准，GPU 列可直接换算比较。
- 正确性：8/8 轮 `PERF-OUTPUT verified=1`，FNV 哈希
  `e448262a52476ba9`；dump sha256
  `2066acb5e9f105a011c33694047c57b410acac3e2a0b9b98b8e75f82860fd9f6`，
  与本机 llvmpipe 输出逐字节相同。
- 热状态：8 轮起止读数 25.0–28.6 °C，无降频写入、无频率或 thermal 设置改动。

### 临时结论（仅限本 probe 语义）

在这条固定 offscreen compute 上，GPU timestamp 的 TOP_OF_PIPE→
BOTTOM_OF_PIPE 区间显示：PanVK 前三轮约 387–396 µs、第 4 轮 198.77 µs；
原厂约 18.8–20.1 µs。对应比值为 10.5–21.1×。该 timestamp bracket 只覆盖
command buffer 内的 GPU 执行区间（本负载即 dispatch 本身），**不含
`vkQueueSubmit` 的 CPU 成本，也不含 CPU 侧 `vkWaitForFences` 墙钟**。

PanVK 的 `vkQueueSubmit` 调用本身更便宜（约 6.5–11.6 µs vs
32–114 µs），`submit+fence` 墙钟两组相近（约 0.5–1.2 ms），说明墙钟被
宿主机 CPU 争用和驱动提交开销掩盖；GPU timestamp 与 wall clock 回答的是
不同问题，不能把前者当作完整帧延迟。

**缺口：** panvk 第 4 轮 GPU 中位数降到 198.77 µs（前三轮 387–396 µs），
同时 max 热区从 `soc_max` 28.6 °C 切回 25.0 °C 的电池区，说明 DVFS/时钟
态或热区选择发生了漂移，但未做频率设置、无法在该次会话内定因。因此四轮
比值应记为 **10.5–21.1×，DVFS 态未锁**。此结果仅覆盖 offscreen compute
的 launch 开销与短时 GPU 执行，不推导 Wayland 提交、合成、显示延迟或吞吐。

### 日志位置（未入库，`build/` 已忽略）

- A/B 摘要：`build/perf/logs/ab-{arm,panvk}-{1..4}.txt`
- 完整日志：`build/perf/logs/{arm,panvk}-2026*.log`
- 输出 dump：`build/perf/{arm-result,panvk-result,llvmpipe}.raw`
- 设备只读信息：`build/perf/device-info-20261125T092303Z.txt`

## 非线性递推对照

固定循环中的仿射递推 `x = a*x + b` 可以在模 2³² 下合成为一次仿射变换。
Kopper 候选的 Valhall dump 显示 PanVK 保留了 256 次循环。用
`MMGA_COMPUTE_RECURRENCE=nonlinear` 构建两端时，每次迭代另加
`x ^= x >> 13`，生成同源 SPIR-V 以及同步更改的 CPU 参考值。
默认 affine 配置及运行入口继续使用 `build/perf/`，对照版位于
`build/perf/nonlinear/`。比较同一变体的 Android 和 Linux 二进制输出。
