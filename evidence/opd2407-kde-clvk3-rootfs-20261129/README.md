# OPD2407 Debian 13 KDE rootfs 与 clvk -3 冷启动验收

2026-11-29 北京时间。Kubuntu 将已通过实机扩展 CTS 的
`mmga-clvk 3.0+gitd73cb4bd452f-3` 固化进 KDE + VA-API 归档。输入归档
SHA-256 为 `ce40a9ae6b7a8e9e47f9232390feda491aa8de50508b64113183f1ce4e77e229`，
clvk deb 为 `20a30c1716bb0473a20c9ff7c52cebfe7aa9751aad4f435394639806642878e3`。
逐成员比较确认 89,240 个归档条目的文件内容和 PAX 元数据一致。主 Debian
通过完整 xattr 解包以及 KWin、PanVK、EGL、Wayland、GBM、clvk 和 VA-API
校验。Android 将同一归档导入新容器 `mmga-kde-clvk3-20261129`。
归档校验和 ·
严格校验 · 导入记录

- **OpenCL。** UID 62000 使用默认 OpenCL ICD 和包内 PanVK ICD，
  Mali-G615 MC6 通过 16 批 × 8 次 enqueue 的 65,536 项 vector-add，
  回读 SHA-256 为 `8b036807d793e14ce8722e017c3c47eee9da5a8a5752d3837498f1fd205b2a24`。
  日志
  同一归档的严格校验解包完成 15/15 项 OpenCL 扩展 CTS，2D image
  140/140 子用例通过。扩展 CTS 实机记录
  随后 1D、1D array 和 1D buffer 通过 372 个子用例。重启恢复后，
  2D array 全格式用时 172 秒，3D 全格式用时 170 秒，各通过 140/140。
  2D array 实测 ·
  3D 实测
- **KDE Wayland。** Anland 5.24 下，默认 PanVK import 的第一次冷启动在
  30 秒测试中途仍显示 Plasma 启动画面，结束时显示壁纸和面板。
  第二次冷启动中，并行 GLES 与 Vulkan 的 DMA-BUF 客户端分别活跃
  89.837 和 89.909 秒，均在实屏截图中可见。计数是 Wayland buffer 提交。
  实屏 · GLES · Vulkan ·
  FD 采样
  同一归档随后通过 600 秒并发实屏测试，期间经 Android 触控打开和关闭
  Kickoff。600 秒长跑与触控
  关闭 TouchIdle 后完成三组原生和 Anland 的同 60 Hz 对照，SurfaceFlinger
  中 Anland 呈现间隔 p95 为 16.902–16.928 ms，原生为 16.761–16.793 ms。
  实验结束已恢复设置。同频呈现
- **设备状态。** 测试使用 host-PID 和 SELinux Permissive。测试窗口内
  无匹配 GPU 或内核故障。boot ID 保持一致。候选退出、会话后代已回收，
  主 Debian 保持运行，Android launcher 恢复前台。
  清理记录

归档包含 VA-API `27.0.0~devel+git07cd3a1-4`。新容器的 Chromium 156
以 ANGLE Vulkan 调用 PanVK，并通过 MediaCodec 播完 720p AVC。
GPU 进程采样为 `Seccomp=0`，视频桥接使用 SHM。
本归档的 Chromium 复验

同一归档上的 Firefox 153.7.0 候选在 `Seccomp=2` 的 RDD 内初始化
VA-API。MediaCodec 输出一帧，桥接经 SHM 和 CPU copy 导出线性 PRIME2，
随后 Firefox 拒收 surface 并回退软件。同一测试窗口内，内核报告跨
context 的 `GPU_SHAREABILITY_FAULT` 并完成 GPU reset。故障来源待定位。
Firefox 实机记录
重启后，RDD 保持 `Seccomp=2`，使用软件 EGL 验证 PRIME2，主图形沿用
Zink/PanVK。定点复验硬解 300 帧，PRIME2 导出中位数 37.677 ms，页面掉
276 帧。Firefox 300 帧定点计时

本归档的 VA-API 驱动还通过 FFmpeg 720p AVC High、HEVC Main、VP9 Profile 0
和 AV1 Main 硬解。四种格式均由 MediaTek MediaCodec 输出 30 帧，逐帧 NV12
哈希与软件解码一致。FFmpeg 四种格式实机对照
HEVC 和 AV1 默认尾帧等待约 5 秒，进程级空闲阈值对照将其缩短到约 0.21 秒，
12 次均通过逐帧校验。尾帧等待实测
保留 4 帧的 libavcodec 探针在 HEVC 和 AV1 上先到达库内输入 EOF 及公开 EOF，
再同步末尾 surface。长等待约 5.08 秒。库内 EOF 实测
同归档的独立前缀中，单线程 FFmpeg 使用显式 EOS 后，HEVC 和 AV1 的
尾帧下载 p95 分别为 55.351 ms 和 50.558 ms，各 20 次逐帧一致。
同一个 VA display 上新建 decoder 可完整重播并读回旧尾帧。
显式 EOS · Seek
独立的离屏探针直接导入 30 个 decoder LINEAR YV12 DMA-BUF，120 个
Y/U/V 样点匹配，30 个 release fence 均成功等待。
30 帧 YV12

同一归档通过 720p HEVC Main 硬编码的 30 帧软件回读。VP9 Profile 0 编码
在 MediaCodec 组件选择处失败，需按设备能力声明 VA 编码 entrypoint。
HEVC 与 VP9 编码对照
独立 CodecStore 候选按 OPD2407 声明过滤 EncSlice，AVC Main/High 和 HEVC Main
各通过 30 帧编码回读，四种硬解各通过两种 SHM 交接。CodecStore 复验

Kubuntu 工件和完整实机日志位于 `build/kubuntu-kde-candidate/clvk3-20261129T044042Z/`。
使用[通用包替换脚本](../../scripts/repack-rootfs-package.sh)重打 clvk 包。

```bash
scripts/repack-rootfs-package.sh mmga-clvk "$base_tar_zst" "$base_sha256" \
    "$clvk_arm64_deb" "$new_output_directory"
```
