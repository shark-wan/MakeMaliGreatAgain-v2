# OPD2407 KWin live display debug (2026-11-27)

设备：OnePlus OPD2407、Android 16、Mali-G615 MC6。采样经
`adb -s 127.0.0.1:5555` 完成。设备时间为 CST（UTC+08:00）。

## 排查 1：KWin / Mali 未启动或没有渲染帧

**结果：排除“compositor/renderer 未启动、无法绘制场景”这一原因。**

2026-11-27 15:38 CST 的实时进程快照显示，Debian 13 容器内有
`startplasma-wayland`、`plasma_session`、`kwin_wayland_wrapper`、
`kwin_wayland` 和 `plasmashell`。KWin PID 899377 的环境含
`ANLAND_DRM_DEVICE=/dev/dri/card0`、`ANLAND_SOCKET=/run/mmga-anland/display.sock`、
`WAYLAND_DISPLAY=wayland-0`；其 fd 19 指向 `/dev/dri/card0`，fd 20 和 22 指向
`/dev/mali0`。这证明当前 KWin 已打开 DRM primary node 与 Mali 设备。

同一时段 `/data/local/tmp/mmga-kde-vertices.log` 记录了 KWin 的
`MMGA beginFrame/endFrame`、`plasmashell` 场景项和完整 `2800x2000` render
region；对应 `endFrame` 报告 `glError 0`。因此当前运行能初始化 PanVK/Zink 并绘制
KWin 场景。它**不证明** Anland present 已被 consumer 接收，也不证明像素已到达
SurfaceFlinger。

采样时 Android 前台仍是 Droidspaces 主界面；Anland consumer Activity 在后台且
`mAppStopped=true`。KWin 日志同时有 `consumer disconnected, entering fallback` 和
`frame commit dropped, reason 2`。接下来单独验证 consumer Activity 的 Surface
生命周期与前台呈现，不重启容器或 KWin。

## 排查 2：当前 KWin 遭遇 FD 耗尽

**结果：排除当前 KWin 因 `RLIMIT_NOFILE` 耗尽而无法呈现。**

同一轮采样中，PID 899377 的 `Max open files` 为 32768/32768，打开 FD 数为 130，
其中没有 `sync_file`；其实时日志最后写入时间为 15:38 CST，未出现
`Too many open files`。日志里确实存在的 `MESA: failed to import sync file` 与
`GLib-ERROR ... Too many open files` 位于容器
`/opt/mmga-display-test/run/plasma-startup.log`，该文件最后写入于 10:07 CST，且错误
属于旧 KWin PID 298397，不能解释当前 PID 899377 的呈现失败。FD 耗尽仍是旧运行需要
单独修复/防回归的问题，但不是本次当前进程断帧的原因。

## 排查 3：consumer Activity 在后台是黑屏的唯一原因

**结果：排除“只要把 consumer Activity 置前就能显示 KDE”这一假设；后台状态是
断连触发因素，但不是黑屏的充分根因。**

2026-11-27 15:40 CST 将既有 `com.anland.consumer.mali` Activity 置前，没有重启
consumer、KWin 或容器。随后 Activity Manager 报告该 Activity `visible=true`、
`reportedDrawn=true`、`allDrawn=true`；SurfaceFlinger 出现其
`SurfaceView(...)(BLAST)` layer。KWin 日志新增 `consumer reconnected`，Android
`BufferQueueProducer` 对该 Surface 持续约 46–50 FPS 排队，consumer pacing 采样为
`queue_fail=0`。这些结果确认前台切换恢复了 consumer Surface 和队列活动。

但同一时段 2800x2000 设备截图为全黑，没有 Plasma panel 或桌面像素。因此前台
consumer 是必要的运行条件，却不足以解释/修复黑屏。截图 SHA256：
`b64c70e06e9bb121f7ed2cf83831c2c11bc56604b913ecf542901ad870f8f996`（临时文件
`/tmp/mmga-screen-consumer-front.png`，未纳入仓库）。后续继续检查 KWin 当前锁屏状态、
输出缓冲像素与 present/consumer buffer 的关联。

## 排查 4：producer DMA-BUF 当前内容为零

**结果：确认抽样时 KWin 所持的五个 Android pixel DMA-BUF 均读出零值；这把当前黑屏定位到 producer buffer 内容，但尚不能单凭异步 CPU 读取定责 KWin scene render。**

2026-11-27 当前会话中，KWin PID 977273 持有五个 Android gralloc DMA-BUF。fdinfo 显示 exporter 为 `mtk_mm-uncached`，每个 buffer 为 `2800x2000`、stride `11200`、allocation size `22401024`。只读探针用 `pidfd_getfd` 复制 KWin 已持有的 fd，经 `DMA_BUF_IOCTL_SYNC(START|READ)` 后只读 mmap 前 `22400000` 字节。对五个不同 inode（57585–57589）每 32 像素采样一次，全部 `RGBA=0,0,0,0`；四角和中心同样全零。检查的其他 fd 是这五个 inode 的重复引用。探针源码：[dmabuf-sample.c](../tests/diagnostics/dmabuf-sample.c)。

同一轮检查中，consumer Activity 是 top-resumed；SurfaceFlinger 的 2800x2000 `SurfaceView(BLAST)` layer 覆盖全屏，Android BufferQueue 持续约 50 FPS 且 `queue_fail=0`。设备截图为全黑，仅有鼠标光标。但本探针没有等待 KWin acquire fence，也没有把读取与某个已 queue 的 buffer/present 序号关联；`DMA_BUF_IOCTL_SYNC` 提供 CPU cache coherency，不代替 GPU 完成 fence。因此结论严格限于抽样瞬间 producer buffer pool 的 CPU 可见内容为零，不能据此单独排除 consumer / SurfaceFlinger 的时序或同步问题。

候选 KWin 库中的 `MMGA beginFrame/endFrame` marker 存在，但该设备当前 `libkwin.so.6.3.6` SHA256 为 `44a4e03f30c959141a4b7d7b4d033a607b8c7d05b97d909a06db3e517bd11c59`，不同于 diagnostics candidate 记录的 `f14ade69bdb5d39ef3764b728bde40fa1a648db371ae3258ebca517d9da8e30e`；运行库有 frame markers 和旧版 `consumer disconnected, entering fallback`，却没有 `Anland session invalidated; source` / `ANLAND_SCENE_DROP_INVALIDATED`。本次日志没有 MMGA frame markers，不能将其缺失视为未执行 `beginFrame/endFrame`：当前 Qt logging category 输出配置尚未验证，设备运行的也不是 transition-diagnostics candidate。

下一步先确认 `kwin_backend_anland` 的 info 级日志确实开启，并通过受控的新 KWin session 部署 source-matched diagnostics candidate；随后以单一 session generation 关联 target、`beginFrame/endFrame`、DMA-BUF 像素抽样、commit、fence 和 `PRESENTED` 事件。不要在此之前将全零样本归因于 PanVK 或 Android consumer。

## 本轮现场状态核验（2026-11-27）

### ADB 通道

13:17 UTC 的首次探测遇到 `127.0.0.1:5555` 暂时拒绝连接、设备列表为空。13:23 UTC
重试时该端口已监听；执行 `adb connect 127.0.0.1:5555` 后识别到 OPD2407
（product `OP615AL1`），root ADB shell 正常。该首次连接失败是短暂的接入问题，不是
KWin 显示根因。

### 当前没有运行 KDE/Anland 桌面会话

在 2026-11-27 13:23:53 UTC（设备 21:23:53 CST）的只读采集中：

- Android `ps -A` 中没有 `kwin_wayland`、`kwin_wayland_wrapper`、`startplasma-wayland`
  或 `plasmashell`；`/data/local/tmp/mmga-kde-restored-20261127.log` 最后修改时间为
  21:01:21 CST，早于本轮采集。
- `/data/local/Droidspaces/bin/droidspaces show --json` 报告 5 个容器配置中仅
  `Debian` 正在运行。专用 `mmga-display-live-kde-20261125` 和
  `mmga-display-live-20261125` 的 `pid` 均为 `NONE`。
- `com.anland.consumer.mali` 进程仍存在，但其 `SettingsActivity` 在后台；top-resumed
  Activity 是 `com.droidspaces.app/.MainActivity`。SurfaceFlinger 当前层列表没有可见的
  Anland consumer SurfaceView。此时 consumer 没有承载活动的 KWin 输出。
- 本轮 2800x2000 截图显示 Android 端的 Droidspaces 页面，不包含 KDE 桌面；截图只留在
  被忽略的本地 `build/anland-live-capture-*`，没有提交。

因此，**本轮屏幕没有 KDE 是因为当前没有启动任何 KWin/Plasma 会话**。这解释当前状态，
但不解释 2026-11-27 之前 KWin 运行时仍出现的黑屏。专用容器的 rootfs 与配置仍留在设备，
其中 KDE 容器配置禁用内建 Anland 并绑定测试 socket 目录，另一容器提供 Anland endpoint；
两者均停止。当前活动的 `Debian` 容器和它的 `/run/display.sock` 不能仅凭存在就视为该专用
KDE+daemon 测试栈已经启动。

此次只做了 ADB 查询、容器状态查询和截图，没有启动/停止容器、改变 Activity 前台、改配置、
重启服务或修改设备文件。这个即时状态已足以解释**当前没有桌面帧**，但不能作为既往黑屏的
根因结论。后续应在专用测试容器中恢复 daemon 与 KWin，再把 consumer 置前，复测 scene
buffer、Anland commit/present 和实际屏幕像素。

### 可复现采集器

[`scripts/capture-anland-live-display.sh`](../scripts/capture-anland-live-display.sh) 采集
Activity、Window/SurfaceFlinger layer、Android 进程、Droidspaces 容器状态、指定 KWin/daemon
日志和截图；只读运行，不切换前台或重启服务。输出默认写入被 Git 忽略的
`build/anland-live-capture-<UTC timestamp>/`，并为采集文件生成 SHA-256 manifest。本轮在
ADB 暂不可达时验证了失败路径；随后执行完整采集并成功取得上述状态。脚本语法和 `--help`
检查通过。`shellcheck` 未安装，尚未运行。输出证据保留在执行机的 ignored `build/` 中，
需要时可按同一命令复采：

```sh
scripts/capture-anland-live-display.sh 127.0.0.1:5555
```

## 排查：consumer 默认 socket path 指向不存在的 endpoint

恢复专用测试栈后，直接把既有 `com.anland.consumer.mali` 的
`MainActivity` 置前时，Activity 没有保持在主界面，而是转入 `SettingsActivity`。只读检查
`/data/user/0/com.anland.consumer.mali/shared_prefs/anland_settings.xml`，其中没有
`socket_path` 项；Anland v5 consumer 因而使用默认
`/data/local/tmp/display_daemon.sock`。该文件不存在，而本轮专用 display-daemon 的实际
endpoint 是 `/data/local/tmp/mmga-display-live-20261125-di/display.sock`。

用一次性 Intent extra 指定实际 socket（未写入 SharedPreferences）：

```sh
adb -s 127.0.0.1:5555 shell am start \\
  -n com.anland.consumer.mali/com.anland.consumer.MainActivity \\
  --es socket_path /data/local/tmp/mmga-display-live-20261125-di/display.sock
```

验证结果：`MainActivity` 成为 top-resumed Activity，SurfaceFlinger 新建可见的
`SurfaceViewcom.anland.consumer.mali/com.anland.consumer.MainActivity` layer；
consumer 日志报告 Surface 为 `2800x2000`、收集 5 个 format-1 DMA-BUF 并 `connected`；
本轮 display-daemon 日志也记录 `consumer connected, 5 fds` 与 `screen info 2800x2000`。
因此本次确认 consumer、Surface 和 socket/FD handshake 可用，**排除“当前 consumer 进程本身
无法启动或无法连接 display-daemon”这一原因**。KWin/Plasma 此时尚未启动，consumer 画面仍
不能作为 KDE 上屏验收。

下一步保持该已置前的 consumer 和现存 socket，启动已恢复的专用 KDE 容器中的 KWin，确认
KWin 是否连接同一个 daemon、生成非空 scene frame 并到达屏幕。Android app 的默认 socket
配置仍未持久修改；此次使用 Intent override 是可逆的一次性诊断设置。

## 排查：KWin / Anland 通用 SHM 输出链路未工作

**结果：排除“KWin 完全不能向 consumer 输出 Wayland client 内容”这一假设；KDE
桌面本身仍未通过验收。**

本轮用 host-PID launcher 在已有 KWin Wayland session 中运行
`weston-simple-shm`，没有重启 KWin、Plasma、daemon 或 consumer。2026-11-27
14:03 UTC 截图 `/tmp/mmga-live-weston-shm.png`（SHA-256
`075322e03fc2278cf981e2896245977a95d762796f85477fa5c07245abd6fac4`，仅保留在被忽略的
`/tmp`）清楚显示中央彩色 SHM 窗口与黑色输出背景；对应 consumer Surface 仍为
`topResumedActivity`，pacing 连续报告 `queue_fps=49–50`、`queue_fail=0`。KWin 的
Anland backend 启动日志报告 `outputs 1 screen 2800 x 2000 refresh 120000 mHz`；daemon
同一 session 日志报告 `producer connected` 与 `fds delivered to producer`。这组交叉证据
证明该 KWin session 的 Wayland SHM client 经 KWin scene、Anland producer、Android
consumer 到达物理屏幕，不只是 Surface/queue liveness。

该结果**没有证明** Plasma desktop containment、panel 或 wallpaper 被绘制；截图背景仍黑，
也不能证明 DMA-BUF/EGL client 或所有 KWin damage path 正常。下一步检查 plasmashell 的
Wayland surface、containment/panel geometry 与同一 KWin 输出关联，并与这个已知可见的 SHM
window 对照。

## 排查：容器 UID 无法打开 card0 或 Anland bind socket

**结果：确认冷启动后的首次 KWin 失败来自容器节点权限，而不是 KWin 渲染器或
Plasma scene；修正这两项权限后，KWin、plasmashell 与 Anland consumer 重新建立。**
该权限结论不解释修正后仍然全黑的 Plasma 输出。

冷启动后先启动 `mmga-display-live-kde-20261125`，再以 `62000:62000`、补充组
`62000,786` 在 host-PID 入口中运行 `start-anland-plasma.sh`。第一轮日志立即重复出现：

```text
kwin_core: Failed to open drm node: "/dev/dri/card0"
kwin_backend_anland: ANLAND_DRM_DEVICE "/dev/dri/card0" could not be opened
kwin_core: Failed to open drm node: "/dev/dri/renderD128"
kwin_backend_anland: no usable DRM render device; cannot bring up OpenGL compositing
```

容器内可见的 `/dev/dri/card0` 为 `crw-rw---- UID 1000 GID 1000`，而 KWin 以
UID 62000、GID 62000 和补充组 786 运行，因此不在节点 owner 或 group 中。另一次
host-PID 探针直接得到 `/run/mmga-anland/display.sock: Permission denied`；宿主 bind
目录是 `0750 root:10291`，与容器内 `62000` 无交集。可见 socket 存在、consumer 也已
连接 daemon，并不代表 KWin 能打开它。

受控修正只应用于测试栈：

```sh
chgrp 62000 /proc/<container-init-pid>/root/dev/dri/card0
chgrp 62000 /data/local/tmp/mmga-display-live-20261125-di
chmod 0770 /data/local/tmp/mmga-display-live-20261125-di
```

修正后 `62000:62000` 的探针可读写 card0 和 display socket；随后 KWin PID 19160、
`plasmashell` PID 19320 与 consumer 同时运行，daemon 报告 `producer connected` 和
`fds delivered to producer`，日志进入 PanVK/Zink 初始化。该次会话截图仍为全黑，
截图 SHA-256 为
`b104c2f5a6e0a32a0c9e8be3a973f48c319467c53664b6f874b23fb2c82bc23c`。因此权限是
首次启动失败的独立根因，但**不是**修正后 Plasma 黑屏的充分解释。

`start-anland-plasma.sh` 现已对 socket 与 DRM 节点的 UID 可读写性做显式预检，避免把
权限失败误判为 compositor 无输出。Droidspaces 重启后 bind 目录 mode 会恢复，测试入口
需在启动容器后重新设置组权限。

## 排查：consumer Surface 持续 50 FPS，但 KWin 持有的 buffer 未更新

**结果：排除“Anland consumer 已停止排队”和“KWin 没有持有 Android 输出
DMA-BUF”；当前 consumer 正在持续消费，KWin 持有的十个 DMA-BUF 引用也没有随
SurfaceFlinger 的 frame 数更新。黑屏位于 KWin 向这些输出 buffer 写帧之前或写帧
失败，而不是 Android consumer 不再取帧。**

在权限修正后的同一次会话中，PID 19160（KWin）的 fd 34、35、37、44、45、48、49、
50、52、53 都指向 `SurfaceViewcom.anland.consumer.mali/...` 的
`mtk_mm-uncached` DMA-BUF，`size=22401024`（2800×2000，stride 11200）。fd 34/35/37
的 inode 为 375/376/378，其余是同一组 inode 的重复引用；这表明 KWin 已经完成
buffer import，而不只是拥有 socket。

只读 `tests/diagnostics/dmabuf-sample.c` 的已部署副本对每个 fd 抽样 32 像素，
`sampled nonblack=0`，但中心点为 `97,97,97,255`；这证明整个 frame 不是纯零，而是
接近黑的桌面背景。抽样值与截图的全黑边界不矛盾：A/B 采样没有捕获 panel 的 56 px
区域，不能据此声称“全 buffer 非零”。

同时：

- Android `BufferQueueProducer` 对该 Surface 连续报告 `fps=50.05–50.17`，
  `queue_fail=0`；
- KWin 的 `/proc/19160/io` 在 2 秒内仍增长约 1632 bytes，进程可调度；
- SurfaceFlinger 的 SurfaceView layer 的 buffer identity 与 `frame` 持续变化
  （采样时 `frame=60017`），但 KWin 持有的 FD inode 集合没有变化；
- 同 session 的 `plasmashell` 在 `qt.qpa.wayland: eglSwapBuffers failed with
  0x300d, surface: 0x0` 之后没有再出现可见的 scene buffer 更新。

本轮证据把问题缩小到“KWin 没有把合成后的 scene 写入已导入的 Android output
buffer”，而不是 consumer 掉线或 GPU 初始化失败。下一项实验必须在不重启 session
的改变下触发 KWin damage，并比较 `SurfaceView` 的 frame 变化、KWin 的 present
目标和输出 buffer 内容；如果没有变化，再检查 Anland backend 的 `presentFrame`
是否真的被调用。

## 排查：Plasma scene 消失，而同 session 的 SHM 窗口可见

**结果：排除“KWin 的 Anland present 路径或 consumer 只能在特定旧 session 工作”。
在同一 PID 19160 的 KWin session、同一 consumer 和同一 display daemon 下，
`weston-simple-shm` 彩色窗口可稳定显示；Plasma desktop/panel 仍不可见。因此剩余
故障属于 Plasma 客户端 buffer/提交，而不是 KWin/Anland 输出链路整体失效。**

2026-11-27 23:20 CST 左右，不重启 KWin 或 daemon，在 `WAYLAND_DISPLAY=wayland-0`
下运行 `/usr/bin/weston-simple-shm`。4 秒后的设备截图
`build/kde-weston-plus-desktop-check.png`（SHA-256
`87e042d8410eededcba11da440519a8b7d98af12f40ddf9d4cdadfc80967a7f8`，位于
ignored `build/`）显示 2800×2000 黑底中央约 150×150 px 的彩色圆环窗口；同一时刻
SurfaceFlinger 的 consumer `SurfaceView(BLAST)` 持续递增 frame（采样 `frame=70907`），
consumer 约 50 FPS。KWin 已导入的 10 个 output DMA-BUF 在此时也均可抽样到
`nonblack=64`、`rgb_max=255,255,255`，证明 SHM 窗口经过 scene 后确实写入了 Anland
producer buffer。

这是与“KWin 无法上屏”相反的对照：Anland output、KWin damage、DMA-BUF 内容和 Android
present 都可在同一会话工作。因此不能继续从 consumer 断连、daemon 或通用 output 路径
解释 Plasma 黑屏。下一步只针对 `plasmashell` 的 Wayland surface 生命周期与 buffer
提交，特别是日志中只出现一次的 `eglSwapBuffers failed with 0x300d, surface: 0x0`
是否导致 QSG render thread 不再产生有效 frame。

## 2026-11-28 audit addendum: Plasma SHM format and continuing commits

The archived Wayland protocol trace now has a focused record in
`evidence/opd2407-plasma-surface-trace-20261128/`.
It confirms that Plasma's desktop layer and dock/panel layer created, attached,
and committed full-screen/56-pixel SHM buffers immediately before the latest
kbase panic window. The protocol's `wl_shm` format field is `0`, which the
Wayland enum defines as **ARGB8888**; it is not XRGB8888. The local KWin 6.3.6
SHM handler advertises and maps ARGB8888, so rejection solely for an unsupported
SHM format is ruled out. This does not establish the SHM pixels' RGB values or
prove KWin sampled them correctly. The existing display conclusion remains:
Plasma submits surfaces, while its content still does not appear in the
Anland-composited screen.

The latest desktop-surface buffer update in that trace is at 20:15:56 UTC; the
panel continues its once-per-minute commits through 20:36:01 UTC, about 82
seconds before the 20:37:24 UTC panic. This correlation is consistent with an
active KWin/Plasma session, but it is not proof that the last panel commit (or
any single caller operation) caused the CSF bus fault. The protocol trace also
contains no EGL API results; use only a separate EGL trace artifact for such a
claim.

## KCPU timeout-dump mitigation prepared (not device-deployed)

The latest pstore also includes fatal `CS_BUS_FAULT` reports for all three
KWin CSF groups before the `FENCE_SIGNAL` timeout. Separately, the local
MaliSX2 R44p1 source documents a fixed-size kbase timeout-dump overflow for a
three-object KCPU CQS wait. PanVK's current export path can pass up to three
CQS objects in one wait command. I added
[`0003-split-kbase-cqs-waits.patch`](../patches/panvk/0003-split-kbase-cqs-waits.patch)
to preserve ordered all-of wait semantics while enqueueing one CQS object per
KCPU command. The patch is applied by `scripts/build-panvk.sh` after the
existing sync-file waiter fix.

Validation is source-only: `git apply --check` passed against the already
profile-patched pinned Mesa tree, and the targeted `kbase_kmod.c` object plus
`libpankmod_lib.a` compiled/linked successfully with Ninja. No artifact was
installed into Droidspaces and no GPU workload was run. This is a mitigation
for the documented timeout-dump hazard, not a fix for the preceding
`CS_BUS_FAULT`, and not yet runtime-validated on this device. Splitting up to
three CQS objects adds up to two KCPU enqueue ioctls on that export path; the
latency impact still needs measurement after a non-panicking runtime can be
established.

## 2026-11-28 host-PID display and client trace

The dedicated KDE rootfs was first launched through ordinary
`droidspaces run`. PanVK then reported `KBASE_IOCTL_SET_FLAGS: Cannot allocate
memory`; the kernel paired it with `Failed to get pid pointer` and
`Common context initialization failed error = -3`. This is the known nested
PID-namespace failure, not a display-surface failure. That run is archived in
`opd2407-kde-nested-pidns-20261128`.

With the same running rootfs and UID/GPU group, the existing host-PID executor
successfully created KWin's PanVK contexts. In that session a single
`weston-simple-shm` test produced the centered color pattern in the committed
2800x2000 Android screenshot. This independently confirms basic KWin Anland
SHM presentation on the current setup; it does not establish Plasma rendering
or sustained GPU stability. See
`opd2407-hostpid-shm-visible-20261128`.

A one-time `plasmashell --replace` diagnostic then recorded successful
`eglCreateWindowSurface`, `eglMakeCurrent`, and `eglSwapBuffers` results. Its
Wayland trace shows a full-screen 2800x2000 ARGB8888 SHM buffer attached and
committed to a desktop layer surface. These results rule out EGL surface
creation failure, a failed swap return, and rejection solely due to the
observed SHM format. They do not reveal the buffer's pixel contents, whether
KWin sampled it, or whether Android displayed it. The foreground consumer
subsequently disconnected, so screenshots taken after that disconnect are
not evidence of KWin output.

During this diagnostic window, the read-only kernel stream recorded
`CS_BUS_FAULT` on all three groups of KWin context `30994_17`; a later KCPU
`FENCE_SIGNAL` timed out and entered repeated recovery/force-signal attempts.
The event is temporally associated with the KWin/Plasma diagnostic session,
but the trace does not identify a specific request as the cause. The device
remained online with continuous uptime, and current pstore contains only the
previous 04:37 panic. No further display, consumer, screenshot, or GPU test is
planned until the fault record is reviewed. See
`opd2407-kbase-live-fault-20261128`.
