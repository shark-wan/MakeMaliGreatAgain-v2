# OPD2407 Debian 13 ARM64 KDE 导入

`kde-full` 采用 Goldzxcbug 固定版 Debian 13 ARM64 KDE 的软件包清单和桌面设置。MMGA 用 Mali-G615 PanVK/Zink、clvk 和 MediaCodec VA-API 替换了 Snapdragon 图形和媒体路径。原版 Anland 5.24 通过 Droidspaces 7.2.0 的内置 broker 显示 Plasma Wayland 桌面。[固定配方](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/tree/cdd638b15173427cb84055cabcb6466ee8ac4f75) · 基础归档构建 · 本轮归档验证

## 下载和导入

1. 从私有 Release 下载同一批次的 `mmga-opd2407-debian13-kde-arm64-kde-full-20261201.tar.gz` 和 `mmga-opd2407-droidspaces-kernelsu-v1.3.3.zip`，按 Release 正文的 SHA-256 校验。Release · [下载与校验命令](opd2407-kernelsu-install.md#下载与校验)
2. 用 KernelSU Manager 安装 ZIP 并重启平板。同步安装原版 Anland 5.24 和 Droidspaces 7.2.0，保持 Anland 的「使用 root 连接（辅助程序）」开启。[Android 组件安装和旧模块迁移](opd2407-kernelsu-install.md#安装-android-组件)
3. 在 Droidspaces 容器页点「新建容器」→「从文件安装」，选校验过的归档，将名称和主机名填为 `mmgakdefull`。核对预填的 Host 网络、`disable_ipv6=0`、Hardware Access、Android Storage、Anland Display、Allow Sandboxing 和 Full。确认 SELinux 为 Enforcing，独立 GPU Access 关闭。存储选择 8 GB 稀疏 ext4 镜像。[IPv6 配置原因](opd2407-kwin-black-screen-recovery.md#v2rayng-无法建立-vpn)
4. 安装并启动容器，在「面板」点击 `mmgakdefull` 卡片上的 Anland。Plasma 面板出现后，可在 Dolphin 打开 `/mnt/mmga-share`，与 Android 的 `Download/MMGA` 双向读写。[共享目录配置](droidspaces-rootfs-import.md#持久保存专用-android-共享目录)

## MediaCodec VA-API

安装上面的 ZIP 并重启后，启动 `mmgakdefull`。模块会自动为该实例提供 `/run/mmga-vaapi/termux-va.sock`，在停止容器时关闭 daemon，并在容器重新启动后为新实例重建 socket。[自定义容器名、暂停与日志](opd2407-kernelsu-install.md#mediacodec-桥接配置)

在 KDE 的 Konsole 查询 VA-API profile 或使用 mpv 播放视频。

```bash
socket=/run/mmga-vaapi/termux-va.sock
mmga-maintenance video "$socket"
mmga-vaapi "$socket" mpv --hwdec=vaapi-copy --vaapi-device=/dev/mali0 /path/to/video.mp4
```

Chromium 和 Firefox ESR 的桌面入口通过原生 Wayland HTTPS 浏览验收。归档内 Chromium 在 Anland 会话默认使用软件渲染，避免 Debian 版 GPU 子进程在 EGL 初始化时反复崩溃。两款发行版浏览器的视频默认使用软件解码。需要 MediaCodec 硬解时，可用上述 FFmpeg 和 mpv 路径。[浏览器实验与沙箱记录](../clients/browser/vaapi-acceptance.md)

## 桌面设置和维护

- 桌面默认使用简体中文，包含中英文 UTF-8 locale、Noto CJK/Emoji 和 Fcitx5 拼音。原生 Qt 和浏览器使用 KWin 的 Wayland 输入法，Xwayland 应用保留 Fcitx 回退。Plasma 内用 KScreen 调整逻辑缩放，Anland 侧选择渲染分辨率。
- 在 OPD2407 `.700` 固件上，将 ColorOS 设为高刷新率，并为 Anland 选择 144 Hz。该固件启用 Pencil 时，Anland 在前台实测上限为 120 Hz。关闭 Pencil 后进入 144 Hz，KScreen 可查看输出尺寸和刷新率。模块在符合高刷条件时临时处理 ColorOS 峰值和 TouchIdle，切回 Android 后恢复。[策略与关闭方式](opd2407-kernelsu-install.md#anland-前台-144-hz-策略)
- SSH/SFTP 默认关闭。首次启用时为此容器生成主机密钥，服务器仅接受密钥认证。USB Manager 提供 USB 枚举和挂载入口。
- KWin 和 Xwayland 使用 MMGA 构建，部分包与 Debian 的版本号相同。做 Debian 发行版更新前先核对 APT 的安装计划，确认 `kwin-wayland`、`kwin-common`、`libkwin6` 和 `xwayland` 的来源。桌面启动依赖归档里的 Anland 后端。[归档校验器](../scripts/verify-rootfs.sh)

## 已知限制

Mali `GPU_SHAREABILITY_FAULT 0x88` 的发起访问尚未定位。v1.3.3 校验缓冲区 fence 并限制异常恢复次数。KWin 黑屏时可运行模块 Action 重启容器，然后从面板重开 Anland。历史故障链 · [恢复步骤与软件隔离](opd2407-kwin-black-screen-recovery.md)

桌面会话隔离了曾触发内核 panic 的 MediaTek V4L2 解码节点 `/dev/video3`。Mali 3D 和模块的 MediaCodec socket 可继续使用。KIO 的 HTTPS 读取和 Document Portal 文件导出已通过，KIO FUSE 挂载仍受 `NoNewPrivs=1` 限制。

KWin 的 FPS 特效可查看合成帧率。画面验收覆盖 SDR。Hangover 安装器和 Gold 按应用统计媒体帧率的工具未打包。实机回归
