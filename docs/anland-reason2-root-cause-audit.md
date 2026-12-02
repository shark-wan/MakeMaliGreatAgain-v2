# Anland `frame commit dropped, reason 2` 本地根因审计

日期：2026-11-26。范围仅限本地 pinned 源码、构建源码快照和已经归档的日志；本次未访问设备、未操作服务，也未修改 Anland/KWin 实现。

## 当前结论

KWin 输出的 `reason 2` 在 Anland scene API 中精确对应
`ANLAND_SCENE_DROP_INVALIDATED`，含义是 commit 因 scene/session generation invalidation 被作废；常见于 `drop_session()`/reconnect/teardown，也可能由引用该 layer 的 commit 随 layer 销毁失效。它不是 PanVK、kbase 或 Mali fault code，也不等于 Android consumer 已被证实断连。

现有日志把该事件放在 KWin `consumer disconnected, entering fallback` 之后；daemon 日志也记录了 consumer/producer 连接反复变化。但归档片段没有跨组件统一时间戳、commit ID 或 session generation，且同一个 fallback 文案还会在 KWin 初始化时主动打印。另一方面，KWin scene buffer import 失败也会显式 drop session 并产生同一 reason。因此现有材料**更偏向 Anland session/FD 生命周期异常，但不能定为根因**。

目前没有证据支持针对 MTK/Mali 修改 Anland 协议或 scene 层。不要把 reason 2 当成 GPU 修复目标；先在一次有时间关联的采集中区分 peer HUP、KWin import 失败和 PanVK/kbase 执行失败。

## 固定源码基线

- Anland：tag `5.24`，commit `715e8e08c246d0f1808a39c3d2d27e53d9ea8a30`。该 pin 和 KWin 版本记录于 [`anland-display-validation.md`](anland-display-validation.md#verified-package-cache)。
- KWin：Debian 13 `4:6.3.6-1+deb13u1`。本仓 [`build-anland-debs.sh`](../scripts/build-anland-debs.sh#L115) 固定 `kwin_6.3.6.orig.tar.xz` SHA256 `27f2205f06d58f1d1f480d2a94ae24022c2f95b9c1fdc5a549f8e143713fce12` 和 Debian archive SHA256 `90e678b292f0017a47362cb4876c99516d5e18148bcda728d68f773bfcac8e84`；Debian KWin 源码不 vendored 到本仓，由 `scripts/build-anland-debs.sh --verify-source` 按这两个归档 SHA256 解包并应用 Anland overlay 复现，不引用被忽略的 build tree。
- Anland overlay 的 KWin backend、producer library、daemon 均对应上述固定 commit；源码验证记录见 [`anland-display-validation.md`](anland-display-validation.md#verified-package-cache) 的 `--verify-source` 段。本机参考 clone 当前位于 Anland `5.24-14-gd60a2a5`，不是 pin 本身。本次将 tag `5.24` 中 `anland_scene.h/.c`、`anland_scene_legacy.c`、`anland_de_backend.c`、`display_daemon.c`、`display_producer.c`、KWin `anland_backend.cpp`/`anland_egl_backend.cpp` 与 `--verify-source` 生成的 clean overlay snapshot 逐文件比对 SHA256，均一致；下面行号按固定 commit 的快照。

<a id="startup-and-log-path-audit"></a>
## 启动与日志路径核验

KWin 确实消费 `ANLAND_SOCKET`，不是仅由启动脚本设置而未被读取。仓库 launcher 将其默认设为 `/run/mmga-anland/display.sock`，先用 `-S` 检查，再 export 并传入 D-Bus activation environment（[`start-anland-plasma.sh`](../scripts/start-anland-plasma.sh#L7-L19)、[`start-anland-plasma.sh`](../scripts/start-anland-plasma.sh#L40-L64)）。固定 Anland 5.24 的 Debian13 KWin patch 在 `--anland` 或 `ANLAND_SOCKET` 存在时选择 Anland backend；因此运行时 `kwin_wayland` 命令行没有 `--anland` 不影响选择（[pinned `kwin.patch`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/Debian13_v5/kwin.patch#L85-L106)）。backend 将变量值作为 endpoint 传给 display-daemon transport；Anland device 会先尝试这个显式 endpoint，但连接失败后仍会探测 `/run/display.sock`、`/tmp/anland/display_daemon.sock` 等 well-known socket，并非 fail-closed（[`anland_backend.cpp`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L52-L64)、[`anland_backend.cpp`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L148-L164)、[`anland_device.c`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/anland_device.c#L57-L105)）。

设备既有快照显示 KWin PID 298397 的环境为 `ANLAND_SOCKET=/run/mmga-anland/display.sock`，日志类别为 `kwin_backend_anland`；该 PID 的 fd 1、2 都指向 `/opt/mmga-display-test/run/plasma-startup.log`（`process-environment.txt`、`kwin-live.log`）。这确认变量已传入实际 KWin 且 Anland backend 有运行日志，但完整归档中没有 `connected to daemon at ...` 的成功 endpoint 行，故不能单凭路径配置断言该 PID 最终连到了哪个 daemon socket。consumer 侧不是读取 Android 进程环境中的 `ANLAND_SOCKET`：Anland app 由 Intent override、`socket_path` SharedPreferences 或默认 `/data/local/tmp/display_daemon.sock` 解析路径，Java `Native.configure()` 将路径交给 JNI，native consumer 再 `connect_to_deamon()`；Surface 生命周期通过 `Native.start(Surface, ...)` 进入 `ANativeWindow_fromSurface()` 与 DMA-BUF 收集（[pinned `MainActivity.java`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/MainActivity.java#L463-L495)、[`MainActivity.java`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/MainActivity.java#L743-L809)、[`Native.java`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39d3c2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/Native.java#L33-L49)、[`native_consumer.c`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39d3c2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/jni/native_consumer.c#L1031-L1057)、[`native_consumer.c`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39d3c2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/jni/native_consumer.c#L1525-L1578)）。归档 consumer logcat 实际报告连接 `/data/local/tmp/mmga-display-live-20261125-di/display.sock`；staging preflight 记录该目录 bind 到 KDE 容器 `/run/mmga-anland`，说明两端配置映射到同一宿主目录，但 KWin 的成功连接 endpoint 仍未由日志确认（`after-logcat.log`、[`device-staging-preflight`](anland-device-staging-preflight-20261126.md#droidspaces-runtime-and-existing-socket)）。

consumer 生命周期也提供了真实的 teardown 路径：`surfaceDestroyed()` 和 Activity `onStop()` 都会停止 native pipeline；`nativeStop()` join render thread 后调用 `disconnect()` 并释放 Surface/DMA-BUF（[pinned `MainActivity.java`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/MainActivity.java#L2078-L2090)、[`MainActivity.java`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/MainActivity.java#L2244-L2259)、[`native_consumer.c`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/jni/native_consumer.c#L1609-L1667)）。这是可导致 peer disconnect 的源码路径，但现有日志没有把这类生命周期事件与 reason 2 对时；同一 daemon socket 的新 consumer/producer hello 也会替换旧同角色连接，详见下文 [Anland IPC](#anland-ipc--android-consumer)。

当前 KWin 日志落点是 **`$XDG_RUNTIME_DIR/plasma-startup.log`**，本次进程环境中 `XDG_RUNTIME_DIR=/opt/mmga-display-test/run`，故完整路径为 `/opt/mmga-display-test/run/plasma-startup.log`；fd 1/2 的链接和从该输出文件归档的完整 KWin 快照可交叉核验。这个路径对当前运行实例是正确的，但文件名/重定向不是 `start-anland-plasma.sh` 设定：该脚本只设置 `XDG_RUNTIME_DIR` 并 exec `dbus-run-session`，不创建 `plasma-startup.log` 或执行 `> / 2>&1`。现有快照没有记录哪个外层启动器建立了该重定向；要复现“谁创建日志文件”，还需要该次 Droidspaces/container launch 的完整命令或父级服务的 stdout/stderr 配置。

Android consumer 用 NDK `__android_log_print()`（tag `Anland`）及 Java `android.util.Log` 写入 Android logd（[pinned `native_consumer.c`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/jni/native_consumer.c#L32-L34)、[`MainActivity.java`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/MainActivity.java#L2218-L2247)）；已有 `after-logcat.log` 是通过 logcat 采集的记录。固定源码的 app manifest 没有 `READ_LOGS` 权限，也没有 logcat 导出界面或读取系统日志的 app API；`onFallback()` / `onDisplayError()` 是有限状态回调，不是日志报告接口（[pinned `AndroidManifest.xml`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/AndroidManifest.xml#L1-L18)）。当前可用的 consumer 日志读取路径是具备权限的外部 `adb shell logcat`/root shell，而不是 Anland app 内部 API。本次只审阅归档源码与证据，未访问设备或运行时配置。

以上确认了启动和日志传输链，不改变 reason 2 的归因：日志仍缺少跨 KWin/daemon/consumer 的同一时钟关联、commit ID 与 session generation，根因仍未确定。

## reason 2 的源码路径

1. [`anland_scene.h:155-159`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/anland_scene.h#L155-L159) 定义 drop reason：`1=SUPERSEDED`、`2=INVALIDATED`、`3=BACKEND_ERROR`。KWin overlay [`anland_backend.cpp:467-473`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L467-L473) 对 `ANLAND_SCENE_EVENT_COMMIT_DROPPED` 只打印 `int(events[i].u.dropped.reason)`，因此日志本身没有更细的因果信息。
2. [`anland_scene.c:191-199`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/anland_scene.c#L191-L199) 把 reason 原样放入 scene event；`anland_scene_invalidate()` 在 [`anland_scene.c:470-505`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/anland_scene.c#L470-L505) 对每个仍 in-flight 的 commit 调用 `complete_commit_locked(..., ANLAND_SCENE_DROP_INVALIDATED)` 并推进 generation。故 reason 2 表示一个已被 scene 接受且尚未完成的 commit 随旧 session 退休；不证明 consumer 已实际显示该帧。
3. legacy presentation adapter 的 [`anland_scene_legacy.c:286-318`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/anland_scene_legacy.c#L286-L318) `drop_session()` 调 `anland_scene_invalidate()`。调用来源包括 reconnect/session teardown（`396-436`）、consumer ready/poll 失败（`530-551`）、buffer slot 不一致或 target 发布失败（`583-600`）。scene layer 销毁也会以 INVALIDATED 结束引用它的 commit（[`anland_scene.c:553-580`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/anland_scene.c#L553-L580)）。所以 reason 2 不是“consumer HUP”专属码。
4. KWin 在 [`anland_backend.cpp:775-823`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L775-L823) 进入 fallback、停止渲染、释放已导入 buffer 并 dispatch scene event；[`anland_backend.cpp:842-905`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L842-L905) 的 reconnect 路径会重试 session 和 buffer import。注意初始化代码 [`anland_backend.cpp:270-273`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L270-L273) 在“尚无 consumer fds/dmabufs”时也主动调用 `enterFallback()`，而 `enterFallback()` 无论调用原因都打印 `consumer disconnected, entering fallback`。这条文字不能单独证明发生了 Android consumer 断连。

## 三个故障域

### PanVK / kbase

归档 KWin 日志识别到 PanVK Mali-G615 v11；既有 PanVK host-PID smoke 也记录了 Vulkan、sync-file 和 Zink DMA-BUF 测试通过（[`anland-display-validation.md:55-61`](anland-display-validation.md#hardware-smoke-boundary)）。这些只证明对应 namespace/测试路径的驱动初始化和 smoke，不证明普通 Droidspaces 中 KWin scene import 或 present 成功。

PanVK/kbase 失败不是 reason 2 的 enum 语义。若 KWin 先因 GPU 资源/import 问题显式 drop session，确实可能间接导致 reason 2；只有同一时间出现的 import/EGL/PanVK/kbase 错误才能支持这条因果链。现有 reason 2 片段没有该类错误的正向证据。

### KWin scene / DMA-BUF import

KWin overlay 的 [`anland_egl_backend.cpp:142-245`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_egl_backend.cpp#L142-L245) 检查 consumer buffer 数量、HAL format、几何，再用 format/modifier/fd/stride 导入 EGL texture 并创建 framebuffer；失败会输出明确的 `failed to import dmabuf`、unsupported format 或 framebuffer 错误。buffer import failure 会走 [`anland_backend.cpp:436-443`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L436-L443) 的 `drop_session()`，因此可产生 reason 2。

已有 KWin 片段包含 `Failed to open drm node: ""` 和 `No render nodes have been found, falling back to primary node`（`kwin-critical-context.log:1-10`）。这是 KWin render-device/GL 初始化的独立警讯，不等同于上述 `AnlandEglLayer::importBuffers()` 失败；筛选片段没有记录明确的 DMA-BUF import 错误，但它不是完整日志，不能据此宣称 import 已通过。

### Anland IPC / Android consumer

Anland daemon 将 consumer 提交的 `{buf_ready, fence, data, shm, audio}` 五个 FD 透明转交给 producer（[`display_daemon.c:15-18`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_daemon/display_daemon.c#L15-L18)）。consumer control socket EOF/HUP 会进入 `drop_client()`，清除 consumer role 和尚未转交的 FD（[`display_daemon.c:112-129`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_daemon/display_daemon.c#L112-L129)）；新的 consumer/producer hello 会替换同角色旧连接（[`display_daemon.c:214-252`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_daemon/display_daemon.c#L214-L252)）。这些是通用 Unix socket/FD 生命周期，不含 Mali 特例。

producer 侧 [`display_producer.c:125-138`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/display_producer.c#L125-L138) 的 `enter_fallback()` 释放 consumer resources 并通知 KWin；[`display_producer.c:732-755`](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/libdisplay_producer/display_producer.c#L732-L755) 同时监测 ready eventfd、control socket 和 data socket 的 HUP/ERR。scene adapter 随后通过 `drop_session()` 退休 in-flight commit。这是与 reason 2 相容的一条 IPC 路径，但现有摘录不足以证明它就是本次触发分支。

## 归档日志的证据边界

- `after-kwin-critical.log:19-20` 记录 fallback 警告紧接 `frame commit dropped, reason 2`；这只给出 KWin 日志内部顺序，没有 commit ID、generation 或调用点。
- 完整 KWin 日志 `kwin-live.log:501-502` 和 `kwin-live.log:6418-6419` 两次都记录 `consumer disconnected, entering fallback` 后紧跟 `frame commit dropped, reason 2`；同一日志第 65 行也有初始化 fallback。对全文件检索未发现 `failed to import`、unsupported format/modifier、framebuffer failure 或 dmabuf import error。这比前述筛选片段更强地排除了“完整日志中有明确记录的 KWin buffer-import 错误”，但只是负证据：缺少错误文本不证明 buffer import 成功，更不证明 present/scanout 成功；这两组事件行本身没有 import/present 结果或 commit ID/generation 关联。
- `after-daemon.log:85-102` 有 producer 反复连接/断开，以及 consumer 断开、重连、五个 FD 交付的记录。每条 daemon 事件没有时间戳，不能与 KWin 的 line 501/502 对时。
- `after-consumer.log:1-5` 的采样 `queue_fail=0`、约 45-49 FPS，证明该采样窗口 Android consumer 在排队；它不能排除另一个时间窗口的 transient disconnect，也不能证明 KWin 同步完成 present。
- `opd2407-display-live-20261125/README.md:54-57` 明确说明 renderer/daemon 是截断片段，无法排序截图、KWin renderer 启动与 daemon FD 交付；foreground 证据也只证明传输与队列活动，不证明 Plasma scene 上屏（`opd2407-kde-foreground-20261125/README.md:39-46`）。

## 最小判别实验与修复门槛

下一次获准的设备验证应保持单一 foreground consumer 和既有 daemon/KWin 实例，采集同一时钟基准下的完整 KWin、daemon、Android consumer 日志；在 session 边界记录 consumer PID/Surface 状态、FD 交付、KWin session generation、in-flight commit ID 和 disconnect/HUP。只在状态转换点增加临时诊断，不在逐帧热路径打印。

先用一次静态测试画面跑通现有 consumer：

- 若 consumer/daemon 的 FD 或 data socket 先 HUP，检查 Android `Surface`/Activity reconnect、native consumer teardown 和 daemon FD handoff；修复对应生命周期，不改 PanVK。
- 若 IPC 保持稳定而出现 `failed to import dmabuf`、format/modifier/stride 或 framebuffer warning，单独修 KWin EGL/DMA-BUF import 契约；reason 2 仅作为 session 被退休的后果。
- 若 import 成功而同一 generation 内出现 PanVK/kbase submit、sync-file 或 fence 错误，再在普通 Droidspaces 同一 namespace 复测 PanVK/kbase；host-PID smoke 不能替代该验证。
- 只有在稳定 consumer、有效 FD 和 KWin import 均成立后，证明 Anland 通用协议/生命周期本身违反契约，才提交 Anland 改动；不因 MTK/Mali 平台标签直接加厂商分支。

本次没有提出或合入实现补丁，主线根因仍待上述证据验证。
