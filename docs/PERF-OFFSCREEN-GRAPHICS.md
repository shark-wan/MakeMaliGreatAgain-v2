# Offscreen graphics A/B and presentation timing contract

日期：2026-11-25
分支：`team/perf-render`

## 结论与边界

本轮交付一个与 compute probe 分离的固定 offscreen graphics A/B。stock Mali 与 PanVK
使用同一份 vertex/fragment SPIR-V、同一分辨率 `320x180`、同一格式
`VK_FORMAT_R8G8B8A8_UINT`、同一 offscreen layout barrier 与同一 host readback。
五帧 Linux llvmpipe 预检全部 `verified=1`，但这不是 Mali 性能、Wayland 上屏或延迟结果，
只证明 probe 的图形输出、同步、tick 采集与报告路径可执行。

GPU devfreq 只读采样先枚举 `/sys/class/devfreq`、要求 `cur_freq` 可读，再在每个未计 warmup
帧的 submit 前与 fence 后打印 `cur_freq/min_freq/max_freq/governor`。脚本和 probe 不写频率、
governor、热控或任何 Android 状态。

## 固定 workload 与校验

- `tests/perf/graphics_pattern.vert`：无顶点缓冲的全屏三角形。
- `tests/perf/graphics_pattern.frag`：整数运算生成逐帧、逐像素确定值，输出 `uvec4`。
- `tests/perf/graphics-timing.c`：一个 pixel-perfect color attachment、显式 barrier、
  `vkCmdCopyImageToBuffer`、host readback、逐像素 CPU 对照、FNV-1a 帧哈希与聚合 dump。
- 每帧三个 GPU timestamp：begin、render 后、copy+host visibility 后；同时输出原始 tick 和
  换算 ns。submit 墙钟只包住 `vkQueueSubmit`，wall 墙钟从调用前到 `vkWaitForFences` 返回。
- `--expect arm|panvk` 要求 ARM vendor `0x13b5` 与设备名含 `Mali-G615`；llvmpipe 只能通过
  `--expect llvmpipe`。

同源构建命令：

```bash
JOBS=1 /root/mmga-sessions/perf-render/scripts/build-compute-perf.sh
```

该构建生成同一组 SPIR-V header，链接 glibc 与 Android 34 bionic 两个 graphics binary。
2026-11-25 构建产物：

| 产物 | SHA256 |
|---|---|
| `graphics_pattern.vert.spv` | `e37d0dca1f6fccefef89a4b49735ed6e99e4997d806d7c5e8b4a8f2945d83646` |
| `graphics_pattern.frag.spv` | `60e5efdaba89f7a575d99b410fdeb121f14937069b9bf8e746ecdbfc12fabeda` |
| `graphics-timing-linux` | `9212b6c382a847b2a5847277ac4a537968ef4cb8d94afcb526f30d4d99ce1810` |
| `graphics-timing-android` | `8e365e6f267cad5c8c752fed99ba3a42092ac9cba8a7d7efdd5b708011213141` |

## Linux 软件预检（llvmpipe）

命令：

```bash
build/perf/graphics-timing-linux --expect llvmpipe --warmup 2 --frames 5 \
  --dump build/perf/logs/graphics-llvmpipe-5frames.raw
```

结果：`PERF-GRAPHICS-PASS`，5/5 帧 `PERF-GRAPHICS-FRAME ... verified=1`；五个
`begin_tick < render_tick < end_tick` 且帧间严格递增。`R8G8B8A8_UINT`、`320x180`、
230400 bytes/帧、warmup=2、frames=5、timestampValidBits=64。llvmpipe 的
`timestampPeriod=1.0 ns/tick`、submit 中位数 77231 ns、total GPU 中位数 16773923 ns
只证明计时管道，不能与 Mali 数值比较。

| frame | begin_tick | render_tick | end_tick | render_ns | copy_ns | total_ns | verify |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 0 | 34834089277690 | 34834098617460 | 34834101729767 | 9339770 | 3112307 | 12452077 | PASS |
| 1 | 34834111961383 | 34834117157690 | 34834118502306 | 5196307 | 1344616 | 6540923 | PASS |
| 2 | 34834125781998 | 34834138071613 | 34834142555921 | 12289615 | 4484308 | 16773923 | PASS |
| 3 | 34834171076767 | 34834186657383 | 34834188200767 | 15580616 | 1543384 | 17124000 | PASS |
| 4 | 34834199431536 | 34834216440844 | 34834220519306 | 17009308 | 4078462 | 21087770 | PASS |

原始日志 SHA256 `7f5eea4c94860a0e9542d393a1d8753954e6078938403cf35e58a23839f9eb8c`；
dump SHA256 `7b8577593a0108cfb2ed362dfd98468310a428fb69fc9aa2313acb9ca4c7cff5`，
聚合帧哈希 `0xde2fac5da156c843`。日志和 dump 是 `build/` 内的临时证据，未提交；
提交包含可复现源码、固化构建和本节摘要。

## Anland 5.24 / KWin 6.3.6 现有呈现时序

只读输入为 `SuperTurtleDev/anland` tag 5.24 /
`715e8e08c246d0f1808a39c3d2d27e53d9ea8a30`，以及 Debian KWin
`4:6.3.6-1+deb13u1` 的 Anland overlay。主仓当前只读提交：
`124778f8ee494c02f7790cd201357beb611d99ad`。以下 call site 来自本项目共享 build tree，不是新拉取的在线版本。

1. **KWin submit ingress**：`AnlandOutput::present()` 从 EGL layer 取 render-done fence，
   调用 `AnlandBackend::presentFrame(fence)`。返回成功只表示 handed to consumer，源码明确写
   `SUBMITTED, not presented`。见 `kwin-6.3.6/src/backends/anland/anland_output.cpp:228-257`。
2. **render-done fence**：`anland_scene_legacy_present()` 将 fence 交给
   `anland_device_pageflip()`；该 fence 在 Android consumer 侧作为 `queueBuffer` 的参数，
   让 SurfaceFlinger 等 GPU 写完成。它证明 GPU producer 完成，不证明 scanout 完成。
3. **consumer ingress / queue**：Android consumer 在 `select_dmabuf()` 后等待 producer 的
   render-done socket 消息，记录 `completion_ns`，再调用 `queueBuffer`，记录
   `queued_ns`。`completion_to_queue` 是 Android ingress 加 queue 调用成本。见
   `consumers/anland_v5/.../native_consumer.c:1305-1318`。
4. **consumer feedback**：surface buffer 再次被 `dequeueBuffer` 后才返回 producer 的
   buffer-ready；`buffer_reuse` 是 queue 到下一次 dequeue 的复用间隔，不可当显示时间。
5. **KWin completion**：`AnlandOutput::onFramePresented()` 收到 scene 的 PRESENTED 后调用
   `completeFrame()`；后者用 `std::chrono::steady_clock::now()` 填充 `OutputFrame::presented()`，
   模式为 `PresentationMode::VSync`。见 `anland_output.cpp:331-363`。
6. **Wayland feedback**：KWin `wp_presentation` 向客户端声明 `CLOCK_MONOTONIC`，
   `PresentationTimeFeedback::presented()` 发送 flags
   `HW_CLOCK | HW_COMPLETION | VSYNC`。见 `wayland/presentationtime.cpp:21-24,64-87`。
   当前 Anland backend 的 PRESENTED 时间没有从 Android/SurfaceFlinger 的物理 presentation
   timestamp 取得，而是 consumer 确认后的本地 steady_clock；因此公式上 maps to CLOCK_MONOTONIC
   on Linux，但语义仍是 compositor acknowledgement / software completion，不是物理 scanout。

## 可核查计时点与对照设计

建议在后续真机会话同时记录下列字段，字段名保持单调时钟 ns 并附 `clock_id`：

| 计时点 | 采集位置 | 证明什么 | 不能证明什么 |
|---|---|---|---|
| `render_submit_ns` | KWin `presentFrame` 前，`CLOCK_MONOTONIC` | producer 已提交 GPU work | 已完成 |
| `fence_signal_ns` | sync_file POLLIN / fence wait 后 | producer GPU 写完成 | 已 queue 或 scanout |
| `consumer_recv_ns` | `refresh_done()` 收到消息后 | Anland ingress 完成 | SurfaceFlinger 接收 |
| `surface_queue_ns` | `queueBuffer` 返回后 | Android 已接收 buffer+fence | 物理显示 |
| `buffer_dequeue_ns` | 同 slot 下一次 `dequeueBuffer` 后 | buffer 可复用 | 上帧显示时刻 |
| `kwin_presented_ns` | `OutputFrame::presented()` 实参 | compositor 反馈路径完成 | 物理 scanout |
| `wp_feedback_ns` | 客户端 `wp_presentation_feedback.presented` | 客户端收到 KWin feedback | 面板已显示 |

对照必须让 stock Mali 与 PanVK 使用同一 SPIR-V、viewport/scissor、格式、布局转换、提交次数、
fence wait 和 readback；每组先 warmup 再交替采样，输出 dump hash 必须相同。建议同时保留：
`vkQueueSubmit` 调用墙钟、`vkWaitForFences` 完成墙钟、GPU render/copy/total tick、
`/sys/class/devfreq/*/cur_freq` 只读首尾与每帧样本、热区温度、loadavg 与 CPU affinity。
报告需将 GPU execution、CPU submit、fence completion、Android ingress、SurfaceFlinger queue、
KWin feedback、物理 display 分层列出，不得用一个比值代替下游延迟。

## 当前 compute 10.5-21.1x 假设（仅可离线分辨）

原有 `docs/PERF-OFFSCREEN-VULKAN.md` 的比值来自同一 compute SPIR-V 的 GPU timestamp，
但第 4 轮 PanVK 从约 388-396 us 降到 198.77 us，stock 稳定约 18.8-20.1 us。
可核查的分类如下：

- **已排除**：输入或输出不同、SPIR-V 不同、host readback 拷贝占主导。已有 8/8 输出
  hash 相同且 16 KiB dump 一致；timestamp bracket 只覆盖 command buffer 执行。
- **不能由现有数据判定**：GPU 频率/DVFS、温控、队列争用、驱动 shader 翻译质量、CSF 调度、
  cache 状态和 driver CPU 开销。频率采样当时未记录在被比较的 timestamp 区间内，
  不能只凭 10.5-21.1x 归因。
- **可由 shader dump 离线初筛**：检查 PanVK 是否把 256 步整数递推展开为同类标量指令、是否
  产生额外的循环/分支/边界检查、是否改变 workgroup/register/spill 策略。若离线汇编的
  指令形态与 stock 近似，则优先怀疑运行状态、内存访问或驱动调度；若出现明显展开/寄存器压力，
  才进入 shader 生成路径。
- **必须真机 A/B 才能确认**：同一 shader dump 下的 GPU tick、submit、fence、GPU frequency
  同帧夹取、热状态和交替轮次。不得直接试写频率来“修复”比值。

本轮不产生 Mali/PanVK 新性能结论，也不修改 Android、fence、显示或频率。

## 来源

- SuperTurtleDev/anland `legacy` tag 5.24，commit
  `715e8e08c246d0f1808a39c3d2d27e53d9ea8a30`；本地只读 build tree
  `/root/MakeMaliGreatAgain/build/anland/consumer.JAdZCIGc`。
- KWin `4:6.3.6-1+deb13u1` Anland overlay，本地只读 build tree
  `/root/MakeMaliGreatAgain/build/anland/build.yNIRs3vh/rootfs/build/kwin-6.3.6`。
- 主仓共享证据提交 `124778f8ee494c02f7790cd201357beb611d99ad` 中的 `docs/anland-display-validation.md` 与
  `docs/kwin-card0-contract.md`。
- Linux llvmpipe `Mesa 25.0.7-2+deb13u1 (LLVM 19.1.7)`；本机 Vulkan instance `1.4.309`。
