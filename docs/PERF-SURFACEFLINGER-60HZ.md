# OPD2407 同 60 Hz VkCube 对照

使用 [clvk-3 Debian 13 KDE 候选](../evidence/opd2407-kde-clvk3-rootfs-20261129/README.md) `mmga-kde-clvk3-20261129`，以及 Kubuntu 保留的同源 VkCube 双端工件。原生路径此前运行于 60 Hz，Anland 路径为 50 Hz。本轮以两边都实际运行于 60 Hz 为纳入条件，分别采集各自 SurfaceFlinger layer 的呈现间隔和 ready→present 时长。上游源头、KWin 和 consumer 的跨进程关联需要额外埋点。见 [采样语义](PERF-SURFACEFLINGER.md)和 上次对照。

## 设置和恢复

在 Kubuntu 的一个专用 Bash 进程执行。`SERIAL` 设为选定的 root ADB 设备，`OUT` 设为新建的本机采样目录，`BOOT` 设为预检确认的 boot ID。开始前确认主 Debian PID、候选已停止、Android launcher 在前台、测试 APK 当前未安装，且本轮内核监视可读。采用已有 [KDE runner](../scripts/run-opd2407-kde-soak.sh) 的 GLES/Vulkan fault 条件和 `dmesg -W` 监视。任何新故障或 boot ID 变化时终止当前采样和后续负载，仍尝试恢复持久 settings。

```bash
set -Eeuo pipefail
mkdir -- "$OUT"
adb=(adb -s "$SERIAL")
device() { timeout -k 2s 12s "${adb[@]}" shell -T "$@"; }
[[ $(device cat /proc/sys/kernel/random/boot_id) == "$BOOT" ]]
android_user=$(device am get-current-user)
[[ $android_user =~ ^[0-9]+$ ]]

refresh_settings() {
    device settings --user "$android_user" list system |
        awk -F= '$1 == "min_refresh_rate" || $1 == "peak_refresh_rate"' | LC_ALL=C sort
}

refresh_settings > "$OUT/refresh-before.txt"
printf '%s\n' "$android_user" > "$OUT/android-user.txt"
awk -F= '$2 !~ /^[0-9]+([.][0-9]+)?$/ && $2 != "Infinity" {exit 1}' \
    "$OUT/refresh-before.txt"

restore_refresh() {
    local status=$? key entry
    trap - EXIT
    trap '' INT TERM
    set +e
    if (( ${probe_installed:-0} )); then
        device am force-stop org.mmga.displayprobe || status=1
        timeout -k 2s 20s "${adb[@]}" uninstall org.mmga.displayprobe || status=1
        device input keyevent KEYCODE_HOME || status=1
    fi
    if [[ -n ${touch_idle_original:-} ]]; then
        device dumpsys oplus_vrr_service oti "$touch_idle_original" \
            > "$OUT/touch-idle-restore.txt" || status=1
        device dumpsys oplus_vrr_service > "$OUT/oplus-vrr-after.txt" || status=1
        [[ $(touch_idle_state "$OUT/oplus-vrr-after.txt") == "$touch_idle_original" ]] || status=1
    fi
    for key in min_refresh_rate peak_refresh_rate; do
        entry=$(awk -F= -v key="$key" '$1 == key {print; exit}' "$OUT/refresh-before.txt")
        if [[ -n $entry ]]; then
            device settings --user "$android_user" put system "$key" "${entry#*=}" || status=1
        else
            device settings --user "$android_user" delete system "$key" || status=1
        fi
    done
    refresh_settings > "$OUT/refresh-after.txt" || status=1
    cmp "$OUT/refresh-before.txt" "$OUT/refresh-after.txt" || status=1
    exit "$status"
}

trap restore_refresh EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
probe_installed=0
device settings --user "$android_user" put system min_refresh_rate 60.0
device settings --user "$android_user" put system peak_refresh_rate 60.0
refresh_settings | tee "$OUT/refresh-applied.txt"
printf 'min_refresh_rate=60.0\npeak_refresh_rate=60.0\n' | cmp - "$OUT/refresh-applied.txt"
```

这两项在 Android 16 约束渲染帧率，峰值对物理模式的约束还取决于平台开关。保留每轮 `dumpsys display` 以核对生效模式。Anland 5.24 在启动及模式变化时把 `Display.getRefreshRate()` 发给 producer，由 KWin 更新 output mode 和 `RenderLoop`。参考 [Android DisplayModeDirector](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/services/core/java/com/android/server/display/mode/DisplayModeDirector.java#1202)、[Anland 5.24 consumer](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/MainActivity.java#L393)和 [KWin 后端](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L674)。

### OPD2407 `.700` TouchIdle 对照

当 DMS 已请求 60 Hz 且 Anland 仍稳定在 50 Hz 时，用 `.700` 固件自身的运行态 TouchIdle 开关隔离该变量。核对 `/system/framework/oplus-services.jar` 的 SHA-256 为 `354e2ab8c1b0721ace6c71c7166fbd9d2088ffc066bd077b4455949b53892bf5`。保持 Anland 的「固定 OnePlus 高刷新率」关闭。该选项在此固件上会在退出时请求全局最高刷新率。见 固件离线核对。

先以原设置采一轮，保存开跑前及采样时间窗内的 Oplus、DMS 和 SurfaceFlinger 记录。若原始 `TouchIdle switch` 为 `true`，在同一个专用 Bash 进程使用下列命令。`restore_refresh` 已接管退出时的恢复。`dumpsys` 带参数的输出可能打印变更前状态，另读一次无参数 dump。等一个原始 TouchIdle timeout 后开始第二轮，保持 60 Hz 系统请求、前台 app、亮度、方向、省电状态和 VkCube 参数一致。

```bash
touch_idle_state() {
    awk '$1 == "TouchIdle" && $2 == "switch:" {print $3}' "$1"
}

device dumpsys oplus_vrr_service > "$OUT/oplus-vrr-before.txt"
touch_idle_state "$OUT/oplus-vrr-before.txt" | grep -qx true
touch_idle_original=true
device dumpsys oplus_vrr_service oti false > "$OUT/touch-idle-apply.txt"
device dumpsys oplus_vrr_service > "$OUT/oplus-vrr-applied.txt"
[[ $(touch_idle_state "$OUT/oplus-vrr-applied.txt") == false ]]
```

确认 Anland 在第二轮通过下方 60 Hz 门槛后，原生和 Anland 的交替样本都使用同一 TouchIdle 状态。若关停后仍为 50 Hz，记录 `TouchIdle switch`、`TouchIdleKeepHight`、`TouchIdleShouldPause`、`CurPolicy`、`CurrentAppRequest` 和实际 SF mode。退出并恢复后，在同亮度下等原始 timeout，再核对 launcher 的 Oplus 状态和实际 mode。

## 负载与 layer 采集

1. 使用 `~/.cache/mmga-display-vkcube/run-9/vkcube-android-arm64.apk` 和同目录 `vkcube-debian-arm64`。校验 SHA-256 分别为 `e122535701e047871f06d8339a70f2bf8da2def78d4a96d167eecf9c4c09274d`、`5286aba864c00b889b9695ae156421cfd2dece8d4296813291b4d2bf3fbcbd3e`。记录两个 shader hash、APK/二进制与同一 rootfs 归档校验和。
2. Android arm 使用 `timeout -k 2s 30s "${adb[@]}" install "$apk"`，成功后设 `probe_installed=1`。每轮在候选桌面退出后以 `am start -W -n org.mmga.displayprobe/.DisplayProbeActivity --es args "--present_mode 2 --rgba8 --min-images 5 --c 360"` 建立原生表面。当前 60 Hz 目标由系统设置控制，去掉窗口额外刷新率提示。若 NativeActivity 保留窗口，在 Vulkan workload 结束及截图完成后 `am force-stop org.mmga.displayprobe`，下一轮启动会生成新 layer。
3. Anland arm 使用现有候选的默认 DMA-BUF import 会话，复用 [KDE runner 的候选启动到客户端启动点](../scripts/run-opd2407-kde-soak.sh#L162)以及会话清理流程。确认 `dpkg-query -W mmga-clvk` 报告 `3.0+gitd73cb4bd452f-3`，PanVK 库和 Plasma 启动器哈希匹配同一归档。将 Debian probe 复制到本轮新建的候选 `/var/tmp` 目录。只运行该 VkCube workload，脚本中的两个图形 soak 客户端留给稳定性验证。每轮退出 consumer 和该候选，下一轮生成新 SurfaceView。

原生预检的首帧失败从启动前取设备时间，启动后立即保存日志。`pidof` 只作为运行中的补充，崩溃后从 `ActivityManager` 启动记录和 `DEBUG` tombstone 行关联 PID。保留 `Vulkan Cube`、`vulkan`、`BufferQueueProducer` 和 Vulkan 驱动的错误行。该采样可同时用于正常 arm。

```bash
log_since=$(device "date '+%m-%d %H:%M:%S'")
[[ $log_since =~ ^[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]
# 在此处执行本轮 am start。即使 Activity 启动返回错误，也保存日志。
device "logcat -b main -b system -b crash -d -v threadtime -T '$log_since.000'" \
    > "$trial/native-logcat.txt"
```

同一 APK PID 若同时记录 `vkQueuePresentKHR=-3` 和 `vulkan: QueueSignalReleaseImageANDROID failed: -3`，即可将失败定位到 Mali 驱动的 Android WSI image release 调用。首次诊断复用原 APK，复现失败后可用 [诊断 APK 差异](../evidence/opd2407-kde-clvk3-rootfs-20261129/display-pacing-60hz/diagnostic-source.diff)核对数值和帧索引。见 原厂 loader 反汇编核对。

Anland arm 的唯一客户端命令如下。`hostpid`、`target` 和 `runtime` 均取当前测试会话值，`guest_probe` 是候选内 probe 的绝对路径。

```bash
timeout -k 2s 18s "${adb[@]}" shell -T \
    "$hostpid --target-pid '$target' --uid 62000 --gid 62000 --groups 786,1000 --chdir /home/mmga -- \
    /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 HOME=/home/mmga \
    XDG_RUNTIME_DIR='$runtime' WAYLAND_DISPLAY=wayland-0 \
    /bin/bash -ec 'set -a; source /etc/mmga/graphics.env; set +a; export GBM_BACKEND=dri; \
    exec /usr/bin/timeout --foreground -k 2s 15s \"\$1\" --wsi wayland --fullscreen \
    --present_mode 2 --rgba8 --min-images 5 --c 360' mmga '$guest_probe'"
```

另开一条 ADB shell 连接采集，每轮先检查当前 foreground，再从 `dumpsys SurfaceFlinger --list` 取 exact layer name。原生 buffer layer 名以 `org.mmga.displayprobe/` 开头，Activity 部分为 `android.app.NativeActivity` 或 `org.mmga.displayprobe.DisplayProbeActivity`。匹配时锚定去掉 ROM `RequestedLayerState{` 包装后的行首，排除也包含 Activity 名的 starting-reveal animation leash。Anland 使用 `SurfaceViewcom.anland.consumer.mali/com.anland.consumer.MainActivity#<id>`。保留完整列表，给 `--latency` 传入截至数字 ID 的层名。层应唯一且 ID 应区别于上一轮。收到 swapchain 输出与新 layer 后约 2.5 秒，在 360 帧结束前依次保存：

```bash
device dumpsys display > "$trial/display-before.txt"
device "dumpsys SurfaceFlinger --latency '$layer'" > "$trial/layer-latency.txt"
device dumpsys display > "$trial/display-after.txt"
device dumpsys oplus_vrr_service > "$trial/oplus-vrr.txt"
printf '%s\n' "$layer" > "$trial/layer.txt"
```

每轮只取以上一次 ring，不清空全局历史。截图放在计时读完之后。每个 arm 先做一次冷启动暖机，随后按 Native/Anland、Anland/Native、Native/Anland 采至少三对独立样本。每轮记录驱动、swapchain、开机标识、运行状态和故障监视结果。记录相同屏幕亮度、方向、温度和省电状态，避免改变这些条件以维持 60 Hz。用候选启动方的 supervisor 收回整个会话，恢复 launcher 和两项 settings，并核对主 Debian PID。

## 纳入门槛

- 两个 `display-*` 文件均应有内建显示的 `mActiveSfDisplayMode`，宽高 2000×2800，`peakRefreshRate` 和 `vsyncRate` 均为 60.0。两次读取之间的 `--latency` header 应为 16.65–16.69 ms。
- 双端 probe 均报告 `MMGA swapchain extent=2800x2000 mode=2 format=37 colorspace=0 images=5`，Wayland arm 明确选择 PanVK Mali-G615，且每轮完整退出、设备 boot ID 未变、无新 GPU fault。
- 用下方解析器要求至少 100 个真实呈现。每次采样的呈现间隔 p50 应在 15.8–17.5 ms，避免 60 Hz mode 下实际仍以 50 Hz 或更低频率输出。ready→present 对照要求至少 100 个非空有效 ready 样本，否则仅保留该轮的 pacing 数据。

```bash
python3 scripts/summarize-surfaceflinger-latency.py --min-frames 100 \
    "$trial/layer-latency.txt" > "$trial/summary.tsv"
awk -F '\t' 'NR == 2 {eligible = $2 >= 16650000 && $2 <= 16690000 &&
    $10 >= 15800000 && $10 <= 17500000} END {exit !eligible}' "$trial/summary.tsv"
awk -F '\t' 'NR == 2 {eligible = $8 >= 100} END {exit !eligible}' "$trial/summary.tsv"
```

按轮报告两个 arm 的 median 和 p95。继续定位排队时长时，采集同一 Android 帧的 queue、latch、present，见下方步骤。

## SurfaceFlinger 逐帧 trace

Ubuntu v2 可用 `scripts/capture-mmga-v2-anland-pacing.sh [--serial ADB_SERIAL] CONTAINER TRACE_PROCESSOR NEW_EVIDENCE_DIR` 启动 Zink `glmark2-wayland` 并采集已在前台的 Anland 窗口。采集器记录 ROM 报告的显示周期及渲染器，也核对 Android boot、容器 PID 和 SurfaceFlinger layer 在采样期间一致。该入口记录现用刷新率。以下固定 60 Hz 的流程用于比较不同显示路径。

OPD2407 `.700` 注册了 `android.surfaceflinger.frame`。这条数据源在实际承载画面的 BLAST layer 上记录 `QUEUE`、`ACQUIRE_FENCE`、`LATCH` 和 `PRESENT_FENCE`。`QUEUE` 的时间是 SurfaceFlinger 收到 buffer transaction 时沿用的 `postTime`。`PRESENT_FENCE` 使用显示 present fence 的信号时间，AOSP 在 HWC 不提供 fence 时会在同一字段写入 HWC 时间估计。Perfetto FrameTimeline 的 app slice 有 SurfaceView 限制，因此采集这里的 graphics frame events。见 [AOSP FrameTracer](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/services/surfaceflinger/FrameTracer/FrameTracer.cpp#134)、[Layer queue](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/services/surfaceflinger/Layer.cpp#963)、[Layer latch](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/services/surfaceflinger/Layer.cpp#1239)、[Layer present](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/services/surfaceflinger/Layer.cpp#1435)和 [FrameTimeline](https://perfetto.dev/docs/data-sources/frametimeline)。

保持前述 60 Hz 样本和恢复条件。每轮用新表面，原生在启动 APK 前开始 trace，Anland 在桌面稳定后、Wayland VkCube 启动前开始 trace。把两端 VkCube 帧数改为 600，以覆盖 Anland 每 5 秒统计一次的稳定窗口。`TRACE_DIR` 是本次在 Android `/data/misc/perfetto-traces/` 下创建的专用目录。在 workload 仍运行且稳定时取一次 ring，等这条 11 秒 Perfetto 会话结束后拉取 trace，再清理专用目录。

```bash
device perfetto --query > "$OUT/perfetto-query.txt"
awk '$1 == "android.surfaceflinger.frame" {found=1} END {exit !found}' "$OUT/perfetto-query.txt"
timeout -k 2s 15s "${adb[@]}" shell -T \
    "perfetto --background-wait --txt -c - -o '$TRACE_DIR/trace.pftrace'" \
    < perf/display/surfaceflinger-frame.pbtxt > "$trial/perfetto-pid.txt"
# 启动 workload，在本轮取 layer 和 ring，等记录的 Perfetto PID 退出。
timeout -k 2s 15s "${adb[@]}" pull "$TRACE_DIR/trace.pftrace" "$trial/trace.pftrace"
python3 perf/display/summarize-frame-trace.py "$TRACE_PROCESSOR" "$trial/trace.pftrace" \
    "$(cat "$trial/layer.txt")" "$trial/layer-latency.txt" > "$trial/matched.tsv"
```

分析器用 Trace Processor 59.1 的 `time.conversion` 将 trace 时间转换回 `CLOCK_MONOTONIC`。在唯一的 layer 上按 `frame_number` 和 trace 的 buffer ID 合并四类原始事件。Buffer ID 会循环复用，跨 app 重启或窗口重建时重新选 layer。用精确的 present 时间和 acquire fence 时间核对 ring 的每条有效记录。报告同样本的 `queue→latch`、`latch→present`、`queue→present` 和 `acquire→present`。保留 trace 的原始统计以及未匹配数。采样首尾可缺待完成的 fence 事件，先检查中段的帧序连续性再纳入样本。首对真机数据及校验和见 逐帧 trace 实测。

从活跃的 Anland consumer PID 采 `logcat -d --pid=<pid> -v monotonic 'Anland:I' '*:S'`，同时留启动记录以区分 fallback 和默认 DMA-BUF import。稳定段的 `producer_wait_us`、`completion_to_queue_us`、`acquire_fence_us` 和 `buffer_reuse_us` 是各自窗口的均值/最大值。`completion_ns` 记在 `refresh_done()` 收到 fence FD 后，GPU 当时仍可能在写入。队列聚合窗口和 trace 帧各自报告。见 [consumer 统计](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/jni/native_consumer.c#L281)和 [KWin 的呈现回执语义](PERF-OFFSCREEN-GRAPHICS.md#anland-524--kwin-636-现有呈现时序)。

## Producer 和输入时序

Anland 5.24 将 KWin 的 render-done `sync_file` 通过 `SCM_RIGHTS` 发给 Android consumer，consumer 将该 fence 交给 `queueBuffer`。AOSP `Fence::getSignalTime()` 读取所有已完成子 fence 的最大 `timestamp_ns`。诊断库在 `AnlandBackend::presentFrame()` 调用期间记录一次成功的 fence `sendmsg()`，复制 FD 供后台线程使用同一规则读时戳。用单调时钟的精确时戳关联 Perfetto `ACQUIRE_FENCE`，并经同轮 ring 验证。关联要求时戳唯一、SurfaceFlinger 帧号与 KWin 调用序号连续、fence socket inode 一致。KWin 调用序号由探针生成，`begin_ns` 在 KWin 导出 fence 后。见 [Anland legacy 发送路径](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/display_producer.c#L348)和 [AOSP Fence](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/libs/ui/Fence.cpp#125)。

在 Kubuntu 构建库，按前述 60 Hz 流程仅启动隔离候选。候选上先用 `cmp` 核对 `/usr/bin/kwin_wayland` 的副本，将副本放到本轮候选暂存目录并保留可执行文件名 `kwin_wayland`。在 Plasma 自己的 [host-PID 私有 mount namespace](../RUNTIME-hostpid.md) 内，以 root 临时把启动器 bind 到 `/usr/bin/kwin_wayland`，再用 `setpriv --reuid 62000 --regid 62000 --groups 786,1000` 启动现有 Plasma 脚本。启动器为暂存目录中的 KWin 副本设置 `LD_PRELOAD` 和 `MMGA_ANLAND_PRODUCER_TRACE`。创建归 UID 62000 所有的报告目录，给 `MMGA_ANLAND_PRODUCER_TRACE` 指定其中尚不存在的 TSV 文件。以 KWin 的 `/proc/<pid>/maps` 确认库已加载，以 `/proc/<pid>/status` 核对 UID、GID、组、`CapEff=0` 和 `NoNewPrivs=1`。核对 KWin 与 Android PID 1 的 `/proc/<pid>/ns/time` 及 `timens_offsets`。工作负载和 Perfetto 会话结束后读取 TSV，再由 supervisor 回收 Plasma 会话和私有挂载，最后运行关联分析。

```bash
aarch64-linux-gnu-gcc -std=gnu11 -Wall -Wextra -Werror -O2 -fPIC -shared \
    -fvisibility=hidden -Wl,-z,defs,-z,relro,-z,now -pthread \
    perf/display/anland-producer-trace.c -o "$OUT/libmmga-anland-producer-trace.so"
python3 perf/display/summarize-producer-trace.py "$trial/producer.tsv" \
    "$trial/matched.tsv" > "$trial/producer-matched.tsv"
```

首次同帧样本中，126/126 帧成功关联。fence 已就绪至 SurfaceFlinger latch 的时长 p50 为 32.288 ms，p95 为 38.088 ms。继续定位时，在相同负载下交替采有、无探针的 60 Hz 样本，再用 trace 观察 SurfaceFlinger 的队列积压和 latch 调度。见 KWin 与 SurfaceFlinger 同帧实测。

### SurfaceFlinger 队列积压和调度

已有 `android.surfaceflinger.frame` 足以重建同一 layer 的前序帧积压。定义一帧的可用时间为 `max(queue_ns, acquire_ns)`，按完整连续的帧号统计在这一刻已 queue 且尚未 latch 的前序帧，以及其中 fence 已就绪的子集。前序帧未 latch 的可见时长为 `max(0, previous_latch_ns - available_ns)`，剩余区间从 `max(available_ns, previous_latch_ns)` 起算。两个区间逐帧相加等于可用→latch，分别计算的分位数不能直接相加。这个统计使用 SurfaceFlinger 的 `postTime` 和 latch 事件，范围为已进入 SF 图形帧事件的帧。见 离线结果和复现。

若需要观察 SurfaceFlinger 为什么延期，沿用同频、同候选及同负载的单轮采样，把配置换成 [surfaceflinger-backlog.pbtxt](../perf/display/surfaceflinger-backlog.pbtxt)。它为 `gfx` ATrace 使用独立的 32 MiB buffer。11 秒的 OPD2407 试跑写入约 14.9 MiB，原先的 4 MiB 容量覆盖了 ring 采样的时间窗。用 Trace Processor 检查 `stats` 的 `traced_buf_chunks_overwritten` 和 `traced_buf_chunks_discarded` 均为零，再用同一窗口的 `hasPendingBuffer <layer>`、带 layer 的 `fence unsignaled` 和 `NotReadyBarrier` 对照队列。按精确层名保留事件，以同一 clock snapshot 转为 monotonic ns。AOSP 时间规则相关 tag `not current desiredPresentTime`、`frameIsEarly vsyncId`、`!isVsyncValid` 没有 layer 名，需要额外证据才可关联同一帧。BLAST `QueuedBuffer - … BLAST#…` counter 包含可用、已取得且尚未释放的 buffer，和 SF 等待 latch 的帧数分别报告。4 MiB 试跑 · [AOSP readiness](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/services/surfaceflinger/SurfaceFlinger.cpp#4739) · [AOSP BLAST counter](https://android.googlesource.com/platform/frameworks/native/+/refs/tags/android-16.0.0_r1/libs/gui/BLASTBufferQueue.cpp#520)

用同源交互负载在每次 `ACTION_DOWN` 后只改变一次固定屏幕区域，给输入和该颜色更新的首帧编号。记录 Android 输入回调、Anland IPC 发送与 KWin 输入派发、Wayland 客户端事件接收、客户端提交、KWin 合成、SurfaceFlinger latch 与 actual present。先用合成输入验证关联，再用真实触控的 Android input trace 或已核对时钟域的 evdev `SYN_REPORT` 定义软件起点。记录超时与未呈现事件。

用高速相机或接触触发器加光电二极管测物理触控到发光。固定区域位置、亮度、方向、负载和实际刷新率，分别报告输入事件到 first present 与触点接触到屏幕发光。保持光学采样位置一致，以控制面板扫描位置造成的差异。

### 合成触控到实际呈现

用 [交互探针](../perf/display/input/)构建 APK、Android 注入器和 ARM64
Wayland 客户端。沿用上文的 API 36 SDK、60 Hz 和 TouchIdle 流程。
`WAYLAND_PREFIX` 指向候选 rootfs 的 Wayland 开发前缀，
`DEBIAN_LIB_DIR` 指向其 `usr/lib/aarch64-linux-gnu`。
`MMGA_INPUT_KEYSTORE` 和 `MMGA_INPUT_KEYSTORE_PASS` 指向本机测试签名配置。

```sh
perf/display/input/build.sh "$INPUT_ARTIFACTS"
(cd "$INPUT_ARTIFACTS" && sha256sum -c SHA256SUMS)
```

- 原生 arm 安装 APK，启动 `org.mmga.inputprobe/.InputProbeActivity`，
  记录该 PID 的 `logcat -d --pid=PID -v raw 'MMGAInputProbe:I' '*:S'`。
  等待 `ready` 与全屏画面稳定后选定其 SurfaceView BLAST layer。
- Anland arm 沿用 producer 探针与默认 PanVK import 的隔离 KDE 会话。
  把 ARM64 `touch-wayland` 放到会话的暂存目录，使用与 VkCube 相同的
  host-PID、UID、`WAYLAND_DISPLAY` 和 `XDG_RUNTIME_DIR` 启动，保留 stdout
  为 `client.log`。等 `ready` 后选定 Anland SurfaceView BLAST layer。
  核对 KWin 和 Android 同一 time namespace。层名若包含十六进制前缀，
  原样保留。
- 每个 arm 把层名写入 `layer.txt`，确认实际显示为 60 Hz。
  使用 `surfaceflinger-frame.pbtxt`，将 `duration_ms` 调为 17000，启动
  独立 Perfetto 采集。将 `inject-tap.jar` 推到本轮 Android 暂存目录，
  设为只读。八次注入逐次写入 `injected.tsv`，每次等约 350 ms 采该层
  的 `--latency` 到 `ring-N.txt`。在每次注入前核对当前 boot 和内核
  fault 条件。以下坐标用于 2800×2000 的横屏会话。
- trace 结束后拉取为 `trace.pftrace`。Anland 另取 `producer.tsv`。
  以反向次序重新采样，最后清理两个前台及 Android 端工件，恢复 settings、
  TouchIdle 和 launcher。

```sh
adb -s "$SERIAL" shell -T \
  "CLASSPATH='$ANDROID_TMP/inject-tap.jar' app_process /system/bin org.mmga.inputprobe.InjectTap 1400 1000" \
  >> "$TRIAL/injected.tsv"
python3 perf/display/input/summarize-touch.py "$TRACE_PROCESSOR" "$ARM" "$TRIAL" \
  > "$TRIAL/matched.tsv"
```

注入器与 AOSP Android 16 shell tap 都通过 InputManager 进行同步事件注入。
Android 侧以 `System.nanoTime()` 标记调用前和 Activity 事件入口。
Wayland 侧用 `CLOCK_MONOTONIC` 记录事件入口和提交。
`wp_presentation` 只用于定位被 KWin 完成的单个 output frame，
实际呈现时间取该帧在 SurfaceFlinger 的 present fence。
[AOSP 输入命令](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-16.0.0_r1/services/core/java/com/android/server/input/InputShellCommand.java#482) ·
[Wayland presentation-time 协议](https://gitlab.freedesktop.org/wayland/wayland-protocols/-/blob/main/stable/presentation-time/presentation-time.xml) ·
60 Hz 设备对照
