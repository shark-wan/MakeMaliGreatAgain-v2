# OPD2407 Debian 13 KDE 与 KernelSU 安装

`kde-full` 使用 OPD2407、Droidspaces 7.2.0、原版 Anland 5.24 与 MMGA KernelSU v1.3.3。单个模块 `mmga_opd2407_panel` 提供 Mali PID namespace 修复、Anland 兼容库和高刷策略，以及 MediaCodec VA-API 桥接。模块在开机时验证设备型号、内核 `6.1.134-android14-11-o-gd252f36df142-dsext`、内核 BTF、vendor Mali 模块及运行中的驱动 ABI，再启用 Mali 修复。模块核对原版 APK 和 ARM64 JNI 库的 SHA-256，在 Android PID 1 的 mount namespace 只读绑定修订的 `libanland_consumer.so`。兼容库校验 Android 释放及 KWin 渲染 fence，限制异常缓冲池重建次数，并在 KWin 渲染时预取一张已释放的下一帧缓冲区。原版 APK、签名和应用数据保留，Android 保持 SELinux Enforcing。[KWin 黑屏恢复](opd2407-kwin-black-screen-recovery.md) · [Droidspaces 7.2.0](https://github.com/ravindu644/Droidspaces-OSS/releases/tag/v7.2.0) · [内核模块适用条件](../kernel/opd2407-mali-pidns/README.md) · [KernelSU 模块源码](../android/opd2407-kernelsu/)

## 下载与校验

在平板下载 ZIP、rootfs 和原版 APK。下载项目附件时，用有仓库访问权的 GitHub 账号登录。私有 Release · [原版 Anland 5.24 APK](https://github.com/SuperTurtleDev/anland/releases/download/5.24/Anland-v5.24.apk)

也可以在 Kubuntu 上下载、校验，再拷贝到平板。

```bash
set -euo pipefail
repo=<GitHub repository with the original v1 build inputs>
release=opd2407-kde-full-20261201
archive=mmga-opd2407-debian13-kde-arm64-kde-full-20261201.tar.gz
apk=Anland-v5.24.apk
module=mmga-opd2407-droidspaces-kernelsu-v1.3.3.zip
work=$(mktemp -d)

gh release download "$release" --repo "$repo" --dir "$work" \
    --pattern "$archive" --pattern "$module"
gh release download 5.24 --repo SuperTurtleDev/anland --dir "$work" --pattern "$apk"
printf '%s  %s\n' \
    ac2a40db16a711aa53c965f4fbdcd1d3abf07cf6e733e6bc86ff798c0bcfc679 "$work/$archive" \
    7338072d5f718a2d4bdb680cd1b6ab5d84a975ee127fc8d47b2a36157fec3469 "$work/$module" \
    b28078d39d93e7a24104c7cba2e97b2bfc0936ace622f44bb782f7b1eb525720 "$work/$apk" |
    sha256sum --check --strict
```

选定连接的 OPD2407 后运行以下命令。有多个 ADB 设备时先设置 `ANDROID_SERIAL`。[ZIP 构建脚本](../scripts/build-opd2407-kernelsu.sh)

```bash
serial=$(adb get-serialno)
test -n "$serial" && test "$serial" != unknown
for file in "$archive" "$module" "$apk"; do
    adb -s "$serial" push "$work/$file" "/sdcard/Download/$file"
    local_sha=$(sha256sum "$work/$file" | awk '{ print $1 }')
    device_sha=$(adb -s "$serial" shell -T sha256sum "/sdcard/Download/$file" | awk '{ print $1 }')
    test "$local_sha" = "$device_sha"
done
```

## 安装 Android 组件

1. 在 Android 用户 0 安装 Droidspaces，打开应用并完成后端安装。在 Root 管理器的超级用户列表为 Droidspaces 授权。[Droidspaces 安装手册](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Documentation/Installation-Android.md)
2. 在 KernelSU Manager 的模块页安装 MMGA v1.3.3 ZIP，并重启。已有 `mmga_opd2407_panel` 按同一模块 ID 升级。保留 Droidspaces 自身的模块。OPD2407 `.700` 在 Wi-Fi P2P 未退出时曾触发原厂关机 watchdog。实机正常重启的顺序是停止容器、暂时关闭 Wi-Fi 及 Wi-Fi 扫描、打开飞行模式，确认 P2P 已退出再重启。开机后恢复原无线设置。关机 watchdog 实测 · [容器配置](#mediacodec-桥接配置)
3. 在 Android 用户 0 安装原版 Anland 5.24，或保留已安装的同一原版。其包名为 `com.anland.consumer`，versionCode 为 `446`。如果已装同包名的 MMGA 重签 APK，先备份所需的 APK 和应用数据，再处理签名冲突。[应用备份步骤](opd2407-droidspaces-panel-import.md#安装-anland-524-面板-apk)

从旧的双模块版本升级时，安装过程迁移旧 MediaCodec 容器名，保留已关闭的 MediaCodec 和 Anland 高刷设置。升级后首次重启会自动禁用已识别的 `mmga_opd2407_vaapi`。可在 Manager 移除该已禁用条目，重启后完成清理。

实测 SukiSU NOVA 3.0.0 的 `temporary-root` 接口能为通过校验且尚未授权的 Anland 自动提供本次启动的 root。使用缺少该接口的标准 KernelSU 时，在 Manager 中给 Anland 授权一次。原版 Anland 的 root helper 默认启用。若此前手动关过，在 Anland 重新打开「使用 root 连接（辅助程序）」。可以从具备 root 权限的 ADB shell 检查本次启动日志和模块状态。[Droidspaces 的 Anland 设置](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Documentation/Anland.md#step-2-install-the-anland-app)

```bash
adb -s "$serial" shell -T getenforce
adb -s "$serial" shell -T cat /sys/module/mmga_mali_pidns/parameters/active
adb -s "$serial" shell -T cat /data/adb/modules/mmga_opd2407_panel/run/service.log
```

预期 `getenforce` 输出 `Enforcing`，`active` 为 `Y`。本次 Android boot ID 对应的日志应有 `Mali PID namespace fix active`、`Mounted the Anland 5.24 DMA-BUF library for Android user 0` 和 `Anland ready`。`Anland root is unavailable` 表示需检查 Manager 授权。日志报告 ABI 不匹配时，先核对实际固件和模块适用范围。

## KWin 黑屏恢复

模块 Action 会重启默认容器 `mmgakdefull`，也可启动已停止的容器。它确认 Anland broker 和 Wayland 套接字已建立、KWin 属于当前桌面服务，再尝试 Wayland 往返。若首次连接前 KWin 仍在等待 Anland，Action 会提示从面板打开 Anland，并在 `run/recovery.log` 标记 Wayland 响应待确认。可以在平板的 KernelSU Manager 模块页执行 Action，或用有 root 权限的 ADB shell 调用同一入口。

```bash
adb -s "$serial" shell -T /data/adb/ksud module action mmga_opd2407_panel
```

容器重新上线后，从 Droidspaces 面板打开 Anland。[恢复和软件渲染隔离](opd2407-kwin-black-screen-recovery.md) · 12 月 1 日 Mali 故障记录

## 从 Droidspaces 导入和打开 KDE

按 `kde-full` 指南导入 `Download/mmga-opd2407-debian13-kde-arm64-kde-full-20261201.tar.gz`，容器名和主机名用 `mmgakdefull`。启动容器后，从该容器的面板打开 Anland。面板启动 `com.anland.consumer/.SecondaryActivity`，容器内的 `mmga-droidspaces-desktop.service` 用 `mmga` 账号启动 Plasma Wayland。打开 Firefox ESR 或 Chromium 验证 HTTPS，并在 Konsole 执行 `vulkaninfo --summary` 核对 `Mali-G615 MC6`。[导入、桌面与 MediaCodec 使用](opd2407-kde-full-install.md) · [容器备份与回退](droidspaces-clean-import-rollback.md)

## MediaCodec 桥接配置

模块默认等待 `mmgakdefull`。启动容器后，模块核对 `kde-full` 配方标记、`mmga` 用户和容器独立的 `/run` tmpfs，再为容器的 `mmga` 组开放 `/run/mmga-vaapi/termux-va.sock`。停止容器时模块关闭 daemon，容器重启后模块为新实例重建套接字。[VA-API 查询与 mpv 播放](opd2407-kde-full-install.md#mediacodec-va-api)

若导入时使用其他容器名，以 Android root 将该名称写入 `/data/adb/modules/mmga_opd2407_panel/container.name`，一行，重启后生效。名称可含字母、数字、连字符和下划线，首字符不可为连字符。创建同目录下的 `no-vaapi` 可暂停 MediaCodec 桥接，删除该文件可恢复。运行状态在 `run/media/service.log`，daemon 输出在 `run/media/daemon.log`。daemon 源码重建

## 此前的 `panel` 归档

KernelSU v1.0.1、原版 Anland 5.24 和 `46350853643` 的 `panel` 归档通过了干净导入、上屏、重开、容器重启、触控、局域网 HTTP、双浏览器 HTTPS、PanVK/Zink、20 项选定 clvk CTS，以及手动启动 Android daemon 后的 FFmpeg 和 mpv 测试。浏览器硬解和 610 秒图形长跑另由搭配 MMGA 重签 APK 和 `46339656770` 归档的旧版面板测试覆盖。v1.0.1 ZIP · panel 归档 · 原版 Anland 实机记录 · 旧版面板记录

## 回退

关闭 Anland 显示并停止相关容器，在 KernelSU Manager 禁用或移除 `mmga_opd2407_panel`，然后重启。重启释放 Mali 修复和 Anland 兼容库挂载并停止 MediaCodec 桥接，SukiSU NOVA 会在开机后撤销过期的 `boot` 授权。手动授予的 root 可在 Manager 单独管理。仍需使用旧容器时，按登记目录和数据备份恢复。v1.0.1 回退实测 · [容器回退步骤](droidspaces-clean-import-rollback.md#清空列表及回退)

## Anland 前台 144 Hz 策略

在 ColorOS 显示设置中选择高刷新率，并为 Anland 选 144 Hz。v1.3.3 使用四块 DMA-BUF。模块核对 OPD2407 `.700` 的 ColorOS 服务文件、原版 Anland 5.24 APK 和实际加载的 JNI。用户 0 的 Droidspaces 面板 Anland 窗口在内屏获得焦点、屏幕亮起且未锁定、未启用省电模式且 ColorOS 为该窗口发出 144 Hz 请求时，模块暂停原本开启的系统 TouchIdle。ColorOS 峰值处于原厂高刷档 `120.00001` 时，模块在该窗口活动期间临时升至 `144.00002`，在同一窗口仍符合高刷条件时可重新提高临时回落的峰值。Pencil 启用时仍受 ColorOS 120 Hz 上限约束。本轮实测

切离窗口、熄屏、锁屏、关闭模块或收到 TERM 后，模块恢复其改动。归还临时峰值时，模块只将自身设置的 `144.00002` 恢复至原厂高刷档。同一次开机内若服务异常退出，服务启动时会先处理未释放的状态。Android 重启时由 ColorOS 初始化峰值。保留桌面支持并关闭高刷策略时，以 Android root 创建 `/data/adb/modules/mmga_opd2407_panel/no-anland-144hz`。删除该文件可恢复策略。

OPD2407 实测 v1.0.5 重启后可从面板打开原版 Anland，物理模式为 2800×2000、144 Hz。保持同一 Anland 窗口在前台，将 ColorOS 峰值临时设为原厂 120 Hz 后，模块自动升回 144 Hz。回到 Android 桌面时恢复 120 Hz 峰值和 TouchIdle。测试 opt-out 后，前台窗口保留，TouchIdle 恢复且空闲物理模式回到 50 Hz。原生分辨率下约 60 秒的轻量 SHM 动画实际呈现 137.7 帧/秒，呈现间隔 p95 为 7.22 ms。v1.0.5 实测

## 从固定输入重建 KernelSU v1.3.3 ZIP

在 Kubuntu 准备 OpenJDK 17、Android SDK API 36、Build Tools 36.0.0、NDK r27d、CMake 4.2.3、Ninja 1.13.2、GNU binutils 和 zip/unzip。设置 `ANDROID_SDK_ROOT`、`ANDROID_NDK_HOME` 和包含 `bin/cmake`、`bin/ninja` 的 `ANDROID_CMAKE_HOME`，在仓库根目录继续使用下载步骤中的变量。构建脚本校验 APK、Anland 源码和原始 JNI，打包脚本核对修订 JNI、Mali 模块和 Android daemon 的 SHA-256，最后逐字节比较重建和发布 ZIP。[JNI 构建脚本](../scripts/build-opd2407-anland-jni.sh) · [Mali 模块构建与 ABI](../kernel/opd2407-mali-pidns/README.md) · Termux:VA 重建

```bash
commit=715e8e08c246d0f1808a39c3d2d27e53d9ea8a30
rebuilt="$work/rebuilt-kernelsu"
source="$work/kernelsu-v1.3.3-source"
mkdir -- "$source"
git archive fb92c2798276881968c723b6cf40ed97e57930dc -- \
    scripts/build-opd2407-anland-jni.sh scripts/build-opd2407-kernelsu.sh \
    android/opd2407-kernelsu patches/anland/0001-consumer-select-pixel-dmabuf.patch \
    patches/anland/0004-consumer-reduce-buffer-depth.patch \
    patches/anland/0005-consumer-validate-buffer-fences.patch \
    patches/anland/0006-consumer-overlap-frame-delivery.patch \
    patches/anland/0007-consumer-prefetch-android-slot.patch |
    tar -xf - -C "$source"
curl -fsSL "https://codeload.github.com/SuperTurtleDev/anland/tar.gz/$commit" \
    --output "$work/anland-5.24.tar.gz"
unzip -p "$work/$module" payload/mmga_mali_pidns.ko > "$work/mmga_mali_pidns.ko"
unzip -p "$work/$module" payload/termux-va > "$work/termux-va"
"$source/scripts/build-opd2407-anland-jni.sh" "$work/anland-5.24.tar.gz" "$work/$apk" "$work/jni"
"$source/scripts/build-opd2407-kernelsu.sh" \
    "$work/mmga_mali_pidns.ko" "$work/jni/libanland_consumer.so" "$rebuilt" "$work/termux-va"
(cd "$rebuilt" && sha256sum --check --strict SHA256SUMS.kernelsu)
cmp "$work/$module" "$rebuilt/$module"
```
