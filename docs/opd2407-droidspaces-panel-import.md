# OPD2407 Debian 13 KDE 面板导入

GitHub Actions `46339656770` 在原生 ARM64 runner 组装并校验了 Debian 13 KDE `panel` 归档。2026 年 11 月 30 日在 OPD2407 上从空容器列表导入，经 Droidspaces 7.2.0 的面板打开 Anland 5.24，进入 Plasma 桌面。本次使用了同一 Release 的 Anland APK 和与当前设备 ABI 匹配的临时 Mali 模块。Actions · Release · 归档验证与设备证据

## 下载和校验

从仓库根目录在 Kubuntu 的 Bash 中执行。需要可访问私有仓库的 GitHub 账号，可用 `gh auth status` 核对登录。当前连接多个 Android 设备时，先设定 `ANDROID_SERIAL`。宿主附件和 rootfs 各自使用 Release 中的 SHA-256 清单。

下面的命令默认下载实机导入的归档。也可以将 `release` 设为 `rootfs-panel-46344628941-1`，使用工作流默认选项构建并自动发布的归档。两个 Release 使用相同的 APK 和 KO，各自的 rootfs 摘要见下表。默认选项 Actions · 自动发布的 Release · 归档比较

```bash
set -euo pipefail
repo=<GitHub repository with the original v1 build inputs>
release=rootfs-panel-46339656770-1
archive=mmga-opd2407-debian13-kde-arm64-panel.tar.gz
apk=anland-5.24-mmga-panel.apk
ko=mmga_mali_pidns.ko
work=$(mktemp -d)

gh release download "$release" --repo "$repo" --dir "$work" \
    --pattern "$archive" --pattern SHA256SUMS \
    --pattern "$apk" --pattern "$ko" --pattern SHA256SUMS.host
(cd "$work" && sha256sum --check --strict SHA256SUMS SHA256SUMS.host)

serial=$(adb get-serialno)
test -n "$serial" && test "$serial" != unknown
android=(adb -s "$serial" shell -T)
test "$("${android[@]}" id -u)" = 0

device_archive=/sdcard/Download/$archive
adb -s "$serial" push "$work/$archive" "$device_archive"
archive_sha=$(awk -v file="$archive" '$2 == file {print $1}' "$work/SHA256SUMS")
device_sha=$("${android[@]}" sha256sum "$device_archive" | awk '{print $1}')
test "$device_sha" = "$archive_sha"
```

| 文件 | SHA-256 |
| --- | --- |
| 实机导入的 rootfs（`46339656770`） | `885860bd77432c52e1c2a2284085a059bba97ee9e9888ebcf37af8ebae012f89` |
| 默认选项自动发布的 rootfs（`46344628941`） | `71e7801e839bc7f068fc6b8857bca1cffe2db6f556ede463fa170662a5532950` |
| `anland-5.24-mmga-panel.apk` | `1b3f92daba4ab7e3c21bef72d666e37ec9937def846798a17c8daded05d5a1fb` |
| `mmga_mali_pidns.ko` | `4cde3494f2d3cab75677ddcf396c1f1f0114f2891b99764940a887aa6b76ebca` |

## 安装 Anland 5.24 面板 APK

面板启动 `com.anland.consumer/.SecondaryActivity`。配套 APK 使用该正式包名和 versionCode `447`，采用 MediaTek DMA-BUF 格式修订。Kubuntu 的 Android SDK Build Tools `apksigner` 应报告签名证书 SHA-256 `8fbe0c65a0ea6d6acb2b5e8ec8b0f76d564f4a4ad017247a0e5ab71acadad4ca`。[APK 来源与证书](anland-droidspaces-panel-apk-20261130.md)

```bash
consumer=com.anland.consumer
"${APKSIGNER:-apksigner}" verify --print-certs "$work/$apk"
"${android[@]}" pm list users
"${android[@]}" pm list packages --user 0 "$consumer"
```

- 全新安装时执行 `adb -s "$serial" install --user 0 "$work/$apk"`。
- 同证书覆盖时执行 `adb -s "$serial" install -r --user 0 "$work/$apk"`。已安装包可通过 `pm path` 找到并用 `adb pull` 保存，再用 `apksigner` 核对证书。
- 上游官方 APK 与 MMGA APK 证书不同。先列出受影响的 Android 用户，停掉旧 App 并保存 `pm path` 报告的所有 APK 和需要保留的用户数据。核对备份可以恢复后，用 `adb -s "$serial" uninstall "$consumer"` 卸载旧包，再按全新安装命令安装。全包卸载会影响使用该包的其他用户，也会删除该包的私有数据。

在 KernelSU 管理器分别为 Droidspaces 和新装的 Anland 授予 root。打开 Anland，将「使用 root 连接（辅助程序）」设为启用。内置 broker 要求 Android consumer 经 root helper 连接。

## 清理旧容器

从空列表复测时，先停止旧容器并核对卸载状态，保存离线副本，再将旧登记目录移到同一文件系统的回退目录。如果仍有旧镜像的 loop 或挂载，先完成清理，需要重启时在临时加载 Mali 模块之前进行。本次把 `kde` 和 `MMGAKDE` 暂移到 `/data/local/Droidspaces/mmga-panel-rollback-46339656770/`，移动前后的设备号和 inode 一致。[容器备份与回退](droidspaces-clean-import-rollback.md)

## 核对 ABI 并临时加载 Mali 模块

OPD2407 的原厂 Mali 驱动在容器 PID namespace 中初始化 context 时会出现 `KBASE_IOCTL_SET_FLAGS: ENOMEM`。配套模块只调整已校验的驱动调用点。执行前核对设备型号、当前内核版本和 BTF、原厂 Mali 模块文件和已加载模块的 build ID note，全部与下列值一致时才可试载。模块须在启动容器前临时启用。[模块 ABI、构建和适用范围](../kernel/opd2407-mali-pidns/README.md)

```bash
"${android[@]}" /system/bin/sh -s <<'ANDROID'
set -eu
test "$(getprop ro.product.model)" = OPD2407
test "$(uname -r)" = 6.1.134-android14-11-o-gd252f36df142-dsext
driver=/sys/module/mali_kbase_mt6897_r44
test "$(cat "$driver/srcversion")" = 3E59E72FC8E9374F3A341D3
sha256sum -c - <<'SUMS'
3a53a0d82c5e032f41195066ff355303d32a8209ddeb9e0a50475e2bb833080e  /sys/kernel/btf/vmlinux
de21419f26644dd96a182881d4c1bcc1a98cc568b19c654526deea6a35fa347f  /vendor/lib/modules/mali_kbase_mt6897_r44.ko
a232cebb8af61c8260106908fdc1776d896ea43a084232468c48e07de397d832  /sys/module/mali_kbase_mt6897_r44/notes/.note.gnu.build-id
SUMS
test ! -d /sys/module/mmga_mali_pidns
ANDROID

boot_id=$("${android[@]}" cat /proc/sys/kernel/random/boot_id)
stage=$("${android[@]}" 'umask 077; mktemp -d /data/local/tmp/mmga-panel.XXXXXXXX')
[[ $stage =~ ^/data/local/tmp/mmga-panel\.[[:alnum:]]{8}$ ]]
adb -s "$serial" push "$work/$ko" "$stage/$ko"
ko_sha=$(awk -v file="$ko" '$2 == file {print $1}' "$work/SHA256SUMS.host")
test "$("${android[@]}" sha256sum "$stage/$ko" | awk '{print $1}')" = "$ko_sha"

"${android[@]}" "insmod '$stage/$ko'"
params=/sys/module/mmga_mali_pidns/parameters
test "$("${android[@]}" cat "$params/active")" = N
test "$("${android[@]}" cat "$params/translated")" = 0
"${android[@]}" dmesg | grep -F 'mmga_mali_pidns: mali_kbase_mt6897_r44 context caller verified (disabled)'
"${android[@]}" 'rmmod mmga_mali_pidns'

"${android[@]}" "insmod '$stage/$ko' activate=1"
test "$("${android[@]}" cat "$params/active")" = Y
```

本次仅通过 `insmod` 启用模块，作用范围为当前 Android 启动周期。重启或系统更新后，在启动容器前重新执行 ABI 校验和临时加载。

## 从 Droidspaces 面板启动

1. 在 Droidspaces 的「Containers」页点添加按钮，从 Android 文件选择器选 `Download/mmga-opd2407-debian13-kde-arm64-panel.tar.gz`。容器名称和主机名填写 `mmgapanel`，归档已预置 KDE。
2. 网络选「Host」，存储选「Sparse image (8GB)」，启用「Disable IPv6」「Android Storage」「Hardware Access」「Anland Display」和「Allow Sandboxing」，特权模式选「Full」。关闭独立的「GPU Access」和「Configure Termux:X11」，保持 Android SELinux `Enforcing`。保持容器的 Android 开机自启动关闭，解锁后按上节加载临时模块再手动启动容器。
3. 在安装概要核对目标目录 `/data/local/Droidspaces/Containers/mmgapanel`，点「Install Container」。安装完成后回到列表启动容器，再从该容器的 Anland 卡片点「Launch」。首次进入时先显示 Plasma 标志，随后可看到壁纸和底部面板。

Droidspaces 把内置 broker 绑定到容器的 `/run/display.sock`。归档启用了 `mmga-droidspaces-desktop.service`，以 `mmga` 在容器 PID namespace 启动 Plasma。KWin 从 `/run/display.sock` 向 broker 连接，Wayland 客户端使用 `/run/mmga-droidspaces-desktop/wayland/wayland-0`。[内置 broker 契约](droidspaces-panel-kde-reference-audit-20261130.md) · [归档内 systemd 单元](../rootfs/opd2407/mmga-droidspaces-desktop.service)

## 配置专用共享目录

在 Android 用户 0 解锁后，按共享目录建目录步骤准备
`/data/media/0/Download/MMGA`，目录使用 `1023:1023`、模式 `2770`。
在 Droidspaces 的 `mmgapanel` 设置中添加读写绑定，源为该目录，容器路径
为 `/mnt/mmga-share`。重新启动容器，再从面板按 Anland → Launch。
Android 侧使用文件管理器的 `Download/MMGA`，Debian 侧使用
`/mnt/mmga-share`。OPD2407 在容器直接读取默认 `/storage/emulated/0`
时复现 `Bad address`，专用绑定已通过双向读写。
[建目录和绑定命令](droidspaces-rootfs-import.md#持久保存专用-android-共享目录) · 重启实测

完成共享绑定后，在 Kubuntu 上运行基础测试。需要验证局域网时，可在
命令末尾追加 `--local-url` 和一个能返回 2xx 的 LAN HTTP(S) 地址。

```bash
scripts/run-opd2407-kde-basics.sh "$serial" "$boot_id" mmgapanel "$work/debian-basics" \
    --profile panel --android-share MMGA
```

## 复测面板会话

在同一 Kubuntu Bash 中执行。把 `container` 改成实际名称。日志、截图与探针输出应记录同一个 Android boot ID。

```bash
container=mmgapanel
cli=/data/local/Droidspaces/bin/droidspaces
test "$("${android[@]}" cat /proc/sys/kernel/random/boot_id)" = "$boot_id"
test "$("${android[@]}" getenforce)" = Enforcing
test "$("${android[@]}" cat "$params/active")" = Y
"${android[@]}" "$cli --name=$container --stdin run -- /bin/sh -s" <<'GUEST'
set -eu
config=/run/droidspaces/container.config
for option in net_mode=host disable_ipv6=0 enable_android_storage=1 enable_hw_access=1 \
    enable_gpu_mode=0 enable_x11=0 enable_anland=1 allow_sandboxing=1 privileged=full; do
    grep -Fx "$option" "$config"
done
test -S /run/display.sock
systemctl is-enabled mmga-droidspaces-desktop.service
systemctl is-active mmga-droidspaces-desktop.service
test -S /run/mmga-droidspaces-desktop/wayland/wayland-0
journalctl -u mmga-droidspaces-desktop.service --no-pager -n 80
GUEST
adb -s "$serial" exec-out screencap -p > "$work/panel.png"

"${android[@]}" "$cli --name=$container --user=mmga --stdin run -- /bin/sh -s" <<'GUEST'
set -eu
id
readlink /proc/self/ns/pid
readlink /proc/self/ns/net
getent ahostsv4 deb.debian.org
curl --fail --silent --show-error --max-time 20 -o /dev/null \
    --write-out 'https=%{http_code} tls=%{ssl_verify_result}\n' \
    https://deb.debian.org/debian/dists/trixie/Release
VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json vulkaninfo --summary
GUEST
"${android[@]}" cat "$params/translated"
test "$("${android[@]}" cat /proc/sys/kernel/random/boot_id)" = "$boot_id"
```

Vulkan 复测应由 PanVK 枚举 `Mali-G615 MC6`。浏览器使用已安装的 Chromium 检查 HTTPS 页面和可见内容，自动探针额外要求 Wayland surface commit 与 Chromium 沙箱合格。

```bash
guest=$("${android[@]}" \
    "$cli --name=$container --user=mmga run -- mktemp -d /var/tmp/mmga-panel-test.XXXXXXXX")
[[ $guest =~ ^/var/tmp/mmga-panel-test\.[[:alnum:]]{8}$ ]]
"${android[@]}" "$cli --name=$container --user=mmga --stdin run -- tee '$guest/browser.py'" \
    < clients/browser/scripts/verify-chromium-wayland-https.py > /dev/null
"${android[@]}" "$cli --name=$container --user=mmga --stdin run -- /bin/sh -s -- '$guest'" <<'GUEST'
set -eu
work=$1
export XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland
export WAYLAND_DISPLAY=wayland-0 XDG_SESSION_TYPE=wayland
python3 "$work/browser.py" https://www.debian.org/ "$work/chromium.json" --profile-parent "$work"
cat "$work/chromium.json"
GUEST
```

Chromium HTTPS 探针使用软件合成。OpenCL GPU 提交使用另行提供的 `mmga-opd2407-acceptance-inputs.tar.zst`。媒体硬解还需要 Android 侧的 `termux-va`，Firefox 硬解测试使用单独的 queue-depth 2 构建。以下命令使用原验收目录，副本在其他位置时请调整 `delivery`。验收输入的摘要与来源 · [媒体矩阵与复测](droidspaces-rootfs-import.md#复测媒体浏览器和-opencl)

```bash
delivery=$PWD/build/opd2407-kde-delivery
test_bundle=mmga-opd2407-acceptance-inputs.tar.zst
manifest=$PWD/evidence/opd2407-droidspaces-import-20261130/SHA256SUMS
(cd "$delivery" && awk -v file="$test_bundle" '$2 == file' "$manifest" | sha256sum --check --strict)
tar --zstd -xf "$delivery/$test_bundle" -C "$work"
inputs=$work/mmga-opd2407-acceptance-inputs
(cd "$inputs" && sha256sum --check --strict SHA256SUMS)

tar -C "$inputs" -cf - opencl/vector-add |
    "${android[@]}" "$cli --name=$container --user=mmga --stdin run -- tar -xf - -C '$guest'"
"${android[@]}" "$cli --name=$container --user=mmga --stdin run -- /bin/sh -s -- '$guest'" <<'GUEST'
set -eu
cd "$1"
test -r /etc/OpenCL/vendors/mmga-clvk.icd
export VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json CL_DEVICE_TYPE=CL_DEVICE_TYPE_GPU
timeout -k 3s 30s "$PWD/opencl/vector-add" vector-add.bin
printf '%s  %s\n' 8b036807d793e14ce8722e017c3c47eee9da5a8a5752d3837498f1fd205b2a24 vector-add.bin |
    sha256sum -c
GUEST
```

通过时 OpenCL 报告 `clvk`、`Mali-G615 MC6`、`65536` 项和 `VECTOR_ADD_RESULT=PASS`。旧媒体矩阵与 CTS 入口默认使用 Android 初始 PID namespace，面板验收通过普通 `droidspaces run` 使用容器 PID namespace。媒体测试保留私有 `/dev` 的 V4L2 隔离，并以 MediaCodec 日志核对实际硬解帧数。面板 CTS 结果 · [浏览器硬解与设备隔离](../clients/browser/README.md)

## 回退

- 退出 Anland 显示并从 Droidspaces 停止 `mmgapanel`。在 Android root shell 执行 `rmmod mmga_mali_pidns`，随后用 `test ! -d /sys/module/mmga_mali_pidns` 核对卸载，再清理当前测试的 KO 暂存文件。Android 重启也会清除这次临时加载。
- 回退 consumer 时先卸载当前证书版本，再安装备份的旧 APK，核对旧证书并按备份方式恢复需要的设置和应用数据。上游 5.24 单体 APK 用 `adb -s "$serial" install --user 0 "$original_apk"` 安装，多 APK 包使用 `adb install-multiple`。最后检查 KernelSU 对旧包的授权。
- 回退容器时保留新容器的必要数据，再按已有离线备份恢复原登记目录及挂载位置。[容器回退步骤](droidspaces-clean-import-rollback.md#清空列表及回退)
