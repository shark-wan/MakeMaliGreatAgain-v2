# Debian VA-API 解码验证

在 Kubuntu 生成 30 帧、720p、8-bit 4:2:0 的 AVC High、HEVC Main、
VP9 Profile 0 和 AV1 Main（profile 0）输入。使用同版本 FFmpeg 和编码器
可重复生成，输出目录包含 `ffprobe` 摘要和输入 SHA-256。

```sh
codec/scripts/run-vaapi-decode-matrix.sh generate /tmp/mmga-va-fixtures
```

把 fixture 目录和脚本复制到 Debian 13。用独立的 Android Termux:VA
daemon socket，运行以下命令。两次运行均要求输出目录尚未创建。

```sh
codec/scripts/run-vaapi-decode-matrix.sh run \
    /var/tmp/mmga-va-test/termux-va.sock /var/tmp/mmga-va-fixtures /var/tmp/mmga-va-results
```

脚本默认使用包内 `mmga-vaapi`。可在最后追加另一个同接口 launcher，或
通过 `MMGA_VAAPI_DEVICE` 指定 libva 设备。每次 FFmpeg 调用默认限时
20 秒，可用 `MMGA_VAAPI_TIMEOUT_SECONDS` 调整。逐项检查内核日志时，
设置 `MMGA_VAAPI_CODEC` 为 `avc`、`hevc`、`vp9` 或 `av1`，每次只运行一项。

`results.tsv` 记录各格式的结果。每项保留 FFmpeg 日志、退出码、输入哈希、
逐帧大小和 MD5。VA-API 路径指定原生 FFmpeg 解码器，通过 `hwdownload`
下载 NV12；软件参考也输出 NV12。两侧都必须交付 30 帧，每帧 1,382,400
字节，逐帧哈希需按输出顺序完全一致。脚本会记录全部格式，任一失败时
退出 1。

实机验收时，从测试窗口内的 Android daemon 日志为每一项核对 MediaCodec
组件名、传输模式和输出帧数。`c2.mtk.*` 组件和通过的像素对照共同证明
MediaTek 硬解。记录测试前后 boot ID 和增量内核日志。本测试覆盖离屏
VA-API 下载，浏览器播放、DMA-BUF 直通及实时性能分别验证。

## 验收已启动的 Droidspaces 容器

在 Kubuntu 上连接 USB ADB root shell，提供已验证的 Android Termux:VA
daemon 和上述 fixture 目录。容器需启用 GPU Access，并安装 Debian
`ffmpeg`、`mpv` 和项目 `mmga-vaapi` 包。

```bash
ANDROID_SERIAL="$SERIAL" codec/scripts/run-imported-container-media.sh \
    "$CONTAINER" "$ANDROID_DAEMON" /tmp/mmga-va-fixtures
```

runner 依次验证四种编码在两种 SHM 传输下的 30 帧解码，AVC Main/High 和
HEVC Main 各 30 帧编码，以及 MPV `vaapi-copy` 离屏输出 30 帧。它使用
容器 `mmga` 的 UID/GID 及私有 VA-API 设备，遇到 GPU 或内核 fault 时
结束当前用例。输出目录包含逐帧校验、MediaCodec 日志、编码产物及内核记录。
