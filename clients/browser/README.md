# 浏览器 AVC 隔离验收

## 2026-11-29 Firefox RDD 硬解复验

Firefox ESR 153.7.0 在 Anland KDE Wayland 会话保持 RDD seccomp，以
Debian llvmpipe 验证 Termux VA 的 NV12 PRIME2 两平面。联发科 MediaCodec
输出 300 帧，Firefox WebRender 通过 Zink/PanVK 导入原始 plane，页面
播放至 10 秒结尾。无回读轻量复测仍掉 266 帧，解码出口到 RDD 帧交付的
中位耗时为 39.21 ms。功能路径已经跑通，实时播放性能仍待修复。

真机功能验证 ·
轻量播放与时序 ·
MediaCodec SHM 交付拆分

## 2026-11-29 ANGLE Vulkan 直连复验

Anland Wayland 下用 `--use-gl=angle --use-angle=vulkan` 启动 Chromium，
`chrome://gpu` 显示 Mali-G615 的 PanVK Vulkan renderer。720p AVC 经
MediaCodec 输出 300 帧并播放至 10 秒。Termux:VA 记录 SHM transport。
启动参数和对照证据

## 2026-11-28 Anland Wayland 硬解实测

KDE 候选 rootfs 中运行 Chromium ARM64，保持默认 sandbox，通过
`/dev/mali0` 和 VA bridge 调用 `c2.mtk.avc.decoder`。640×360 和
1280×720 AVC 各完成 300 帧硬件输出，播放至 10 秒结尾。720p 截图和
浏览器 canvas 均观察到色块，但 BT.709 样本出现接近 BT.601 的颜色，
色彩准确性待修复。结果与复测参数

Firefox ESR 在同一 KDE 会话对照了 `/dev/mali0` 与 `/dev/dri/card0`。
RDD 报告 AVC 硬解不可用，页面以软件解码播放。
Firefox Anland 对照
后续临时 Firefox 探针期间发生 MediaTek V4L2 内核崩溃。不要重跑该故障路径。
Firefox ESR 153.7 的 ARM64 GTK 构建默认包含 V4L2；仅关闭 VA-API 不会禁止
V4L2 fallback。通用探针不再自动启动 Firefox。

## 2026-11-25 软件播放基线

这组历史测试只使用本地 HTTP AVC fixture，不访问 Android MediaCodec daemon，
不修改全局浏览器配置。Firefox 与 Chromium 均以 `nobody` 运行。

- **Firefox：实际播放通过，硬件解码未验收。** Marionette 页面状态为
  `ready=true`、`playing=true`、`readyState=4`，`currentTime` 从 0.7468 s
  墠至 1.779041 s。RDD 日志出现 `FFmpeg(FFVPX)` 和逐帧 `ProcessDecode`，
  但明确记录 `Video decode HWAccel=0`，因此这是软件解码，不是 VA-API
  硬解。Firefox 使用默认 sandbox 路径；本次没有加入 `--no-sandbox`，但未
  单独采集完整 namespace/seccomp 证明。
- **Chromium：实际播放通过，硬件解码阻塞。** 页面状态为
  `ready=true`、`playing=true`、`readyState=4`、`currentTime=3.9793 s`。
  Chromium 以 nobody、默认 sandbox 路径启动；日志确认 renderer/utility
  进程激活 seccomp-bpf。该私有提取构建没有 setuid `chrome-sandbox`，但
  unprivileged user namespace 可用。VA-API 初始化明确报告没有 suitable
  render node，`/dev/dri` 也没有 `renderD*`，所以不能宣称硬解通过。
- **该轮仅证明软件播放。** 浏览器成功启动、HTTP 200 或页面绘制都不能替代硬解证据。

## 复验

```sh
clients/browser/scripts/run-browser-avc.sh
```

脚本默认仅查找系统 Chromium。Chromium 私有提取版可这样运行；脚本不
安装任何 deb，也不使用 `--no-sandbox`：

```sh
CHROMIUM_BIN=/path/to/chromium \
CHROMIUM_PRIVATE_LIB=/path/to/private-libs \
clients/browser/scripts/run-browser-avc.sh
```

`results.json` 分开记录 `playback`、`media_hw_accel`、`sandbox_state` 和
`hardware_decode`，避免把页面播放误报为硬解。

在已隔离 V4L2 的环境中，可设置 `FIREFOX_BIN=/path/to/firefox` 显式加入
Firefox 软件播放对照。探针不会替调用方配置设备隔离；看到任何 `/dev/video*`
条目或无法检查 `/dev` 时直接退出。Firefox profile 关闭硬件视频解码，保留默认
sandbox。该入口不用于 Firefox 硬解验收。
