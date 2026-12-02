# Debian 13 KDE Wayland：MMGA 与 Goldzxcbug rootfs 对比

Goldzxcbug 的标准 KDE 英文版和中文版都比 MMGA 多一套完整的 KDE 桌面工具。中文版另有简体中文系统环境和预设拼音。MMGA 多的是 OPD2407 的 Mali 驱动与相关实机验证。三份归档的系统设置版本一致，显示设置差异主要来自 Gold 额外打包的 KScreen。

本文保存早期 MMGA 归档的逐项核对。交付版 `46350853643` 已加入导入预设，应用和会话一致。[三方对比和交付版预设](debian13-kde-rootfs-comparison.md) · 归档逐成员核对

## 构建与归档

| rootfs | 比较版本 | GitHub 发布归档 SHA-256 |
| --- | --- | --- |
| MMGA panel | 2026-11-30，OPD2407 实机验收的 `rootfs-panel-46339656770-1`。 | `885860bd77432c52e1c2a2284085a059bba97ee9e9888ebcf37af8ebae012f89` |
| Gold KDE 英文 | 2026-11-30 UTC，`Debian-13-kde-Wayland-Droidspaces-rootfs-aarch64-v20261129-232350-en.tar.xz`。 | `3a0b2aa006e43fa90791a8310c4466b8d696963fbdbf0feb9876081c42b67fdb` |
| Gold KDE 中文 | 同一批构建的 `Debian-13-kde-Wayland-Droidspaces-rootfs-aarch64-v20261129-232350-zh.tar.xz`。 | `68c8f5a58dc53eef66b564e4bd9ad6cd96a90d86a66a134b10a8b5aeaae3f783` |

比对发布归档的文件列表、`var/lib/dpkg/status`、会话和用户配置。Gold builder 源码固定到 `cdd638b15173427cb84055cabcb6466ee8ac4f75`，Actions workflow、Dockerfile 和脚本已一起导出到本机 `build/gold-debian13-kde-compare/gold-builder/`。两个 Gold 归档内的 TUI manifest 均记录 `f1153ee2dd6fb21bdb5bb4abf4994e42d7882714`，对应源码在 `build/gold-debian13-kde-compare/tui/`。动态行为通过源代码判断，Gold 未在 OPD2407 上运行。 MMGA Release · [Gold Release](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/releases/tag/droidspaces-rootfs-all-wayland) · [Gold 英文 job](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/actions/runs/46323088970/job/141535571918) · [Gold 中文 job](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/actions/runs/46323088970/job/141535577267) · [Gold workflow](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/cdd638b15173427cb84055cabcb6466ee8ac4f75/.github/workflows/build-rootfs-all-wayland.yml#L54-L110) · [TUI 源码](https://github.com/Goldzxcbug/droidspaces-package/tree/f1153ee2dd6fb21bdb5bb4abf4994e42d7882714/scripts/tui)

## 桌面功能

| 功能 | MMGA panel | Gold KDE 英文 | Gold KDE 中文 |
| --- | --- | --- | --- |
| 登录后桌面语言 | 归档有 Plasma/KWin 等简体中文翻译和“区域与语言”设置页，还有 Firefox ESR 简中语言包。基础归档只有 `C.utf8`，没有 `locales`、已生成的 `zh_CN.UTF-8` 或简中会话默认值。 | 默认 `en_US.UTF-8`，保留 KDE 简中翻译。 | 预生成 `en_US.UTF-8` 和 `zh_CN.UTF-8`，默认简中，时区为 `Asia/Shanghai`。 |
| 中文字体与 Emoji | 字体包只有 DejaVu Core 和 Mono。 | 自带 Noto CJK、Noto Color Emoji、Liberation、Quicksand 和 DejaVu。 | 与英文版相同。 |
| 中文输入 | 有 KDE 键盘设置页。没有 Fcitx5、IBus 或拼音引擎。 | 未预装 Fcitx5。 | 自带 Fcitx5 配置面板、拼音和中文扩展，提供 Qt 5/6、GTK 2/3/4 前端。用户配置预选拼音，KWin 指向 Fcitx5 虚拟键盘入口，并提供 XWayland 输入集成。 |
| 分辨率、桌面缩放、刷新率 | 有 System Settings `4:6.3.4-2`。缺 KScreen 和 `kcm_kscreen`，因此没有 KDE“显示配置”页。 | 同版 System Settings，加 `kscreen 4:6.3.6-1` 和显示配置页面。桌面逻辑缩放进入 KWin。分辨率和刷新率档位由 Anland 后端提供。 | 与英文版相同。 |
| 桌面应用与插件 | 预装 Dolphin、Konsole 和 Wayland glmark2。 | 同样有 Dolphin、Konsole，另外有 Ark、Kate、KInfoCenter、KFind、Filelight、Plasma System Monitor、Dolphin 插件、Dolphin 网络位置和缩略图支持、图像格式插件、`vkmark` 和 X11 glmark2。 | 与英文版相同。 |
| 声音、权限与桌面集成 | 有 KDE PipeWire 客户端库。包清单缺 PipeWire 运行服务、WirePlumber、音量面板和 KDE Portal。 | 自带 PipeWire/ALSA/PulseAudio 接口、WirePlumber 的 Anland 音频配置、音量面板、KDE Portal、PowerDevil、屏幕锁设置和浏览器桌面集成。 | 与英文版相同。 |
| 系统工具 | 有 `curl`、`ffmpeg`、`mpv` 和 Droidspaces 内的项目启动服务。 | 有 Droidspaces USB Manager、OpenSSH server、压缩工具，以及 Gold TUI 的 GPU 检查、Mesa/VA-API、Anland、Wine 和字体维护入口。发布构建关闭了开发工具套装和 Docker。 | 与英文版相同。 |
| 浏览器 | 预装 Debian Chromium `156.0.8078.114` 和 Firefox ESR `153.8.0esr`。两者 HTTPS 已在 OPD2407 测试。 | 预装 ARM64 Google Chrome `158.0.8127.88` 及容器内启动配置。 | 与英文版相同，另有 Qt/GTK 中文输入前端。 |
| Mesa、OpenCL 和视频 | 预装经 OPD2407 核验的 Mali PanVK/Zink、clvk ICD、Android MediaCodec VA-API 桥接库。桌面以 Droidspaces 容器 PID namespace 启动，经内置 broker 连接 Anland。 | 有 KGSL/Turnip Mesa、`freedreno_icd.aarch64.json`、OpenCL loader 和 `clinfo`，以及 `termuxva_drv_video.so`。会话默认 `GALLIUM_DRIVER=kgsl`、`FD_FORCE_KGSL=1`。归档未发现 Mali PanVK 或 clvk ICD。 | 与英文版相同。 |
| 导入配置和会话 | 归档内有 MMGA 的 systemd 单元，经 Droidspaces broker 启动 Plasma。受测的 rootfs 未带顶层 `container.config`。 | 顶层 `container.config` 预置 Anland on、Termux:X11 off、用户命名空间 on 和 GPU Access on。会话单元以 UID 1000 运行。 | 与英文版相同。 |

Gold 的语言、输入法和显示组件可以独立核对。Chrome、PipeWire 和 TUI 的软件包与脚本存在于归档。视频驱动和音频配置的存在只表明有对应入口，Gold 在 OPD2407 的硬解和声音行为仍缺实测。MMGA 的媒体和 OpenCL 结果对应实测的编解码格式、浏览器构建和 CTS 子集。 [Gold Debian Dockerfile](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/cdd638b15173427cb84055cabcb6466ee8ac4f75/Debian-13.Dockerfile#L44-L169) · [Gold KDE 包清单](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/cdd638b15173427cb84055cabcb6466ee8ac4f75/scripts/desktops/kde.sh#L44-L53) · [Gold Fcitx5 脚本](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/cdd638b15173427cb84055cabcb6466ee8ac4f75/scripts/install-fcitx5.sh) · MMGA 面板实机记录

## 显示设置具体能改什么

- **分辨率**。两套 Anland 5.x 的 KWin 后端从 Android consumer 获取输出宽高。Gold 和 MMGA 的后端都把当前模式作为唯一的模式发布给 KScreen。原版 Anland 5.24 的设置页已有自定义宽高、4K/1440p/1080p/720p/480p，以及按设备屏幕尺寸的 100%、80%、75%、50%、25% 预置。这些比例改变渲染像素数。 [Gold Anland KWin 单模式](https://github.com/SuperTurtleDev/anland/blob/c1f3916fc10f1c13b862e0672b7d2ed5c7d7b80d/producers/kde/anland_backend/src/backends/anland/anland_output.cpp#L265-L284) · [Anland 5.24 分辨率设置](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/SettingsActivity.java#L1929-L2043)
- **桌面逻辑缩放**。Gold 的 KScreen 页面可以提交输出缩放，KWin 6.3.6 的通用输出代码应用 `scale`。它改变 Wayland 的逻辑坐标与桌面元素大小，Anland 的 Android 端渲染像素尺寸由前一项控制。Gold 的实际可用百分比和重开后是否保留，尚未实机核验。 [KWin 6.3.6 输出配置](https://github.com/KDE/kwin/blob/v6.3.6/src/core/output.cpp#L517-L540) · [Gold Anland 坐标换算](https://github.com/SuperTurtleDev/anland/blob/c1f3916fc10f1c13b862e0672b7d2ed5c7d7b80d/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L557-L582)
- **刷新率和 FPS**。原版 Anland 5.24 把 Android 当前 `Display.getRefreshRate()` 上报给 KWin。KWin 随后更新当前输出模式与 RenderLoop。Gold 的 KScreen 可显示当前刷新率，后端没有另列多个刷新率模式。实际渲染/呈现 FPS 由负载与帧时序决定。 [Android consumer 刷新率上报](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/MainActivity.java#L394-L405) · [Gold Anland KWin 刷新率更新](https://github.com/SuperTurtleDev/anland/blob/c1f3916fc10f1c13b862e0672b7d2ed5c7d7b80d/producers/kde/anland_backend/src/backends/anland/anland_output.cpp#L309-L328)
- **FPS 显示入口**。Gold 中英文版和 MMGA 发布包均含 KWin 的 `showfps.json`、QML 与桌面特效设置页。Gold 的两份实包还带 `/usr/local/bin/droidspaces-video.sh`，TUI 在「视频编解码 → 实时监控」计算可读驱动会话的输出帧增量。MMGA 实测的桌面特效在右上角显示 KWin 合成的帧数和绘制时长。[Gold TUI 固定文档](https://github.com/Goldzxcbug/droidspaces-package/blob/f1153ee2dd6fb21bdb5bb4abf4994e42d7882714/scripts/tui/README.md#实时监控) · MMGA FPS 特效实屏

## 复核归档

Release 下载应匹配上表的精确文件名及 SHA-256。Gold 是滚动发布，同一批构建在 Actions 中另有固定的英文 artifact `15334764304` 与中文 artifact `15336115175`。从项目根目录执行以下命令可读取用于比较的 dpkg 状态、Gold 中文配置和归档目录。软件包状态以最后一项 `installed` 为准，包括 Gold 标为 `hold` 的 KWin 和 XWayland。 [Gold 构建 artifacts](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/actions/runs/46323088970#artifacts)

```bash
mkdir -p build/gold-debian13-kde-compare/downloads
cd build/gold-debian13-kde-compare

gh release download droidspaces-rootfs-all-wayland \
    --repo Goldzxcbug/Droidspaces-rootfs-Desktop-builder \
    --pattern 'Debian-13-kde-Wayland-Droidspaces-rootfs-aarch64-v20261129-232350-*.tar.xz' \
    --dir downloads
gh release download rootfs-panel-46339656770-1 \
    --repo "$v1_asset_repo" \
    --pattern 'mmga-opd2407-debian13-kde-arm64-panel.tar.gz' \
    --dir downloads
sha256sum downloads/*.tar.*

for locale in en zh; do
    archive="downloads/Debian-13-kde-Wayland-Droidspaces-rootfs-aarch64-v20261129-232350-${locale}.tar.xz"
    tar -tf "$archive" > "gold-${locale}.members"
    tar -xOf "$archive" var/lib/dpkg/status > "gold-${locale}.dpkg-status"
done

archive="downloads/mmga-opd2407-debian13-kde-arm64-panel.tar.gz"
tar -tf "$archive" > mmga.members
tar -xOf "$archive" ./var/lib/dpkg/status > mmga.dpkg-status

archive="downloads/Debian-13-kde-Wayland-Droidspaces-rootfs-aarch64-v20261129-232350-zh.tar.xz"
tar -xOf "$archive" container.config etc/locale.conf etc/timezone etc/environment \
    home/Gold/.config/kwinrc home/Gold/.config/fcitx5/profile
```
