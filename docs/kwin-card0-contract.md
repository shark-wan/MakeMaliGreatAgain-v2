# KWin 6.3.6 Anland：card0 最小 DRM 辅助设备契约

日期：2026-11-25
设备：OnePlus OPD2407（OP615AL1，Android 16，MT6897，内核
`6.1.134-android14-11-o-gd252f36df142-dsext`）

## 结论

在现有 Anland KWin 6.3.6 后端上，**优先使用显式
`ANLAND_DRM_DEVICE=/dev/dri/card0`**。该变量在 `openRenderDevice()` 中位于
render-node 枚举之前，直接走 `DrmDevice::open()`；不需要修改 KWin，也不需要
创建、伪装或重命名 render node。

这满足最小 RENDER DEVICE substitute：

- EGL 继续使用 `EGL_PLATFORM_SURFACELESS_MESA`，不把 card0 当 scanning/DRM 输出；
- card0 只作为 KWin `DrmDevice` 的 GBM/PRIME/DMA-BUF 能力句柄；
- `DRM_CAP_SYNCOBJ_TIMELINE=0` 时，KWin 不创建
  `wp_linux_drm_syncobj_manager_v1`，走其现有无 timeline 路径；
- 不放宽 Android 或主容器 `/dev/dri/card0` 权限，不做 per-frame copy。

不建议提交自动 primary-node fallback：启动配置已经能显式指定 card0，且自动
fallback 会在该配置存在时被覆盖，不能提供额外生效证据。

## 源码调用链（共享 KWin 6.3.6 build tree）

参考树：
`/root/MakeMaliGreatAgain/build/anland/build.yNIRs3vh/rootfs/build/kwin-6.3.6`

1. `src/backends/anland/anland_backend.cpp:82-88`
   先读 `ANLAND_DRM_DEVICE` 并调用 `AnlandRenderDevice::open()`；成功立即返回。
2. `src/core/drmdevice.cpp:68-99`
   `open()` 以 `O_RDWR` 打开节点，随后 `gbm_create_device()`；构造函数在第 30 行
   探测 `DRM_CAP_SYNCOBJ_TIMELINE`。
3. `src/backends/anland/anland_egl_backend.cpp:556-581`
   KWin 6.3.6 路径创建 surfaceless EGL display，不要求 render node。
4. `src/opengl/egldisplay.cpp:326-348`
   `determineRenderNode()` 仅查询 EGL device 的
   `EGL_DRM_RENDER_NODE_FILE_EXT`/`EGL_DRM_DEVICE_FILE_EXT`；本机探测两者均为空。
5. `src/platformsupport/scenes/opengl/abstract_egl_backend.cpp:103-121`
   render node 为空时尝试由 `DrmDevice::deviceId()` 反查；若仍无节点则不初始化
   `wl-drm`。这是启动时需要观察的下一层，不是 card0 GBM 能力问题。
6. `src/wayland_server.cpp:824-842`
   只有 `supportsSyncObjTimelines()` 为真才注册 timeline 协议；card0 的
   `SYNCOBJ_TIMELINE=0` 因此是安全的显式降级。

## 本机实测（OPD2407）

### 已确认

在 Android 初始 PID namespace、经 runtime host-PID 入口、使用容器的 mount
环境（目标 init PID `27107`）执行复合探针，`/dev/dri/card0` 得到：

```text
DRM driver: mediatek
DRM_CAP_PRIME: result=0 value=3
DRM_CAP_SYNCOBJ_TIMELINE: result=0 value=0
GBM backend: drm
GBM DMA-BUF: size=16384 stride=256 format=875713112 modifier=0
EGL surfaceless: 1.5
EGL EGL_DRM_DEVICE_FILE_EXT: (none)
EGL EGL_DRM_RENDER_NODE_FILE_EXT: (none)
EGL renderer: llvmpipe (LLVM 19.1.7, 128 bits)
```

因此 **card0 可打开、PRIME import/export 为 3、GBM 可分配并导出 DMA-BUF**，
且 EGL surfaceless 初始化成功；render node 缺失是真实的设备拓扑，而非当前
card0 open 失败。默认容器 Mesa 在这一轮选择了 llvmpipe；不能据此宣称 Mali
硬件合成或 KWin 已上屏。

同一设备上的 runtime 基线（提交 `c9c3be7`）已确认 UID 1000 + 组 786 的
PanVK/Zink 路径可用；该基线是 KWin 启动环境的先决条件，不是本卡的
render-node 证明。

### 未确认 / 边界

- 未启动 KWin、未连接 Anland 前台、未声称已有 output、present fence、
  零拷贝合成或端到端延迟通过。
- 未完成 UID/GID 62000 对私有 card0 的实际 open-only 检查。尝试时脚本路径
  不存在，错误为 `execvp: No such file or directory`；这不是权限拒绝证据。
- 私有测试节点位于
  `/proc/27107/root/tmp/mmga-kwin-runtime/card0`，观察到 `660 root:786`、
  inode `48206`；主容器 `/dev/dri/card0` 仍为 `660 1000:1000`、inode `1185`。
- 在 staging Mesa 26.3/PanVK+Zink 的 EGL surfaceless 尝试中观察到
  `eglInitialize` 返回 `0x300C`；原因未定。该结果留给 display-live 在同一
  host-PID/UID 路径继续验证，不把它归因于 card0。

## 复现

探针源码：`tests/kwin-card0-probe.c`
本地二进制（不纳入 Git）：`build/kwin-card0-probe`

```bash
cc -O2 -Wall -Wextra -Werror -o build/kwin-card0-probe \
  tests/kwin-card0-probe.c $(pkg-config --cflags --libs egl gbm libdrm)

adb push /root/mmga-sessions/runtime/build/mmga-hostpid-exec \
  /data/local/tmp/mmga-kwin-hostpid-exec

# 使用容器内实际路径；不要在 Android shell 中用重定向写容器 /tmp。
adb shell /data/local/tmp/mmga-kwin-hostpid-exec \
  --target-pid 27107 -- /dev/dri/card0
```

真实 KWin 启动时应显式设置：

```sh
ANLAND_DRM_DEVICE=/dev/dri/card0 ANLAND_SOCKET=/run/display.sock
```

并以 PanVK/Zink staging 的 `LD_LIBRARY_PATH`、`LIBGL_DRIVERS_PATH`、
`MESA_LOADER_DRIVER_OVERRIDE=zink`、`GALLIUM_DRIVER=zink` 和
`__EGL_VENDOR_LIBRARY_FILENAMES` 启动；这些环境变量的实际加载结果仍需由
display-live 在同一 host-PID 进程中确认。

## 来源

- 共享 KWin 6.3.6 build tree 源码与 Debian `6.3.6-1+deb13u1` 包；
- 共享 runtime 提交 `c9c3be7` 的 host-PID A/B 证据；
- `Droidspaces-Mali` `main` 提交 `4b8f978`：
  - `story/05-plasma-on-the-mali.md` 记录无 render node 时用 card0 给
    Anland KWin 打开 GBM，不做 modesetting；
  - `story/08-a-real-render-node.md` 记录后来 vgem renderD128 用于零拷贝
    Zink，说明 card0 辅助设备与 Zink render-node 需求是两个边界。
