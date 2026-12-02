# Firefox RDD H.264 VA-API 导出深度对照

OPD2407 的 FFmpeg 探针
在收到下一帧引用后导出上一帧，稳态从约 29–30 fps 提高至 56–58 fps。
两个深度 2 轮次的首帧导出分别比相邻的深度 1 增加 24 和 59 ms。
Firefox 候选沿用同一接入点，在 RDD 内的 FFmpeg 解码任务队列上验证。

Firefox ESR 153.7.0 的 `MediaFormatReader::DecodeDemuxedSamples` 每次只
跟踪一个视频解码请求。若当前请求返回空 `DecodedData`，
`NotifyNewOutput` 仍会调度更新，并由 `NeedInput` 允许请求下一包。
`RemoteDecoderParent::DecodeNextSample` 在同一顺序中汇总输出，可返回空
数组。常规视频播放走单样本 `Decode`，现有 `DecodeBatch` 的调用方是
WebAudio，RDD 也逐样本等待底层解码结果。

[候选补丁](patches/firefox-vaapi-queue-depth.patch)只在 GTK 的 RDD H.264
VA-API 解码且未声明低延迟时允许深度 2。首次成功 receive 持有一个
待导出的 `AVFrame`。下一次成功 receive 后先导出待处理帧，再轮转
两只 `AVFrame`，保持返回顺序，并复用原有 surface 引用而省去逐帧克隆。
待处理帧保留相应的字节偏移和输入起止时间。导出读取该帧的 PTS、DTS、
duration 和颜色信息，Firefox 图像池引用该帧所属的 FFmpeg hardware
frame context。这样下一包重配 codec context 时，旧表面仍由对应的池
持有。PRIME2 导出、`vaSyncSurface`、DMA-BUF 导入和 RDD broker 延续原路径。

正常 drain 先返回待处理帧，再读 FFmpeg 自己的尾帧。Firefox 在 demux
结束或等待新数据时会调用 drain，只要输入帧数与输出帧数不同，就会收集
尾部输出，直到返回空结果。Seek 触发 flush，待处理帧与 FFmpeg 内部帧
一同丢弃。Shutdown 在释放 codec context 和 VA display 前释放待处理帧。

```sh
MMGA_FIREFOX_VAAPI_QUEUE=1 MMGA_FIREFOX_VAAPI_TIMING=1 \
  clients/browser/scripts/build-firefox-arm64.sh SOURCE_TARBALL BUILD_DIRECTORY
python3 clients/browser/scripts/run-firefox-rdd.py FIREFOX OUTPUT \
  --performance --vaapi-timing --vaapi-queue-depth 2
```

用同一候选包分别传 `--vaapi-queue-depth 1` 和 `2` 对照。深度 2 需要
RDD FFmpeg 日志出现 `MMGA VA-API queue depth 2`，EOS 和 seek 测例
可以检查对应的 `drain pending pts` 与 `flush pending pts`。
观察 300 帧 PTS、首帧、呈现帧率、掉帧、导出分位数和 sandbox 状态。
用 `inspect-firefox-bridge-timing.py --queue-overlap` 核对 PTS 顺序，
并统计有多少次下一帧的 MediaCodec 入队早于上一帧的 dequeue 或
PRIME2 导出完成。
还需用单帧流、含 B 帧的长 GOP 流、重复 seek 和流中分辨率变化验证
尾帧、排序、旧图片清理和表面池生命周期。

OPD2407 Firefox 四轮实测
验证了 300 帧 CFR AVC I/P 顺序和 EOS 尾帧交付。深度 2 将两轮播放
耗时降至 10.017 和 10.006 秒，对应掉帧 37 和 29 帧。

## 生命周期验收

在 Kubuntu 上用 FFmpeg 与 FFprobe 生成片源。生成器逐帧检查 PTS、
尺寸、关键帧和 B 帧，随后用 FFmpeg 软件解码检查完整性。各片源
及其 PTS 参考由输出的 `manifest.json` 和 SHA-256 标识。

```sh
python3 clients/browser/scripts/prepare-firefox-queue-fixtures.py NEW_FIXTURE_DIR
```

| 片源 | 内容 | 深度 2 的验收信号 |
| --- | --- | --- |
| `single.mp4` | 640×360，1 秒，唯一帧 PTS 0 | RDD 先记录 `drain pending pts=0`，再成功导出和交付该帧。页面触发呈现回调并到达 EOS。 |
| `bframes.mp4` | 640×360，25 fps，单个 125 帧 GOP，82 个 B 帧 | RDD 交付顺序逐帧匹配软件解码的 PTS，deferred drain 和 FFmpeg 内部重排尾帧均有记录。 |
| `seek.mp4` | 640×360，25 fps，8 秒，每秒一个 IDR | 页面依次跳至 5.2、1.2、3.2 秒。每次从相应 IDR 开始形成独立的 RDD 记录，flush 释放上一段待导出帧。 |
| `resize.mp4` | AVC3，25 fps，2 秒时从 320×192 切换到 640×368 | 旧解码器交付 PTS 1,960,000 µs 的尾帧，新解码器从 2,000,000 µs 开始，页面与帧回调均观察到尺寸切换。 |

在与四轮对照相同的私有设备视图、生产 VA 包和 Android daemon 下，
为每个片源分别用深度 1 和 2 运行以下命令。seek 轮额外传
`--seek-to 5.2 --seek-to 1.2 --seek-to 3.2`。seek 测试先完整读取
小片源到本地 Blob，确保页面可以随机访问。

```sh
/usr/bin/mmga-vaapi /run/mmga-vaapi/termux-va.sock \
  python3 run-firefox-rdd.py FIREFOX NEW_OUTPUT \
  --performance --vaapi-timing --vaapi-queue-depth DEPTH --fixture CASE.mp4
python3 clients/browser/scripts/verify-firefox-queue-lifecycle.py \
  FIXTURE_DIR/manifest.json CASE NEW_OUTPUT
```

检查器按 RDD `ProcessFlush()` 划分 seek 前后的 PTS。页面以各 seek
完成后的首个视频帧回调报告呈现时间。普通 AVC3 SPS 切换由 Firefox
`MediaChangeMonitor` drain、flush 并重建解码器。本例验证这个切换
路径。libavcodec 单个实例内部更换 hardware frame context 仍需单独覆盖。
B 帧的显示顺序以 `AVFrame` PTS 为准，MediaCodec 的合成 unit ID
用于匹配解码表面。

在 Kubuntu FFmpeg 8.0.1-3ubuntu2 和 Chrome 158.0.8127.88 的软件对照
上，四个片源均播放至 EOS。单帧和 B 帧片源分别呈现 1 和 125 帧，
三次 seek 后首帧分别落在 5.2、1.2 和 3.2 秒，AVC3 的两个尺寸均
进入呈现回调。此轮验证了片源与页面事件。RDD 的硬解输出及所有声明的
flush 覆盖率要用设备运行记录判定。

Mesa 的 H.264 bridge 会重建 SPS 转交 MediaCodec。B 帧片源选用
3 个参考帧，避免触发 5 个参考帧时的启动缓冲。bridge 每个 codec
实例仅发出一次可逆重排 drain。诊断表现时用 `DMD_VA_LOG=1` 保存
`terminal reordered fence`，用 Android daemon `-v` 保存 `drain request`
和 `drain #N complete, session continues`。Firefox 的 `ProcessFlush()`
说明 Firefox 请求的解码结果已丢弃，Android 层的 drain/flush 依据
daemon 的记录判定。

OPD2407 八轮生命周期矩阵
确认单帧 EOS、重复 seek 和 AVC3 尺寸切换在深度 1 和 2 均通过。
B 帧长 GOP 暴露了深度 1 的启动停滞和深度 2 的重排尾帧 drain 阻塞。
深度 2 继续作为显式启用的候选。

## 显式 EOS 候选

Firefox ESR 153.7.0 的 `MediaFormatReader` 在 demux EOS、等待新数据和
更换流时调用 drain。候选把已确认的 EOS 和将被替换的解码器的 drain
标记沿 `PRemoteDecoder` 发送给 RDD。等待新数据仍使用原来的 drain。
Seek 继续调用 `Flush()` 并丢弃待导出帧。FFmpeg 7.1.5 在 H.264 收到
null packet 时只交付其内部的重排帧。深度 2 会先导出已持有的
`AVFrame`，这个位置正是实测阻塞点。

启用候选后，Firefox 通过 libva `vaGetLibFunc()` 查询
`mmgaVaDecodeSurfaceEndOfStreamV1`。RDD 在终止 drain 的 VA-API 尾帧
导出前传入 surface ID。Mesa 从 surface 找到原 decoder，检查 AVC
解码会话是否仍有未就绪的 fence，按已提交的 AU 进度去重，再发送现有
daemon drain。MediaCodec 返回剩余帧后执行 flush。对应 fence 等待
最多 5 秒。常规导出不调用该入口，驱动未实现该入口时使用原行为。
暂时缺数据时仍由现有行为处理，因为 MediaCodec flush 会清空参考链。

```sh
MMGA_FIREFOX_VAAPI_QUEUE=1 MMGA_FIREFOX_VAAPI_TIMING=1 \
  MMGA_FIREFOX_VAAPI_EXPLICIT_EOS=1 \
  clients/browser/scripts/build-firefox-arm64.sh SOURCE_TARBALL BUILD_DIRECTORY
MMGA_VA_LINEAR_PRIME2=1 MMGA_VA_SHM_ON_CONTROL=1 MMGA_VA_ENCODER_CATALOG=1 \
  MMGA_VA_DECODER_TIMING=1 MMGA_VA_EXPLICIT_EOS=1 MMGA_VA_AVC_SURFACE_EOS=1 \
  vaapi/scripts/build-mesa-candidate.sh MESA_SOURCE DEBIAN13_ARM64_SYSROOT BUILD_DIRECTORY
```

真机复验用同一 B 帧片源及 daemon，固定 Firefox 深度 2。Mesa 的
`AVC explicit drain after unit=125` 和 daemon 的唯一 drain 请求
须出现在 AU 122 与 125 交付前。RDD 须按 PTS 交付全部 125 帧并达到
页面 EOS。回归用单帧、300 帧 CFR AVC I/P、重复 seek、EOS 后 seek
重播、分辨率切换和分段供数覆盖尾帧与参考链。现有长 GOP 的深度 1
启动停滞发生在 drain 之前。仍处于 MediaCodec bootstrap 且未能提交
AVC AU 的异常终止会报告解码失败。
