# OPD2407 KDE 应用的 Qt Wayland EGL 审计

干净导入的 Dolphin、Konsole 和 System Settings 已在 UID 9000、同一 Plasma Wayland 会话内显示。三次记录的 `EGL_NOT_INITIALIZED` (`0x3001`) 和 QtQuick 软件回退来自单独启动的探针。原执行命令使用 `env -i`，设置了 `PATH`、`HOME`、会话 D-Bus、`XDG_RUNTIME_DIR`、`WAYLAND_DISPLAY` 和 `QT_QPA_PLATFORM`，漏传了交付会话的图形环境。原命令见 Codex 会话 `01a227da-7299-7f50-a031-d12fe8fb5992` 的 `final-desktop-apps` 执行记录。三应用日志

从固定 SHA-256 的交付归档提取启动器和 `graphics.env`。启动器与仓库脚本逐字节一致，SHA-256 为 `b084e9dcf41fe86427ca2a427ab14e2c328e562cc78b4b8eb0f75843da6350be`。该脚本加载 `graphics.env`，并把 `MESA_LOADER_DRIVER_OVERRIDE=zink`、`MMGA_EGL_WAYLAND_KOPPER=1`、PanVK ICD、EGL vendor、Mesa/Wayland 库路径和其他变量传播到桌面及 D-Bus 激活环境。归档与启动器使用的两个 GBM 后端目录中都有 `dri_gbm.so`。[启动器](../scripts/start-anland-plasma.sh) · 归档清单

交付包内 `qt6-wayland` 为 `6.8.2-4`，Qt Wayland EGL 插件依赖 `libQt6WaylandEglClientHwIntegration.so.6`。该 ELF 导入 `eglInitialize` 并包含日志中的 `Failed to initialize EGL display` 字符串。交付 `libEGL_mesa.so.0` 包含 `MMGA_EGL_WAYLAND_KOPPER`。补丁在 Zink 被明确启用且 `MMGA_EGL_WAYLAND_KOPPER=1` 时优先用无需 DRM render fd 的 Kopper。三应用日志中的 PanVK 型号和 kbase 队列信息出现在 EGL screen 创建失败之前。复测需要分别观察 Qt EGL 和实际 QtQuick renderer。[Qt 和 EGL 软件包版本](../evidence/opd2407-droidspaces-import-20261130/packaging/installed-packages.tsv) · [Kopper 补丁](../patches/panvk/0005-allow-wayland-kopper-without-a-drm-node.patch)

在同一 Plasma 会话依次运行 System Settings 三次。三轮共用 host-PID 执行入口、UID/GID 9000、补充组 786/1023、D-Bus、Wayland socket 和十秒超时，均设置 `EGL_LOG_LEVEL=debug`、`QSG_INFO=1` 和 `QT_LOGGING_RULES=qt.qpa.wayland.*=true`。第一轮在 `/usr/bin/env -i` 下直接执行 `/usr/bin/timeout -k 2s 10s /usr/bin/systemsettings`。第二轮用以下命令补齐图形变量。

```bash
/bin/bash -ec '
    set -a
    source /etc/mmga/graphics.env
    set +a
    export GALLIUM_DRIVER=zink
    export GBM_BACKENDS_PATH=/opt/mmga/mesa-26.3.0/gbm
    export LD_LIBRARY_PATH=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu:/opt/mmga/wayland-1.26.0/lib
    exec /usr/bin/timeout -k 2s 10s /usr/bin/systemsettings
'
```

第三轮保持第二轮配置，仅将 `MMGA_EGL_WAYLAND_KOPPER` 设为 `0`。第一轮复现 EGL `0x3001` 与 QtQuick 软件回退。第二、三轮均创建 OpenGL 4.6 上下文，Qt RHI renderer 为 `zink Vulkan 1.4(Mali-G615 MC6 (MESA_PANVK))`。第二轮核对了 Android 实屏上的 System Settings 窗口。三轮均到十秒超时后由 supervisor 回收子进程，内核检查未命中 GPU 错误。复测日志与截图
