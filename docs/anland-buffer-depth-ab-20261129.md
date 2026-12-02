# Anland 5.24 BufferQueue 深度对照

候选使用独立的 Android 包 `com.anland.consumer.mmga.depth`。同一个
ARM64 APK 可以冷启动为 `min_undequeued + 2` 或 `min_undequeued + 1`，
默认 `+2`。两档使用相同的 MediaTek Pixel DMA-BUF 选择、收集和 fence
路径。原版 `com.anland.consumer` 与已在用的
`com.anland.consumer.mali` 可以和候选并存，保有各自的应用数据。
[深度补丁](../patches/anland/0003-consumer-buffer-depth-probe.patch) ·
[MediaTek DMA-BUF 补丁](../patches/anland/0001-consumer-select-pixel-dmabuf.patch)

连接时，consumer 先查询 Android 的 `MIN_UNDEQUEUED_BUFFERS`，再调用
`setBufferCount()`。查询失败、总数超出 consumer 数组上限 8 或
`setBufferCount()` 拒绝时，本次连接失败并记录原因。这样可从日志核对
两档是否实际相差一个 slot。成功后继续用原有方式收集相应数量的
DMA-BUF 并将 render fence 交给 `queueBuffer()`。

## Kubuntu 离线构建

输入为 Anland tag 5.24 的 Git clone 或完整源码归档，提交
`715e8e08c246d0f1808a39c3d2d27e53d9ea8a30`。本次使用 JDK 17、
Gradle 8.11.1、缓存 AGP 8.10.1、API 36、Build Tools 36.0.0、
NDK r27d、CMake 4.2.3 和 Ninja 1.13.2。Gradle 使用缓存离线构建
`plainRelease`，release lint 所需的组件不在本机缓存，因此该任务
被排除。构建脚本使用本机标准 Android debug keystore 签署 release APK。
它生成 APK 的 SHA-256、`aapt2` 包元数据和 `apksigner` 验签结果。
[构建脚本](../scripts/build-anland-buffer-depth-apk.sh)

Kubuntu 已生成 ARM64 APK，验签、架构、启动组件和 DEX/JNI 深度标记均通过
离线检查。两次构建的原生库仅有 ELF build ID 差异，APK 签名和哈希随之
变化。实机两档应使用同一份已校验的 APK。
APK 校验和与构建证据

```bash
anland_work=$(cat build/anland-buffer-depth-dir)
anland_source=$(cat "$anland_work/anland-source")
toolchain="$HOME/.cache/mmga-kubuntu-toolchain/root/usr"
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export ANDROID_SDK_ROOT=/usr/lib/android-sdk
export ANDROID_NDK_HOME="$HOME/.cache/mmga-display-vkcube/android-ndk-r27d"
export ANDROID_CMAKE_HOME="$toolchain"
export LD_LIBRARY_PATH="$toolchain/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
OUT="$anland_work/output"
scripts/build-anland-buffer-depth-apk.sh "$anland_source" "$OUT"
(cd "$OUT" && sha256sum -c SHA256SUMS)
```

## OPD2407 对照

1. 用 USB ADB 记录两份现有 Anland 包的安装路径和版本、当前前台 Activity、
   boot ID 与刷新率。启动隔离的 KDE/PanVK 候选，取本轮 Android 侧实际
   Anland socket 路径。原 consumer 若占用同一 socket，先退出其
   Activity，再启动实验包。新包首次走 root helper 时用现有 KernelSU
   授权流程确认候选包的 root 权限，先完成首轮暖机、尺寸与焦点检查。
2. 校验 APK，只安装候选。每份样本先停止候选进程，再按下列命令选择
   深度。固定候选 rootfs、KWin 和 ICD、分辨率、HDR、60 Hz 刷新率、
   foreground 以及 Wayland VkCube 负载。两档使用同一个 APK 和同一份
   候选应用设置。
3. 每轮从该 APK 的 PID 收集 `Anland` 日志。要求
   `buffer depth applied: min_undequeued=… extra=… total=…` 和
   `collected … dma-bufs` 一致。两档返回的 `min_undequeued` 应相同，
   若返回 3，总数应分别为 5 和 4。核对新建的实际
   `SurfaceViewcom.anland.consumer.mmga.depth/com.anland.consumer.MainActivity#<id>`。
   `+1` 若发生连不上、slot 收集失败、退回 SHM 或 `queue_fail`，
   保留失败作为该档结果。
4. 两档交替至少三对有效轮次，复用既有 60 Hz 帧时序门槛。每轮对比
   queue→latch、acquire→latch、present 间隔、就绪的前序帧数与
   consumer `queue_fail`。同一轮若采输入，以 synthetic ACTION_DOWN
   到实际 present 比较 p50 和 p95。记录丢帧、GPU fault 和 workload
   退出情况，避免把吞吐下降误计为延迟改善。
   [显示采集和纳入门槛](PERF-SURFACEFLINGER-60HZ.md)

```bash
adb -s "$SERIAL" install --user 0 "$OUT/anland-5.24-buffer-depth.apk"

# 对同一安装包分别运行 EXTRA=2 和 EXTRA=1。SOCK 取当前隔离会话实际路径。
adb -s "$SERIAL" shell am force-stop --user 0 com.anland.consumer.mmga.depth
adb -s "$SERIAL" shell am start -W --user 0 \
    -n com.anland.consumer.mmga.depth/com.anland.consumer.MainActivity \
    --es socket_path "$SOCK" --ei mmga_buffer_extra "$EXTRA"
```

结束后停止候选的 KDE supervisor 与 Android Activity，恢复采样前的
刷新率和前台组件。只在本轮首次安装时卸载
`com.anland.consumer.mmga.depth`，并核对原有两份 Anland 安装的路径、
版本与 Debian 主容器 PID。当前准备阶段在 Kubuntu 完成，设备结果待采样。
