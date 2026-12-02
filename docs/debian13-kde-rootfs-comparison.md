# Debian 13 ARM64 KDE rootfs 三方对比

三方比较以实际发布的 Debian 13 ARM64 KDE 归档为准。Goldzxcbug 和 misaka5202 的中英文版都比 MMGA panel 多 Noto CJK 字体、KScreen、音频运行时和一组桌面工具。中文版另带简中 locale 和 Fcitx5。Gold 的 KScreen 补足 KDE 桌面逻辑缩放入口。Anland 5.24 的渲染分辨率在 Android 客户端选择。

| 功能 | MMGA panel | Goldzxcbug KDE | misaka5202 MediaTek KDE |
| --- | --- | --- | --- |
| 默认会话 | Droidspaces 7.2.0 面板启动 Anland 5.24，容器运行完整 Plasma 6.3.6 Wayland 桌面。 | 容器内 systemd 启动完整 Plasma Wayland，打包了 Anland 5.x 后端。 | 默认 Anland 6 会话经 `waylandbridge`、`anlandx`、`com.anlandnext` 和 `com.anland.shell` 做逐窗口显示。KDE profile 提供应用。 |
| 导入预设 | Actions `46350853643` 的归档预填 Host、硬件访问、Anland、沙箱和 Full。 | 归档预填 Anland、独立 GPU Access 和用户命名空间，关闭 Termux:X11。 | 构建脚本按 KDE profile 生成 Anland、GPU 和用户命名空间预设。 |
| 中文界面 | 有 KDE 简中翻译和 Firefox ESR 简中包。默认环境只有 `C.UTF-8`，未生成 `zh_CN.UTF-8`。 | 中文版生成中英 locale 并默认简中和上海时区。英文版默认 `en_US.UTF-8`，保留 KDE 中文翻译。 | 与 Gold 同样按中、英文归档分别预配 locale。 |
| 中文字体和 Emoji | 预装 DejaVu Core 和 Mono。 | 中、英文版都含 Noto CJK、Noto Color Emoji 和其他字体。 | 中、英文版都含 Noto CJK 和 Noto Color Emoji。 |
| 输入法 | Anland 可调出 Android 输入界面，容器未预装 Fcitx5 或拼音。尚无端到端中文输入验收。 | 中文版预装 Fcitx5 拼音、配置工具、Qt/GTK 前端及 KWin 虚拟键盘集成。英文版无 Fcitx5。 | 中文版预装 Fcitx5 拼音及 Qt/GTK 前端，英文版无 Fcitx5。默认 Anland 6 会话的拼音上屏尚未实测。 |
| KDE 显示设置 | 有系统设置，缺 KScreen、显示配置页和 `kscreen-doctor`。 | 有 KScreen 显示配置页和 `kscreen-doctor`，可以向 KWin 提交逻辑缩放。百分比的实际范围与持久性尚未在平板核对。 | 有 KScreen 包和设置页。默认 Anland 6 逐窗口会话的输出设置由 Android 端提供，其 KScreen 会话效果尚未验证。 |
| 渲染分辨率 | Android Anland 5.24 支持自定义宽高、标准预设和设备屏幕比例预设。KWin 读入一个当前模式。 | 同为 Anland 5.x 单模式，KScreen 可显示当前尺寸。更改渲染分辨率从 Android Anland 选择。 | 宿主 Wayland 服务按 Android 屏幕尺寸初始化一个输出。Android Window Settings 的 Fit 和 DPI 自动缩放影响宿主窗口布局。 |
| 刷新率 | Anland 5.24 上报 Android 当前刷新率，有 OnePlus 刷新率保持开关。 | KScreen 可显示收到的刷新率。该后端只有一个当前模式。 | 虚拟输出代码初始值为 60 Hz，Android 沉浸日志另报 Android 刷新率。 |
| FPS 显示 | KWin 自带「显示每秒帧数」。已在实际发布包的 Plasma 会话调出并关闭。项目另有 SurfaceFlinger 呈现测量。 | 中英文包均有 KWin 的同一特效。另有 Gold TUI 视频实时监控，可显示可读驱动会话的编解码输出 FPS。 | 中英文包均带 KWin 的同一特效。默认 Anland 6 逐窗口会话的显示效果尚未验证。 |
| 应用与桌面集成 | Dolphin、Konsole、Firefox ESR、Chromium、FFmpeg、mpv。 | 带下列社区共有组件，另预装 KDE XDG Portal 和 KIO FUSE。 | 带下列社区共有组件，另预装 GCC/G++、make、binutils、`pkg-config` 等开发工具。 |
| Android 窗口和音频 | 完整 Plasma 桌面由 Anland 5.24 显示。归档含 PipeWire 客户端库。 | 完整 Plasma 桌面由 Anland 5.x 显示，归档含 PipeWire 和 WirePlumber 运行时。 | 配套的 Anland 6 将 Linux 顶层窗口映射为 Android Activity，提供最近任务、分屏、逐窗焦点和输入法以及 Xwayland 单窗。归档以 PipeWire ↔ Android 宿主 PulseAudio 隧道传输扬声器和麦克风音频，并带重连脚本。 |
| GPU 和媒体 | OPD2407 上验证了 Mali PanVK/Zink、20 项选定 clvk CTS、MediaCodec VA-API，以及 Chromium HTTPS 和沙箱。 | 默认 KGSL/Turnip，并带 `termuxva` 与 OpenCL loader。Chrome 有进程专用 GBM 适配库，默认选择 `msm`。TUI 可按应用查看可读驱动的编解码会话、尺寸、硬件状态和输出 FPS。 | 中英文归档均带 PanVK。成功 job 的 libhybris 构建失败，默认 GL 环境为 llvmpipe。Chrome 启动脚本固定传入 `--disable-gpu --no-sandbox`。 |

Anland 的屏幕百分比调整传给 Linux 的**像素宽高**。KScreen 的百分比调整的是 Plasma 的**逻辑缩放**。KWin 的 FPS 特效统计合成绘制，Gold TUI 视频监控统计编解码输出。三方尚无同设备、同负载的实际屏幕呈现 FPS 对照。[Gold 详细证据](debian13-kde-gold-rootfs-comparison-20261130.md) · [misaka 详细证据](droidspaces-debian13-kde-misaka-audit.md) · MMGA FPS 特效实屏 · MMGA 验收证据

## 桌面组件和维护入口

- 两家社区的中英文归档均预装 Ark、Kate、KFind、Filelight、KInfoCenter、Plasma 系统监视器、Dolphin 插件、KIO 网络协议、GVfs、图片和视频缩略图、PowerDevil、屏幕锁定设置、Plasma 浏览器集成和 ARM64 Google Chrome。两者也有 PipeWire、PulseAudio 兼容层、WirePlumber 和 Plasma 音量面板，以及 USB Manager、ADB、exFAT/NTFS 工具、OpenSSH/SFTP、Git 和常用网络诊断工具。比对 dpkg 状态时计入 `install ok installed` 和 `hold ok installed`，两家均带 KWin X11 和 Xwayland。 [Gold KDE 配方](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/cdd638b15173427cb84055cabcb6466ee8ac4f75/scripts/desktops/kde.sh#L44-L53) · [misaka KDE 配方](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/desktops/kde.sh#L34-L42)
- 两家 TUI 均提供换源、组件维护、Mesa 版本选择、媒体驱动独立更新和卸载、稀疏 ext4 TRIM，以及 Hangover Wine 和字体安装入口。Gold 另有针对多个桌面后端的安装脚本、按应用输出编解码统计的监控脚本和 JSON 输出。misaka 另有 Steam/FEX 安装入口，以及 PanVK 和 libhybris 构建或配置脚本。三方归档均未预装 Steam/FEX、Wine、Docker、Flatpak、Snap 或 LibreOffice。 [Gold TUI](https://github.com/Goldzxcbug/droidspaces-package/blob/f1153ee2dd6fb21bdb5bb4abf4994e42d7882714/scripts/tui/README.md#L69-L109) · [misaka TUI](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/tui/droidspaces-tui.sh#L1277-L1304)
- Gold 的 KDE Portal 为应用提供标准文件对话框、截图和屏幕共享接口。KIO FUSE 让普通应用按路径打开 Dolphin 的 KIO 网络位置。Portal 屏幕捕获、Chrome 的 Qualcomm 兼容路径以及两家的声音和 USB 功能均缺本轮 OPD2407 实机验收。 [Gold KDE 配方](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/cdd638b15173427cb84055cabcb6466ee8ac4f75/scripts/desktops/kde.sh#L44-L53) · [Gold Chrome GBM 适配](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/cdd638b15173427cb84055cabcb6466ee8ac4f75/scripts/configure-chrome.sh#L493-L559)
- misaka 的默认逐窗口体验来自 Anland 6 宿主服务和配套 APK。固定版本说明记录 MediaTek 使用 EGL 合成路径。双向音频的差异在于隧道和重连服务，Anland 5.24 上游也有音频和麦克风机制。misaka 中文版另外预装 Avahi、ModemManager、wpa_supplicant 和 usb-modeswitch。 [Anland 6 架构及渲染路径](https://github.com/misaka5202/anland/blob/eed9088307b4a8ea7011791c4714791f8ecdcd66/README_CN.md#L32-L98) · [misaka PipeWire 隧道](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/etc/pipewire/pipewire.conf.d/anland-pulse-tunnel.conf) · [Anland 5.24 设置手册](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/doc/UserManual/anland_settings_guide.md#L306-L320)

## 固定工作流

- Gold 使用提交 `cdd638b15173427cb84055cabcb6466ee8ac4f75` 和成功运行 `46323088970`。核对 `build-rootfs-all-wayland.yml`、被调用的 `build-rootfs-core.yml`、Debian 13 Dockerfile 及引用脚本。 [成功运行](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/actions/runs/46323088970) · [固定源码树](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/tree/cdd638b15173427cb84055cabcb6466ee8ac4f75)
- misaka 使用提交 `d0df5379444ac528bf192aa7c92ba279d33daee5` 和成功运行 `45969037727`。核对 `build-rootfs-all-wayland-gpu.yml`、其核心工作流、Debian 13 Dockerfile 及引用脚本。 [成功运行](https://github.com/misaka5202/Droidspaces-anland6-rootfs/actions/runs/45969037727) · [固定源码树](https://github.com/misaka5202/Droidspaces-anland6-rootfs/tree/d0df5379444ac528bf192aa7c92ba279d33daee5)
- MMGA 的发布运行 `46350853643` 使用提交 `41ac3f225c52088c9b0b6a8349a5098b249a93f2`。新增归档导入预设，软件包和会话与此前比较使用的 MMGA 版本一致。 成功运行 · 发布包逐成员核对

可下载以下固定版本的工作流与脚本复查。

```bash
set -euo pipefail
mkdir -p build/debian13-kde-reference-workflows/{gold,misaka}
refs=build/debian13-kde-reference-workflows
gh api repos/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/tarball/cdd638b15173427cb84055cabcb6466ee8ac4f75 |
    tar -xz --strip-components=1 -C "$refs/gold"
gh api repos/misaka5202/Droidspaces-anland6-rootfs/tarball/d0df5379444ac528bf192aa7c92ba279d33daee5 |
    tar -xz --strip-components=1 -C "$refs/misaka"
sha256sum -c <<EOF
afc784f04cb69af303bc30168a3f005e95f1498dbb7a25936f7d48723ae5f2aa  $refs/gold/.github/workflows/build-rootfs-core.yml
e4033890bea403bb5a86664eafac53c409d21d64e2883c18962885c286c26c57  $refs/misaka/.github/workflows/build-rootfs-core.yml
EOF
git diff --no-index "$refs/gold/.github/workflows/build-rootfs-core.yml" \
    "$refs/misaka/.github/workflows/build-rootfs-core.yml"
```
