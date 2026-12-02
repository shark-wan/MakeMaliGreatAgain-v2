# MediaCodec 解码尾帧

OPD2407 上的 HEVC Main 和 AV1 Main 尾帧由 Mesa 的空闲 drain 释放。实机时间线、逐帧校验和进程级阈值对照见 VA-API drain 证据。

## 当前路径

- libva 的 `vaEndPicture` 提交单张图像，`vaSyncSurface` 和 `vaSyncSurface2` 等待指定 surface。这些调用都没有流结束参数。客户端如果先同步尾帧，`vaDestroyContext` 的清理路径就来不及释放它。[libva 2.22.0](https://github.com/intel/libva/blob/2.22.0/va/va.h)
- 在 Mesa 候选的 `tva_bridge.c` 中，`tva_codec_fence_wait` 使用 `DMD_REORDER_DRAIN_IDLE_MS` 或 `DMD_AV1_DRAIN_IDLE_MS` 推断流结束，默认均为 5000 ms。AV1 的 `tva_av1_flush_pending(c, true)` 先提交尚在组装的末尾 temporal unit，再由 `tva_send_drain` 串行发送 drain。[Mesa 源码和补丁输入](sources.lock)
- Termux:VA daemon 的解码循环收到零长度 drain 后向 MediaCodec 提交 EOS，输出线程在 EOS 后调用 `AMediaCodec_flush()`。输入线程随后重发已缓存的 CSD。flush 会清除参考帧，若在流中途触发，后续依赖帧可能损坏直到下一个随机访问点。缩短空闲阈值仅用于进程级对照。[Termux:VA daemon](https://github.com/lfdevs/termux-va/blob/8b3bb8dc87c6f018817da731d5642c644a13d39d/daemon/termux-va.c)

## 显式结束的顺序

由解码生产者确认当前 VA context 的最后一次图像提交已经完成，且当前流再无待提交的包或 OBU。Mesa 随后提交挂起的 AV1 temporal unit，并通过已有 `tva_send_drain` 发送一次请求。沿用 reader、PTS 配对和 surface fence。结束状态按 context 记录，重复通知应幂等，拒绝同一 context 继续提交该参考链上的图像。seek 或重播通过新的解码 context 重新建立参考链。

FFmpeg 的 `avcodec_send_packet(NULL)` 开始排空输入，内部仍可能处理缓冲的包。HEVC 的候选观测点是 `hevc_receive_frame` 收到 `ff_decode_get_packet()==AVERROR_EOF` 后、排空 DPB 前。AV1 的候选观测点是 `av1_receive_frame` 耗尽 `current_obu` 后收到输入 EOF。两者都要验证尾帧从解码器返回后，生产者能否继续运行到该观测点。`avcodec_flush_buffers` 用于 seek/reset，应单独验证。[FFmpeg 解码入口](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/decode.c) · [HEVC](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/hevc/hevcdec.c) · [AV1](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/av1dec.c)

保留最后四个 surface 的实机探针验证了两个观测点。HEVC 和 AV1 分别在最后一次
`vaEndPicture` 返回后 17.263 ms、6.013 ms 收到输入 EOF，随后到达公开 EOF
并开始同步第 27 帧。第 29 帧和第 30 帧分别被空闲 drain 阻塞约 5.08 秒。
可以在这个已知可推进到 EOF 的调度中试验私有入口。实机时间线

FFmpeg 7.1.5 CLI 默认线程配置实测也先到公开 EOF，再开始约 5 秒的尾部
`hwdownload`。HEVC 有九条来自不同 worker 的输入 EOF。最后一条在
CLI 公开 EOF 之后 51 μs。先在单解码线程验证私有 EOS，另行确认帧线程下
hwaccel context 的所有权和最后一次提交，再扩大应用范围。
CLI 实机时间线

客户端可由 `vaGetLibFunc` 查找版本化的 VA 驱动私有入口。libva 2.22.0 从已加载驱动 DSO 查找符号，Mesa 需要显式导出该入口。驱动需验证 context 存活、属于 bridge decoder 且当前无未完成的 `vaBeginPicture`。状态变更要与图像提交、fence 启发式 drain 和销毁路径串行化，沿用现有写锁，避免持 `pend_mutex` 进行 socket I/O。[libva 实现](https://github.com/intel/libva/blob/2.22.0/va/va.c)

## 验证条件

1. 在相同 OPD2407 rootfs 和四格式 fixture 上，先用未改动的驱动记录单调时钟时间线。探针持有尾部 `AVFrame` 的引用，将生产者推进到 `avcodec_receive_frame` 返回 `AVERROR_EOF`，再下载保留的 surface。记录最后一次 `vaEndPicture`、库内输入 EOF、公开 API EOF、尾帧首次 fence wait 和 ready。记录实际 VA surface 池和 pending ring 的占用。若 pool、提交、队列或消费者同步先阻塞生产者，先复现并处理该依赖，再选应用接入点。
2. 用保持默认空闲阈值的候选驱动重复 HEVC 和 AV1 各 20 次。每次都要记录最后提交、显式结束通知、AV1 最后 unit 提交（如有）、drain 和尾帧 ready。每个活跃 context 的显式结束只发一次 drain，末尾数据先于 drain，显式路径无空闲触发。初验目标为从显式结束通知到最后 surface ready 的 p95 ≤ 200 ms。四格式各 30 帧的 NV12 大小、顺序和 MD5 与软件参考逐帧相同，AVC 和 VP9 作为对照。[四格式 fixture 和比较方式](../codec/vaapi-decode-matrix.md)
3. 给含跨帧引用的码流在两个随机访问点之间暂停输入 250 ms 和 1 s，再恢复。确认停顿期间无 drain，恢复后全流逐帧一致。复测重复 EOS、已销毁 context、两个并行 context，以及 seek/reset 后用新 context 重播。记录 drain 次数、返回值与每条流的逐帧校验，确认状态和 EOS 限于对应 context。
4. FFmpeg 的正常 `hwdownload` 链、MPV、Chromium 和 Firefox 各自记录最后一次提交、生产者结束通知和第一次可能阻塞生产者的 surface 同步。只有该应用的 trace 证明顺序可行，且播放到结尾与 seek 两条路径都通过，才接入其结束通知。

## 探针

[probe-decode-eof.c](tests/probe-decode-eof.c) 使用 libavformat 和 libavcodec
取得 VAAPI frame，以单调时间戳记录包提交、实际收到的 surface、解码器 EOF
与下载。以 `0` 帧作为立即下载对照，再延后 `4` 帧以覆盖目前实测的尾部
reorder。启用 `DMD_VA_LOG=1` 可将客户端顺序与同一进程的驱动日志对照，
包括 `vaEndPicture` 和等待。探针记录初始 surface pool 及持有数。用现成的
Debian 13 ARM64 libav 开发文件在 Kubuntu 上构建。

```sh
aarch64-linux-gnu-gcc --sysroot="$SYSROOT" -std=c11 -O2 -Wall -Wextra -Werror \
  vaapi/tests/probe-decode-eof.c -lavformat -lavcodec -lavutil -o probe-decode-eof
DMD_VA_LOG=1 mmga-vaapi "$SOCKET" ./probe-decode-eof hevc.hevc hevc-deferred.nv12 4
```

输出文件必须具备 30 帧且逐帧通过 [矩阵校验](../codec/vaapi-decode-matrix.md)。
探针原版记录 libavcodec 公开 EOF。[FFmpeg 7.1.5 诊断补丁](tests/ffmpeg-7.1-vaapi-eof-trace.patch)
另外在 HEVC/AV1 取包返回 EOF 和 `vaEndPicture` 返回处输出与原探针同一单调时钟的时间戳。
补丁只用于诊断构建，不改变 decoder、driver 或协议状态。下载 [FFmpeg 7.1.5 发布归档](https://ffmpeg.org/releases/ffmpeg-7.1.5.tar.xz)
并校验发布签名和 SHA-256 `de668509caf9e35e3cd162473441fdb29538c6d96ed080292b3cf9e6fc5d558f`。
从源码根目录用 `patch -p1` 应用。最小 ARM64 构建启用 `file` protocol、`h264,hevc,ivf,av1`
demuxer 与 `h264,hevc,vp9,av1` decoder、parser 和相应 VAAPI hwaccel，确认 `HAVE_VAAPI_DRM=1`。
将探针链接到该构建的 `libavformat.a`、`libavcodec.a`、`libavutil.a` 和 Debian 13 的
`libva-drm.so.2`、`libva.so.2`，沿用前述 `mmga-vaapi` 运行命令。

同一诊断补丁在 FFmpeg CLI 记录 `cli_decoder_eof`，在 `hwdownload` 中记录 VAAPI
surface 的开始、结束与返回码。CLI 构建启用 `ffmpeg`、`avfilter`、`hwdownload,format`
filter、`rawvideo` encoder 和 `rawvideo,framemd5` muxer，沿用上述 ARM64 libva。
用 `-loglevel verbose` 保留解码线程和 filter 的时间戳。1920×1080 等其他输入应以 fixture
自身的尺寸和像素格式生成软件参考。720p 8-bit HEVC 和 AV1 对照命令如下。

```sh
DMD_VA_LOG=1 mmga-vaapi "$SOCKET" ./ffmpeg -hide_banner -nostdin -loglevel verbose \
  -hwaccel vaapi -hwaccel_device /dev/mali0 -hwaccel_output_format vaapi \
  -i "$INPUT" -an -vf hwdownload,format=nv12 -c:v rawvideo -f rawvideo "$OUTPUT"
```

比较最后一次 `vaEndPicture`、库内输入 EOF、CLI decoder EOF 和首个长
`hwdownload` 的开始时间。使用相同的 30 帧软件参考核对像素。

## 显式 EOS 候选

在独立驱动构建上设置 `MMGA_VA_EXPLICIT_EOS=1`，通过
[Mesa 构建脚本](scripts/build-mesa-candidate.sh) 导出
`mmgaVaDecodeEndOfStreamV1(VADisplay, VAContextID)`。沿用候选已有的
PRIME2、SHM 或 encoder catalog 构建选项。用 `vaGetLibFunc` 取得入口。
入口的成功返回表示通知已排入 daemon socket。surface 就绪仍通过
原有 VA 同步或下载路径判断。重复通知返回该 context 缓存的状态。

在前文的 trace 补丁之后应用
[FFmpeg 7.1.5 EOS 实验补丁](tests/ffmpeg-7.1-vaapi-explicit-eos.patch)。
以已准备好私有 VA 驱动的环境运行，在 `-i` 之前设置 `-threads:v 1`，
并给该进程设置 `MMGA_VA_EXPLICIT_EOS=1`。同一个驱动可用不设该环境变量的
FFmpeg 做基线对照。探针可在参数末尾追加 `8 250` 或 `8 1000`，
用于暂停第八个视频包之后的输入。
[入口状态验证器](tests/check-explicit-eos.c) 编成共享库并加入
`LD_PRELOAD`，单路运行时核对有效、错误类型和重复调用。

OPD2407 的 720p 单线程 CLI 各 20 次均通过逐帧比对。HEVC 和 AV1
从显式通知到最后一帧下载结束的 p95 分别为 55.351 ms 和 50.558 ms。
250 ms 与 1 s 暂停、重复通知、错误句柄和同一 display 下的双 context
也已通过。实机结果

### Seek / reset 对照

FFmpeg 7.1.5 的 HEVC 与 AV1 在 `avcodec_flush_buffers()` 路径中释放其解码
参考，并有条件调用 hwaccel 的 `.flush`。两个 VA-API hwaccel 在该版本均无
此回调。对照应分别测量新建 decoder 与复用原 decoder，观察 VA context、
daemon 会话及旧 surface 的像素。[HEVC flush](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/hevc/hevcdec.c) · [AV1 flush](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/av1dec.c) · [HEVC VA hwaccel](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/vaapi_hevc.c) · [AV1 VA hwaccel](https://github.com/FFmpeg/FFmpeg/blob/n7.1.5/libavcodec/vaapi_av1.c)

在 ARM64 探针构建的 demuxer 列表加入 `matroska`。使用[四格式 fixture 生成器](../codec/scripts/run-vaapi-decode-matrix.sh)
的 720p HEVC 和 AV1 编码参数，输出改为 Matroska，并用软件解码确认两种封装
的 30 帧 NV12 校验一致。每次运行从 EOF 按时间戳寻址到同一输入的首个
关键帧，保留第一次解码的最后一帧跨越 seek。

```sh
MMGA_VA_EXPLICIT_EOS=1 DMD_VA_LOG=1 mmga-vaapi "$SOCKET" \
  ./probe-decode-eof "$INPUT_MKV" reopen.nv12 4 --seek-reopen
MMGA_VA_EXPLICIT_EOS=1 DMD_VA_LOG=1 mmga-vaapi "$SOCKET" \
  ./probe-decode-eof "$INPUT_MKV" flush.nv12 4 --seek-flush
```

`--seek-reopen` 在同一 VA display 新建 decoder，`--seek-flush` 调用
`avcodec_flush_buffers()` 后继续用原 decoder。每次成功输出应由首轮 30 帧、
重播 30 帧、重播后再次读取的旧尾帧组成。按顺序核对 61 个 NV12 帧哈希，
并检查每次 EOF 通知和对应的 daemon drain。

OPD2407 实测 HEVC/AV1 在同一 display 重建 decoder 均重播成功，
61/61 帧一致。启用显式 EOS 时，复用 decoder 的 flush 路径在第一帧
被旧 VA context 拒绝。Seek 实机对照

[FFmpeg 终止 context 重建候选](tests/ffmpeg-7.1-vaapi-eos-reset.patch)
在上述两个 FFmpeg 补丁之后应用。HEVC 和 AV1 在成功发出显式 EOS 后，
`avcodec_flush_buffers()` 保留原 VA display、配置和 frame pool，重建
终止的 VA context。AV1 同时释放旧的 VA film grain 引用。未启用显式 EOS
的 flush 路径沿用原行为。

在 `--seek-flush` 或 `--seek-reopen` 后追加 `--hold-tail`，可以验证旧
尾帧在换 context 前未下载的情形。探针先保留该尾帧，在切换 context 后
才首次下载，然后在重播结束后再次读取。成功输出的 61 帧仍按同一顺序
检查。探针记录客户端首次下载的时机，MediaCodec 可能已经交付该帧。

OPD2407 的 HEVC 与 AV1 各通过两次 flush 和一次 reopen 对照，每次均
匹配 61/61 帧。`--hold-tail` 在旧 context 销毁后首次成功下载旧尾帧。
Flush 实机证据

### HEVC 帧线程

在 trace、显式 EOS 和 context 重建三个补丁之后应用
[HEVC 帧线程候选](tests/ffmpeg-7.1-vaapi-eos-frame-threads.patch)。HEVC
worker 在 `hwaccel_mutex` 下传递同一份 VA 私有状态。第一个收到 EOF 且
拥有 VA context 的 worker 发出 EOS，后续 worker 复用 context 中的 EOS
标记。flush 等所有 worker 进入空闲状态，再替换帧线程暂存的 VA context。

在探针设置 `MMGA_EOF_PROBE_THREADS=0` 测 FFmpeg 自动线程数，设为 2 或 4
测固定帧线程数。沿用 `--seek-flush --hold-tail` 跨 context 校验旧帧，AV1
继续使用单线程。OPD2407 上 HEVC 自动启用 9 个 worker，和 2、4 线程
均匹配 61/61 帧。每个 context 在第 30 次成功 `vaEndPicture` 后
发出一次 EOS。HEVC 与 AV1 单线程对照也各匹配 61/61 帧。
帧线程实机结果

## Ubuntu 26.04 FFmpeg 8.0.1 调用点

OPD2407 的 Ubuntu `8.0.1-3ubuntu2` FFmpeg 在 128×128 HEVC Main 10
和 1280×720 HEVC Main 各提交 30 个 unit。连续输出的前 28 个 unit
从入队到出队最大值为 39.4–48.9 ms，最后两帧等待可恢复 drain 约 5 秒。
Mesa 的门槛从未就绪 slot 的 fence wait 开始计时，限于最后两个
pending unit。正常的终止 MediaCodec EOS 在该次 drain 完成后另行提交。
Ubuntu 实机时间线

Ubuntu 源包 `7:8.0.1-3ubuntu2` 的上游归档 SHA-256 为
`05ee0b03119b45c0bdb4df654b96802e909e0a752f72e4fe3794f487229e5a41`，
打包归档为 `a32bd75677bca735105b04a0ebd190a3481e0d8c2fcacd7d9f17524e240ee879`。
两份本机下载与 `.dsc` 一致。HEVC 的 `hevc_receive_frame()` 先读
`output_fifo`，之后在 `ff_decode_get_packet()` 返回 `AVERROR_EOF` 时
仍走 `ff_hevc_output_frames()` 排空 DPB。AV1 在 `current_obu` 耗尽后
的 `ff_decode_get_packet()` 仍可判断输入 EOF。这两个位置可以接入
驱动的显式 EOS，调用顺序要以 8.0.1 的实机时间线确认。
[Ubuntu 源描述](https://archive.ubuntu.com/ubuntu/pool/universe/f/ffmpeg/ffmpeg_8.0.1-3ubuntu2.dsc) ·
[HEVC](https://github.com/FFmpeg/FFmpeg/blob/n8.0.1/libavcodec/hevc/hevcdec.c) ·
[AV1](https://github.com/FFmpeg/FFmpeg/blob/n8.0.1/libavcodec/av1dec.c)

`8.0.1` 的 `hevc_decode_flush()` 和 `av1_decode_flush()` 都用
`FF_HW_HAS_CB(avctx, flush)` 派发 hwaccel 回调。候选将终止 context
重建放在 VA 回调中。HEVC 的帧线程把共享 VA 状态留在
`stash_hwaccel_priv`，候选在 `ff_thread_flush()` 等所有 worker
停稳后替换暂存的终止 context。两个导入点共用 context 重建逻辑。
[HEVC flush](https://github.com/FFmpeg/FFmpeg/blob/n8.0.1/libavcodec/hevc/hevcdec.c) ·
[AV1 flush](https://github.com/FFmpeg/FFmpeg/blob/n8.0.1/libavcodec/av1dec.c) ·
[帧线程](https://github.com/FFmpeg/FFmpeg/blob/n8.0.1/libavcodec/pthread_frame.c)

[FFmpeg 8.0.1 候选补丁](tests/ffmpeg-8.0.1-vaapi-explicit-eos.patch) 默认
沿用原行为。设置 `MMGA_VA_EXPLICIT_EOS=1` 后才查找 VA 私有入口，
缺少符号或驱动返回 `VA_STATUS_ERROR_UNIMPLEMENTED` 时继续原路径。
Kubuntu 的 QEMU 对照确认 HEVC Main 10 和 AV1 Main 8-bit 发出一次
drain，先提交全部 30 个 unit。终止 context 销毁后，FLUSH 和
重建解码器对照都能读取保留的旧尾帧。输入第 8 包后暂停 250 ms 或
1 s，各组在恢复输入后才排空。隐藏私有符号的对照 DSO 通过原空闲
排空路径完成同样的 30 帧。Ubuntu 发行包仍使用 Ubuntu
FFmpeg。候选的 OPD2407 MediaCodec 延迟和不同码流验收见下文的复验范围。
离线复验与命令
