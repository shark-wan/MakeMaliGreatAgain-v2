# MediaCodec 解码交付计时

Firefox 300 帧同步计时
的 PRIME2 导出中位数为 37.677 ms，包含 Mesa 的 decoder fence 等待、
SHM 接收和 DMA-BUF 写入。先前的强诊断
显示 Android SHM 发布前的区间中位数为 26.846 ms，桥接直接测得的
plane copy 中位数为 9.211 ms。两轮的日志级别不同，需要在同一次运行
分段计时，按帧计算差值。

## 构建与启用

```sh
MMGA_VA_SHM_ON_CONTROL=1 MMGA_VA_DECODER_TIMING=1 \
  vaapi/scripts/build-daemon.sh "$termux_va_source" "$daemon_output" "$ndk"
MMGA_VA_LINEAR_PRIME2=1 MMGA_VA_SHM_ON_CONTROL=1 MMGA_VA_DECODER_TIMING=1 \
  vaapi/scripts/build-mesa-candidate.sh "$mesa_source" "$sysroot" "$mesa_output"
```

启动诊断 daemon 和 Firefox 时均传入 `TERMUX_VA_DECODER_TIMING=1`。
保留现有候选的控制 socket、浏览器私有设备和 sandbox。
daemon 对每个成功提交解码的 access unit 输出 `mmga-decode-input`，
对每个成功交付的已解码帧输出 `mmga-decode-output`。记录时间均为
`CLOCK_MONOTONIC` 纳秒。按同一 daemon 会话号及 `unit` 关联两条记录。

| 区间 | 对应工作 |
| --- | --- |
| `queue_done_ns - queue_start_ns` | `AMediaCodec_queueInputBuffer` |
| `dequeue_ns - queue_start_ns` | MediaCodec 提交到输出可用，包含 Binder 与输出线程唤醒 |
| `delivered_ns - dequeue_ns` | 获取输出、I420 转 NV12 或 NV12 复制、SHM slot 等待和通知 |

保留每帧原始时间戳，解码输出有可能与输入函数返回时间接近。跨进程
对齐应先确认同一 boot 及 daemon 和 Firefox RDD 的
`/proc/PID/ns/time` 相同。AVC I/P 测试片的连续 `unit` 可以逐帧匹配
Firefox PTS，带重排序的片源应由 Mesa fence 提供相同的 `unit`。

## Mesa 边界

`vlVaExportSurfaceHandle` 先调用 `_vlVaSyncSurface`，然后取得
DMA-BUF fd 并填 PRIME2 descriptor。新补丁以 `mmga-decode-export`
记下完整的 `unit`、VA surface ID 和下列单调时间。

| 时间点 | 定义 |
| --- | --- |
| `export_start_ns` | VA 导出函数开始 |
| `received_ns` | Mesa reader 收到 SHM 帧描述 |
| `ready_ns` | Mesa reader 完成 staging，准备唤醒等待者 |
| `copy_start_ns`、`copy_done_ns` | 应用线程的 `tva_copy_frame` 区间 |
| `sync_done_ns` | 导出内部的 surface 同步已经返回 |
| `export_done_ns` | PRIME2 descriptor 已生成 |

启用此诊断只需相同的运行时变量。Mesa 在导出完成后打印一行。
已有 `DMD_VA_LOG` 保持关闭，避免逐帧输出调试细节。
对连续的 30 fps AVC I/P 测试片，`pts_us = (unit - 1) × 1000000 // 30`。
解析器核对 daemon 和 Mesa 的 unit 以及 Firefox 的 PTS 完整序列。
各阶段已经在导出开始前完成时，其对导出等待的贡献记为零。SHM
通知发送函数可能在 reader 唤醒后返回，允许发布到接收的差值为负。

```sh
python3 clients/browser/scripts/inspect-firefox-bridge-timing.py \
  "$run/codec.log" "$run/test/firefox.stderr.log" "$run/test"/firefox-media.log*.moz_log
```

Kubuntu 上已验证带计时补丁的 legacy SHM 和 control-socket SHM
均构建为 AArch64。未选计时补丁的 control-socket SHM 重建产物
与同步复验使用的 daemon SHA-256 一致。Mesa AArch64 私有包
`27.0.0~devel+git07cd3a1-5` 校验和为
`b7da2b483ef3bdbd55b99ca53d834d81275ba138a81e92b0779f538b9461b35a`。
Android 计时 daemon 的校验和为
`bc6a6a0a280351ca82a02b50bfe77839cc0aa9b9ac955a309e58d149b6914630`。
解析器已通过乱序输出、负发布区间和缺失帧样本检查。
OPD2407 真机分段计时
完整匹配 300 帧，导出内等待 MediaCodec dequeue 和两平面写入分别占
单帧导出耗时的中位 70.1% 和 22.3%。

## 提交与导出重叠的验证入口

`vlVaEndPicture` 经 `tva_codec_end_frame` 提交 access unit 并给目标
surface 挂上 decoder fence。常规解码路径可先提交下一个 surface。
`vlVaExportSurfaceHandle` 内部的 `_vlVaSyncSurface` 等待此 fence，
`vlVaSyncSurfaceObjectLocked` 在阻塞期间释放 VA driver mutex。Firefox
`FFmpegVideoDecoder::DoDecode` 的接收循环在 `avcodec_receive_frame`
成功后立即调用 `CreateImageVAAPI`，后者在发布帧前阻塞导出。分段实测
299 次相邻提交中，后一帧均在前一帧的 PRIME2 导出完成后开始提交。

`vaapi/tests/probe-prime2-decode.c` 可在 1 帧和 2 帧队列深度下运行。
深度 2 持有独立 `AVFrame` 引用，在下一次成功取帧后下载并导出上一帧，
解码器 drain 完成后再检查剩余帧。两个模式均同步 VA surface 并检查
两种 PRIME2 布局。用同一连续 AVC I/P MP4 运行，MP4 容器保留逐帧 PTS。

```sh
./probe-prime2-decode --queue-depth 1 clip.mp4 depth1.nv12 >depth1.log
./probe-prime2-decode --queue-depth 2 clip.mp4 depth2.nv12 >depth2.log
cmp depth1.nv12 depth2.nv12
```

`prime2-queue` 记录 frame、PTS、FFmpeg 收到引用的时间、验证开始和
完成时间。`prime2-download` 单独记录 `av_hwframe_transfer_data`，
`prime2-export` 单独记录 `vaExportSurfaceHandle`。`verify_done_us`
包含布局和像素检查，以及可选的文件写入。启用 `--export-only` 时，
探针只做 separate PRIME2 导出与 descriptor 校验，导出承担第一处
阻塞同步。测试专用 `trace-va-submit.so` 通过 `vaBeginPicture` 记录
surface，在 `vaEndPicture` 前后记下 `prime2-submit` 单调时钟纳秒。
这样可直接观测 FFmpeg VA 提交，独立于 `avcodec_receive_frame` 返回
和 Mesa `mmga-decode-export` 的 fence、复制、descriptor 边界。

探针已通过 Debian 13 ARM64 交叉编译。QEMU 下用模拟 VA 帧确认深度
1/2 的像素和 PTS 一致，深度 2 在第二帧收到后检查第一帧，在 drain
后检查末帧。单帧输入通过 drain 交付。

`vaapi/tests/run-prime2-queue-device.sh` 在 OPD2407 独立候选容器以私有
`/dev` 运行。输入目录包含 `avc.mp4`、软件解码的 `software.nv12`、
AArch64 `probe-prime2-decode` 与 `trace-va-submit.so`、带时间点的
`termux-va`、`libgallium_drv_video.so` 和 `libtva_drm_shim_wayland.so`。
准备见既有 PRIME2 探针编译入口，
另将 `trace-va-submit.c` 以 `-shared -fPIC -ldl` 编译为 AArch64 DSO。
先比对两种深度的导出像素和软件解码哈希，再按深度 1/2/2/1 运行
`--export-only`。每轮使用独立 MediaCodec 进程，验证相同 time namespace。
用同一 fixture 的 PTS 与连续 `unit` 关联 `vaEndPicture`、daemon
提交与 dequeue、Mesa 等待与复制，以及 PRIME2 导出。对比首帧和稳态，
Firefox 后续还需在 `CreateImageVAAPI`、flush、seek 和流结束路径验证。

OPD2407 真机交叉对照
验证了两种深度的 300 帧 PTS 和 NV12 像素一致。深度 2 的稳态导出约
56–58 fps，深度 1 为 29–30 fps。两轮深度 2 各有 228 次提交提前到
前一帧 MediaCodec dequeue 之前。
