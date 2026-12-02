# misaka5202 的 Debian 13 KDE MediaTek RootFS 核对

2026 年 11 月 27 日，`d0df5379444ac528bf192aa7c92ba279d33daee5` 的 Debian 13 KDE MediaTek 中文、英文构建均在 `ubuntu-24.04-arm` 成功。两份发布归档已下载并核对 SHA-256。下文使用该次构建的实际归档、日志和固定源码。2026 年 11 月 29 日 23:34 UTC 启动的后续构建在 11 月 30 日 00:43 UTC 以失败结束。 [成功运行](https://github.com/misaka5202/Droidspaces-anland6-rootfs/actions/runs/45969037727) · [中文构建](https://github.com/misaka5202/Droidspaces-anland6-rootfs/actions/runs/45969037727/job/140404724615) · [英文构建](https://github.com/misaka5202/Droidspaces-anland6-rootfs/actions/runs/45969037727/job/140404745814) · [后续运行](https://github.com/misaka5202/Droidspaces-anland6-rootfs/actions/runs/46324008349)

本文保存早期 MMGA 归档的逐项核对。交付版 `46350853643` 的软件包、会话与导入预设见三方对比。[三方对比和交付版预设](debian13-kde-rootfs-comparison.md)

| 归档 | 字节数 | SHA-256 |
| --- | ---: | --- |
| [MediaTek KDE zh](https://github.com/misaka5202/Droidspaces-anland6-rootfs/releases/download/droidspaces-rootfs-all-wayland/Debian-13-kde-Wayland-mediatek-Droidspaces-rootfs-aarch64-v20261127-085221-zh.tar.xz) | 942,048,808 | `f0782f1c938eede775a12b19128fa4b7496d4ef03373c36d20b4df9da81482cf` |
| [MediaTek KDE en](https://github.com/misaka5202/Droidspaces-anland6-rootfs/releases/download/droidspaces-rootfs-all-wayland/Debian-13-kde-Wayland-mediatek-Droidspaces-rootfs-aarch64-v20261127-085221-en.tar.xz) | 833,139,472 | `d828f808855905883ad0ace21609ac8c14779dcfda3a38e2604c7c03c136744b` |
| MMGA panel 46344628941 | 1,038,082,412 | `71e7801e839bc7f068fc6b8857bca1cffe2db6f556ede463fa170662a5532950` |

## 构建及会话

- 社区 matrix 同时选择 `Debian-13`、`kde`、`anland-wayland` 和自动启动。中文分支开启 `enable_zh_tz`、`enable_srf`，英文分支关闭。复用工作流将参数传入 `build_rootfs-native.sh` 和 `Debian-13.Dockerfile`。 [发布工作流](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/.github/workflows/build-rootfs-all-wayland-gpu.yml#L125-L213) · [核心工作流](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/.github/workflows/build-rootfs-core.yml#L393-L453) · [原生构建脚本](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/build_rootfs-native.sh)
- 两份社区归档均为 Plasma Desktop `4:6.3.6-1`、KWin Wayland `4:6.3.6-1+deb13u1`。其 `kwin_wayland` 和 `libkwin.so.6.3.6` 均无 MMGA 归档所含的 `ANLAND_SOCKET` 字符串。归档中 `/etc/droidspaces-anland-major` 为 `6`，`desktop-session.service` 因此启动 `~/.local/bin/anland-session`。KDE profile 提供应用包，默认让 Android `waylandbridge` 和 `com.anlandnext` 承担逐窗口显示，`com.anland.shell` 负责启动。MMGA 以相同 Debian 软件包版本构建了 Anland 5 分支的 KWin 后端，由 `startplasma-wayland` 启动完整桌面，连接 Droidspaces 的 `/run/display.sock`，消费端为 `com.anland.consumer/.SecondaryActivity`。 [社区会话入口](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/start-desktop-session.sh#L4-L29) · [Anland 6 组件](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/docs/en/desktop-and-anland.md#anland-wayland-host-setup) · [MMGA 会话入口](../scripts/start-anland-plasma.sh) · [MMGA 5.24 APK](anland-droidspaces-panel-apk-20261130.md)
- 中文 job 日志记录 `ANLAND6_VERSION=latest` 和下载 `latest/download/anlandx.tar.gz`。两份归档内 `anland-session` 的 SHA-256 都是 `c873ec74038c0e1f2fd72c8dca5eaa873d6b5bc0e0f923a5bbd2b8628438e8c9`。下载并校验 Anland fork `v6.2.14` 的 `anlandx.tar.gz`，应用 builder 对 `WL_LINK` 的单行调整后，脚本与社区归档逐字节相同。该 release 的 tag 指向源码提交 `eed9088307b4a8ea7011791c4714791f8ecdcd66`。比较证明这一脚本的内容与该版本一致，构建输入 URL 仍为滚动地址。 [安装脚本](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/tui/install-anland6.sh#L220-L238) · [Anland fork v6.2.14](https://github.com/misaka5202/anland/releases/tag/v6.2.14)
- 同一 fork Release 的 `anland-wayland.apk` SHA-256 为 `7caa78e845ab8e69493726d57ea8c64e5d269b5f9d7fb64dffe5a18c5bdd5ff4`，`aapt` 读到 `com.anlandnext`、versionName `0.1`、versionCode `1`。这三个字段识别 Android 显示端，`v6.2.14` 是 fork Release 标签。另一个 Android 应用 `anland-shell.apk` 来自独立仓库，本次核对的配套 fork Release 为 `v1.1.4`。 [显示端 APK](https://github.com/misaka5202/anland/releases/download/v6.2.14/anland-wayland.apk) · [Anland Shell v1.1.4](https://github.com/misaka5202/anland-shell/releases/tag/v1.1.4)
- 中文 job 在 APT 步骤后报告 libhybris 的 C 编译器无法生成可执行文件，随后安装预编译 glibc PanVK v26.3.1。两份归档的 `/etc/environment` 均设置 `MESA_LOADER_DRIVER_OVERRIDE=swrast`、`LIBGL_ALWAYS_SOFTWARE=1`、`GALLIUM_DRIVER=llvmpipe`，中文归档还包含 `/etc/vulkan/icd.d/panvk_g.json` 和 `/opt/panvk/libvulkan_panfrost_g.so`。这里证明默认 GL 配置和 Vulkan 驱动的包内容。MMGA 在 OPD2407 上记录了 KWin、Zink GLES 和 PanVK Vulkan 同时使用 Mali。 [MediaTek 构建分支](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/Debian-13.Dockerfile#L283-L315) · [软件 GL 回退](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/tui/configure-gpu.sh#L205-L219) · OPD2407 渲染证据

## 桌面应用与中文

| 项目 | 社区 MediaTek RootFS | MMGA 已发布 panel |
| --- | --- | --- |
| 日常应用 | Dolphin、Konsole、System Settings，另有 Ark、Kate、Filelight、KFind、KInfoCenter、Plasma System Monitor 和 FFmpeg 缩略图插件。原生 ARM64 Google Chrome 为 `158.0.8127.88-1`。 | Dolphin、Konsole、System Settings、Chromium `156.0.8078.114`、Firefox ESR `153.8.0`、FFmpeg 和 mpv。 |
| 语言及字体 | 中文归档生成 `zh_CN.UTF-8` 和 `en_US.UTF-8`，默认 `zh_CN.UTF-8`，时区 `Asia/Shanghai`。英文归档生成并默认 `en_US.UTF-8`，时区 UTC。两者都有 Noto CJK、Noto Color Emoji 和桌面翻译文件。 | 有 Plasma、KWin、System Settings 等中文翻译和 Firefox 中文语言包，归档仅含 glibc 自带的 `C.UTF-8`，未见 `/etc/locale.conf`、Noto CJK 或 Noto Color Emoji，时区 UTC。 |
| 输入法 | 中文归档有 Fcitx5 `5.1.12-2`、中文扩展 `5.1.8-1`、拼音、Qt5/Qt6 和 GTK3/GTK4 frontend。配置包含 XDG autostart 及输入法环境变量。英文归档未装 Fcitx5。 | 归档未装 Fcitx5。Anland 5.24 的 Android 键盘和 Linux 内置拼音属于不同测试路径，现有面板验收未记录端到端中文输入。 |

社区 Anland 6 fork 有 `zwp_input_method_v2` 实现。仅凭 RootFS 内的 Fcitx5 配置和上游协议代码，无法确认这份归档的默认 `anland-session` 会启动 Fcitx5 或在 OPD2407 上完成拼音上屏。 [社区 KDE 包清单](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/desktops/kde.sh#L34-L42) · [Chrome 安装](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/configure-chrome.sh#L26-L35) · [Debian locale 与 Fcitx5](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/Debian-13.Dockerfile#L140-L202) · [Fcitx5 autostart](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/Debian-13.Dockerfile#L256-L280) · [Anland 6 输入法协议](https://github.com/misaka5202/anland/blob/eed9088307b4a8ea7011791c4714791f8ecdcd66/services/waylandbridge/awl_im.c#L247-L324) · [MMGA 软件包清单](../evidence/opd2407-droidspaces-import-20261130/packaging/installed-packages.tsv)

社区 Chrome 桌面入口经 `/usr/local/bin/google-chrome` 启动，固定 `--disable-gpu --no-sandbox`。MMGA 的验收保留了 Chromium 沙箱，VA-API 硬解有单独的实机结果。 [社区 Chrome 包装脚本](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/configure-chrome.sh#L123-L169) · MMGA Chromium HTTPS · MMGA 浏览器验收

## 显示设置和帧率

- 社区两份归档都带 KScreen `4:6.3.6-1`、`kcm_kscreen.so` 和 `kscreen-doctor`。默认 Anland 6 会话使用宿主 Wayland 服务；其源码以 Android `wm size` 初始化虚拟输出，发布一个 current/preferred mode，初始化的 `refresh_hz` 为 60。Android 侧 Window Settings 中的 `Fit` 和按 DPI 的 `auto_scale` 控制宿主窗口布局。源码与归档未提供该默认会话中由 KDE 修改物理面板模式的依据。 [社区宿主设置](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/setup-anland6-host.sh#L287-L320) · [Anland 6 虚拟输出](https://github.com/misaka5202/anland/blob/eed9088307b4a8ea7011791c4714791f8ecdcd66/services/waylandbridge/awl_server.c#L38-L52) · [Android 尺寸读取](https://github.com/misaka5202/anland/blob/eed9088307b4a8ea7011791c4714791f8ecdcd66/services/waylandbridge/waylandbridge.cpp#L2376-L2412)
- MMGA 已发布归档带 System Settings 和 `libkscreen-data`，未带 `kscreen`、`kcm_kscreen.so` 或 `kscreen-doctor`。5.24 KWin 后端按 broker 的尺寸和刷新率建立一个虚拟显示模式，初始逻辑缩放为 1.0，接收 Android 侧的尺寸与刷新率事件。APK 的 Resolution 页面有自定义宽高、预设和自动拉伸，沉浸模式还有单独的 OnePlus 刷新率开关。验收日志记录了 `2800x2000 fmt=1`；当前验收未覆盖 KDE 缩放设置应用、Android 分辨率预设切换或物理刷新率切换。 [5.24 KWin 后端](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_backend.cpp#L206-L240) · [单模式和刷新率更新](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/producers/kde/anland_backend/src/backends/anland/anland_output.cpp#L265-L328) · [APK 分辨率预设](https://github.com/SuperTurtleDev/anland/blob/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30/consumers/anland_v5/android_consumer/app/src/main/java/com/anland/consumer/SettingsActivity.java#L1929-L2023) · OPD2407 broker 日志
- 社区 Anland 6 沉浸日志中的 `display ... Hz` 是 Android 当前刷新率，前面的 `ev/s` 统计输入事件。源码中有其他设备和渲染路径的 FPS 注释，未找到该固定 RootFS 在 OPD2407 上的实帧率记录。MMGA 面板并发测试的 19,965 和 30,712 分别是两个 Wayland 客户端约 610 秒内的 buffer commit。另一轮旧版 MMGA 候选在 OPD2407 的 Anland SurfaceView 上由 SurfaceFlinger 观察到 50 Hz、present 间隔中位数 19.97 ms。两轮使用不同的测量端点和归档。 [Anland 6 沉浸遥测](https://github.com/misaka5202/anland/blob/eed9088307b4a8ea7011791c4714791f8ecdcd66/app/libawl/src/main/java/com/anlandnext/awl/immersive/ImmersiveMode.java#L189-L207) · MMGA 面板长跑 · SurfaceFlinger 观测
- 中英文归档均包含 KWin 的 `showfps.json`、QML 和桌面特效设置页。默认 Anland 6 逐窗口会话通过 Android 宿主显示，尚未实测该效果能否在默认会话上屏。[社区会话入口](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/scripts/start-desktop-session.sh#L4-L29)

## 许可证

Goldzxcbug builder 的 `cdd638b15173427cb84055cabcb6466ee8ac4f75` 和 misaka builder 的 `d0df5379444ac528bf192aa7c92ba279d33daee5` 两份仓库根许可证均为 MIT，版权声明为 Goldzxcbug。MIT 要求在复制或实质移植时保留相应声明。Anland fork `v6.2.14` 根许可证为 GPLv3。RootFS 内的系统和应用包随各自许可证分发。 [Goldzxcbug builder](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/cdd638b15173427cb84055cabcb6466ee8ac4f75/LICENSE) · [misaka5202 builder](https://github.com/misaka5202/Droidspaces-anland6-rootfs/blob/d0df5379444ac528bf192aa7c92ba279d33daee5/LICENSE) · [Anland fork](https://github.com/misaka5202/anland/blob/eed9088307b4a8ea7011791c4714791f8ecdcd66/LICENSE)

## 离线复核方法

下列命令下载已有的 Actions 日志、发布归档和固定版本的源码，仅在临时目录检查文件。滚动 Release 可更新附件，校验值锁定本次比较的文件。

```bash
set -euo pipefail
work=$(mktemp -d)
cd "$work"
ref=d0df5379444ac528bf192aa7c92ba279d33daee5
repo=misaka5202/Droidspaces-anland6-rootfs
prefix=Debian-13-kde-Wayland-mediatek-Droidspaces-rootfs-aarch64-v20261127-085221
zh=$prefix-zh.tar.xz
en=$prefix-en.tar.xz
mmga=mmga-opd2407-debian13-kde-arm64-panel.tar.gz

gh api "repos/$repo/tarball/$ref" > builder.tar.gz
tar -xOzf builder.tar.gz --wildcards '*/.github/workflows/build-rootfs-all-wayland-gpu.yml' > workflow.yml
tar -xOzf builder.tar.gz --wildcards '*/.github/workflows/build-rootfs-core.yml' > workflow-core.yml
tar -xOzf builder.tar.gz --wildcards '*/Debian-13.Dockerfile' > Debian-13.Dockerfile
mkdir builder
tar -xzf builder.tar.gz --strip-components=1 -C builder --wildcards '*/build_rootfs-native.sh' '*/scripts/*'
gh api "repos/$repo/actions/jobs/140404724615/logs" > build-zh.log
gh release download droidspaces-rootfs-all-wayland --repo "$repo" --pattern "$zh" --pattern "$en"
gh release download rootfs-panel-46344628941-1 --repo "$v1_asset_repo" --pattern "$mmga"
gh release download v6.2.14 --repo misaka5202/anland --pattern anlandx.tar.gz

sha256sum -c <<EOF
f0782f1c938eede775a12b19128fa4b7496d4ef03373c36d20b4df9da81482cf  $zh
d828f808855905883ad0ace21609ac8c14779dcfda3a38e2604c7c03c136744b  $en
71e7801e839bc7f068fc6b8857bca1cffe2db6f556ede463fa170662a5532950  $mmga
7d66bc7c345af2d7c8ff1feeea12610a286c3df0cbbf1dea8c26567aa73e592d  anlandx.tar.gz
EOF

for archive in "$zh" "$en"; do
    tar -tJf "$archive" > "$archive.members"
    tar -xOJf "$archive" var/lib/dpkg/status > "$archive.status"
    tar -xOJf "$archive" etc/locale.conf etc/environment etc/droidspaces-anland-major
    tar -xOJf "$archive" home/Gold/.local/bin/anland-session > "$archive.session"
done
tar -tzf "$mmga" > mmga.members
tar -xOzf "$mmga" ./var/lib/dpkg/status > mmga.status
tar -xOzf anlandx.tar.gz anlandx/anland-session.sh |
    sed 's|rm -f "\$STATE" "\$ENVF" "\$WL_LINK"|rm -f "$STATE" "$ENVF"|' |
    cmp - "$zh.session"
cmp "$zh.session" "$en.session"
rg 'libhybris 构建失败|预编译 glibc 驱动|回退到 Mesa 软件渲染' build-zh.log
rg -n '^(Package: (kscreen|fcitx5|locales|google-chrome-stable|chromium|firefox-esr)|.*(kcm_kscreen\.so|kscreen-doctor|fcitx5\.desktop|locale-archive)$)' -- *.status *.members
```
