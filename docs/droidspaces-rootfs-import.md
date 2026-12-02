# OPD2407 Debian 13 rootfs 导入

## Droidspaces 图形界面

清理已有容器前先保存完整离线副本，把旧登记目录移出 App 的容器列表。[备份与回退](droidspaces-clean-import-rollback.md)

导入和启动桌面需要交付目录中的 `.tar.gz`、`display-daemon` 和 `anland-5.24-buffer-depth.apk`。若手里已有同构建的 `.tar.zst`，先按打包文档生成固定 SHA-256 的 `.tar.gz`，再放入交付目录。解锁 Android 用户 0，在 Kubuntu 的仓库根目录运行以下命令。ADB shell 需要 UID 0。多台 Android 设备接入时，先将 `ANDROID_SERIAL` 设为 OPD2407 对应的 ADB 序列号。[重新生成导入包](opd2407-rootfs-packaging.md#重新生成导入包)

```bash
set -euo pipefail
delivery=$PWD/build/opd2407-kde-delivery
manifest=$PWD/evidence/opd2407-droidspaces-import-20261130/SHA256SUMS
archive=mmga-opd2407-debian13-kde-arm64.tar.gz
device_archive=/sdcard/Download/$archive
serial=$(adb get-serialno)
test "$serial" != unknown
test "$(adb -s "$serial" shell -T id -u)" = 0
(cd "$delivery" && grep -E '  (mmga-opd2407-debian13-kde-arm64\.tar\.gz|display-daemon|anland-5\.24-buffer-depth\.apk)$' \
    "$manifest" | sha256sum --check --strict)
archive_sha=$(awk -v file="$archive" '$2 == file {print $1}' "$manifest")
adb -s "$serial" push "$delivery/$archive" "$device_archive"
device_sha=$(adb -s "$serial" shell -T sha256sum "$device_archive" | awk '{print $1}')
test "$device_sha" = "$archive_sha"
```

1. 在 KernelSU 为 Droidspaces 授予 root，打开 Droidspaces，选择「新建容器」，用 Android 文件选择器选取 `Download` 下的交付归档。
2. 容器名填写 `MMGAKDE`，网络模式选「NAT（默认）」，存储配置选「稀疏镜像 (8GB)」，使用默认安装位置。启用「禁用 IPV6」「Android 存储」「GPU 访问」「Anland 显示」和「允许沙箱」。预检使用 GPU 访问、`enable_hw_access=0`、`selinux_permissive=0` 和默认特权模式，Android SELinux 的实际状态由 `getenforce` 单独记录。
3. 在「复查配置」确认安装路径为 `/data/local/Droidspaces/Containers/MMGAKDE`，进入「安装概要」并点击「安装容器」。稀疏镜像保存为该目录的 `rootfs.img`，Droidspaces 从同目录的 `container.config` 读取权限和挂载。若改用目录模式，默认 `rootfs_path` 是同目录下的 `rootfs`。[v7.2.0 文件选择器](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/util/FilePickerUtils.kt#L53-L69) · [稀疏镜像解包器](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/util/SparseImageInstaller.kt#L92-L104)
4. 安装完成后，在容器标签页点 `MMGAKDE` 的「启动」。先确认日志报告 Debian 13、GPU、Anland 和允许沙箱，再按下节保存共享绑定。安装与首次启动记录

## 持久保存专用 Android 共享目录

OPD2407 归档内的桌面账号 `mmga` 使用 UID/GID `9000:9000`，补充组包含 GPU 的 `786` 和 Android 媒体文件的 `1023`。桌面使用 `/mnt/mmga-share` 和 Android 文件管理器的 `Download/MMGA` 交换文件。Droidspaces 保留标准 Android 存储开关，专用绑定读取后端目录 `/data/media/0/Download/MMGA`。在 OPD2407 试导入中，直接以桌面 UID 访问 `/storage/emulated/0` 下的同一文件返回 `EFAULT`。[OPD2407 rootfs 构建](../scripts/add-rootfs-desktop-apps.sh)

在解锁 Android 用户 0 后，以 Android root 创建专用目录。已有目录时先核对目录本身的所有者、模式和标签，同目录下已有文件按各自用途检查。

```sh
set -eu
share=/data/media/0/Download/MMGA
test ! -L "$share"
if [ ! -e "$share" ]; then
    mkdir -m 2770 "$share"
    chown 1023:1023 "$share"
    chmod 2770 "$share"
    restorecon "$share"
fi
test -d "$share"
test "$(stat -c '%a %u:%g' "$share")" = '2770 1023:1023'
ls -Zd "$share"
```

使用 App 配置绑定时，在容器列表停止 `MMGAKDE`。打开该容器设置的「高级选项」→「绑定挂载点」→「添加绑定挂载点」。从 root 文件夹选择器进入 `/data/media/0/Download/MMGA`，把「容器内的路径」设为 `/mnt/mmga-share`，保持「只读」关闭并保存。回到容器列表，点 `MMGAKDE` 的「启动」。Android 侧核对登记文件的 `bind_mounts` 含 `/data/media/0/Download/MMGA:/mnt/mmga-share`。这条记录也可能与其他挂载共用一行。

实际 OPD2407 验收先从 App 启动，再从 Android root shell 执行以下命令添加持久绑定。目标 `/mnt/mmga-share` 若已配置，应先从 App 更新旧条目。重启与持久配置记录

```sh
set -eu
cli=/data/local/Droidspaces/bin/droidspaces
config=/data/local/Droidspaces/Containers/MMGAKDE/container.config
test -f "$config"
"$cli" --config="$config" --bind=/data/media/0/Download/MMGA:/mnt/mmga-share restart
sed -n 's/^bind_mounts=//p' "$config" | tr ',' '\n' |
    grep -Fx '/data/media/0/Download/MMGA:/mnt/mmga-share'
```

参考源码 `94f6694` 中，App 启动及重启都将登记文件传给 `--config`，Droidspaces 引导服务也用该文件启动启用了「开机自启动」的容器。若 Android 上启用了该引导服务，需在完整重启后核对 `/mnt/mmga-share` 的实际挂载。启动时若用户 0 的存储尚不可用，后端会跳过该绑定，解锁后重新启动容器即可重新挂载。保留默认的手动启动时，在解锁后从 App 启动。

在 Kubuntu 取得当前 Android boot ID 后运行基础验收。脚本检查账号、系统服务、APT、DNS、HTTPS、GPU 设备，并从 Android 与 Debian 两侧分别写入、读回及删除共享文件。复测局域网时，在最后一行追加 `--local-url` 和局域网内可返回 2xx 的 HTTP(S) 地址。

```bash
boot_id=$(adb -s "$serial" shell -T cat /proc/sys/kernel/random/boot_id)
basics=$(mktemp -d build/mmga-kde-basics.XXXXXXXX)
scripts/run-opd2407-kde-basics.sh "$serial" "$boot_id" MMGAKDE "$basics/check" --android-share MMGA
```

## 启动 Plasma 与浏览器

交付的 Anland 5.24 Mali consumer 显示为「Anland BufferQueue」，包名为 `com.anland.consumer.mmga.depth`。交付 APK 含 DMA-BUF 识别修复，SHA-256 为 `7097e05bbbd548eee583b2c14f94855ed202c82c089ee842f79c8770c20efe6d`，签名证书 SHA-256 为 `8fbe0c65a0ea6d6acb2b5e8ec8b0f76d564f4a4ad017247a0e5ab71acadad4ca`。APK 签名记录

```bash
consumer=com.anland.consumer.mmga.depth
anland_apk=$delivery/anland-5.24-buffer-depth.apk
adb -s "$serial" shell -T pm list packages --user 0 "$consumer"
```

全新安装时运行 `adb -s "$serial" install --user 0 "$anland_apk"`。多用户设备可用 `adb -s "$serial" shell -T pm list users` 列出用户，再用相应编号查询该包。若已有安装，先用 Kubuntu 的 Android SDK Build Tools `apksigner` 比较证书。在其他用户下安装时，将以下 `pm path` 的 `--user 0` 改为对应编号。需要保留旧安装文件时，另存 `pm path` 列出的全部 APK。

```bash
previous=$(mktemp -d build/mmga-anland-installed.XXXXXXXX)
base_apk=$(adb -s "$serial" shell -T pm path --user 0 "$consumer" |
    sed -n 's/^package:\(.*\/base\.apk\)$/\1/p')
[[ $base_apk =~ ^/data/app/[^[:space:]]+/base\.apk$ ]]
adb -s "$serial" pull "$base_apk" "$previous/base.apk"
"${APKSIGNER:-apksigner}" verify --print-certs "$previous/base.apk"
"${APKSIGNER:-apksigner}" verify --print-certs "$anland_apk"
```

- 证书相同时，运行 `adb -s "$serial" install -r --user 0 "$anland_apk"` 保留应用数据。本机保存的历史 BufferQueue 探针与交付 APK 使用同一证书。历史签名记录
- 证书不同时，先检查此包在哪些 Android 用户下安装，并备份这些用户需要的设置与数据。卸载会删除应用私有数据，保存 APK 只保留安装文件。确认所需数据可恢复后，运行 `adb -s "$serial" uninstall "$consumer"`，再对用户 0 全新安装。有必须保留但无法恢复的数据时，保留旧安装，在独立设备上安装交付 APK。

安装后在 KernelSU 管理器的超级用户列表为「Anland BufferQueue」单独打开 root 授权。有首次请求时，打开 Anland 并授予该包权限。在 Anland 设置中启用「使用 root 连接（辅助程序）」。同包覆盖安装后也可在此检查原授权。Droidspaces App 和 Anland consumer 分别需要各自的 root 授权。[Anland 探针授权流程](anland-buffer-depth-ab-20261129.md#opd2407-对照)

在容器运行时，从 Kubuntu 用 AArch64 交叉编译器运行桌面启动器。它要求容器拥有 Anland socket、`/dev/mali0` 和 `/dev/dri/card0`。归档中的 `mmga-opd2407-card0.service` 在容器启动期间从 MediaTek DRM 的 sysfs 记录创建缺失的 `card0`。启动器用私有 broker socket 将 KWin 接到 consumer，并在 Wayland socket 创建、Anland 缓冲区交付后输出 `runtime_dir` 与 `hostpid`。[桌面启动器](../scripts/run-anland-plasma.sh) · Enforcing 实测

```bash
ANDROID_SERIAL="$serial" \
ANLAND_CONSUMER="$consumer/com.anland.consumer.MainActivity" \
MMGA_ANLAND_BUFFER_EXTRA=1 \
MMGA_ANLAND_EXPECTED_BOOT_ID="$boot_id" \
    scripts/run-anland-plasma.sh MMGAKDE "$delivery/display-daemon"
```

保留启动器进程。在 Plasma 中用普通用户从应用菜单打开 Chromium、Dolphin、Konsole 和系统设置。Chromium 首次打开时可能弹出 KDE Wallet 创建向导。仅复测浏览时可以取消向导，待 Chromium 窗口显示后点「Debian.org」书签，再点「Why Debian」进入子页。地址栏左侧的站点信息报告连接安全。实机页面与站点信息

浏览器 MediaCodec 硬解验收使用下一节的独立探针。Firefox 使用探针提供的私有 `/dev` 隔离 V4L2，归档的 Firefox 菜单项直接启动系统 ESR。历史实测中，Firefox 的 MediaTek V4L2 路径曾导致 Android 内核崩溃。复测浏览器时，保持 Anland consumer 前台可见。[浏览器设备隔离记录](../clients/browser/README.md)

## 复测媒体、浏览器和 OpenCL

保留桌面启动器，在第二个 Kubuntu 终端从仓库根目录执行以下命令。使用当前交付提交中的脚本，准备 root ADB、`aarch64-linux-gnu-gcc`、Python 3、`ffprobe`、`jq`、GNU tar、zstd 和 xz。桌面启动器会编译浏览器探针共用的 `mmga-hostpid-exec`，其中包含 `a167983` 对 `umask 077` 下私有 `/dev/dma_heap` 目录权限的修复。复测还需要交付目录中的 `termux-va`、Firefox queue-depth 2 构建及验收输入包。各测试串行运行并保留各自的证据目录。GPU guard 会检查 Android boot ID 和内核故障日志。

```bash
set -euo pipefail
delivery=$PWD/build/opd2407-kde-delivery
manifest=$PWD/evidence/opd2407-droidspaces-import-20261130/SHA256SUMS
serial=$(adb get-serialno)
test "$serial" != unknown
boot_id=$(adb -s "$serial" shell -T cat /proc/sys/kernel/random/boot_id)
container=MMGAKDE
cli=/data/local/Droidspaces/bin/droidspaces
test "$(adb -s "$serial" shell -T id -u)" = 0
(cd "$delivery" && grep -E '  (termux-va|firefox-153\.7\.0-mmga-queue2-linux-aarch64\.tar\.xz|mmga-opd2407-acceptance-inputs\.tar\.zst)$' \
    "$manifest" | sha256sum --check --strict)

retest=$(mktemp -d build/mmga-kde-retest.XXXXXXXX)
tar --zstd -xf "$delivery/mmga-opd2407-acceptance-inputs.tar.zst" -C "$retest"
inputs=$retest/mmga-opd2407-acceptance-inputs
(cd "$inputs" && sha256sum --check --strict SHA256SUMS)
codec=$delivery/termux-va
```

FFmpeg 和 MPV 验收要求容器已启动。脚本在两种 SHM 传递方式下各用 MediaTek 解码 AVC、HEVC、VP9 和 AV1，每个样本 30 帧，并与软件解码逐帧校验。编码测试回读 AVC Main、AVC High 和 HEVC Main 各 30 帧。MPV 用 `vaapi-copy` 播放 AVC 并记录图像输出。媒体结果

```bash
ANDROID_SERIAL="$serial" codec/scripts/run-imported-container-media.sh \
    "$container" "$codec" "$inputs/codec-fixtures"
```

运行 Chromium 两个 AVC 样本前，输入桌面启动器报告的 `runtime_dir` 和 `hostpid` 值。验收要求播放至结尾，页面视频帧总数与 Android daemon 的 `c2.mtk.avc.decoder` 输出均等于样本帧数。60 帧样本要求提交给合成器 60 帧且零掉帧。720p 样本要求提交 299–300 帧，页面最多报告 1 帧掉帧，两轮 720p 实测分别报告 1 帧和 0 帧。720p 实测 renderer 的 `Seccomp=2`，GPU 进程的 `Seccomp=0`，两者均为 `NoNewPrivs=1`。该路径通过 SHM 和 CPU plane copy。720p 播放 · 进程状态

```bash
read -r -p 'runtime_dir（启动器输出的等号右侧） ' runtime_dir
read -r -p 'hostpid（启动器输出的等号右侧） ' hostpid

clients/browser/scripts/run-opd2407-chromium-wayland.sh \
    "$serial" "$boot_id" "$container" "$runtime_dir" "$hostpid" \
    "$codec" "$inputs/chromium/avc-60.mp4" "$retest/chromium-avc-60"
clients/browser/scripts/run-opd2407-chromium-wayland.sh \
    "$serial" "$boot_id" "$container" "$runtime_dir" "$hostpid" \
    "$codec" "$inputs/chromium/avc-720p-300.mp4" "$retest/chromium-avc-300" \
    --expected-frames 300 --max-dropped 1
```

Firefox 公网探针使用 rootfs 内的 Firefox ESR 153.8.0。AVC 探针使用随附的补丁版 Firefox 153.7.0 ESR，由 Kubuntu 的 xz 解压，容器在新目录内接收 tar 流。两个探针都使用私有 `/dev` 隔离 V4L2，AVC 探针同时独占运行期的 `/run/mmga-vaapi`。正式复测使用队列深度 2，要求播放至结尾、RDD seccomp、300 帧 MediaCodec 输出以及 300 帧 RDD VA-API 输出。掉帧单独记录，640×360 片源的干净导入验收轮报告掉帧 28 帧。Firefox HTTPS 结果 · Firefox AVC 结果

```bash
clients/browser/scripts/run-opd2407-firefox-wayland.sh \
    "$serial" "$boot_id" "$container" "$runtime_dir" "$hostpid" \
    /usr/bin/firefox-esr "$retest/firefox-https"

firefox_dir=$(adb -s "$serial" shell -T \
    "$cli --name='$container' run /usr/bin/mktemp -d /opt/mmga/firefox-queue2.XXXXXXXX")
[[ $firefox_dir =~ ^/opt/mmga/firefox-queue2\.[[:alnum:]]{8}$ ]]
xz -dc -- "$delivery/firefox-153.7.0-mmga-queue2-linux-aarch64.tar.xz" |
    adb -s "$serial" shell -T \
        "$cli --name='$container' --stdin run /usr/bin/tar -xf - -C '$firefox_dir'"
adb -s "$serial" shell -T \
    "$cli --name='$container' run /usr/bin/chmod 0755 '$firefox_dir'"
clients/browser/scripts/run-opd2407-firefox-wayland.sh \
    "$serial" "$boot_id" "$container" "$runtime_dir" "$hostpid" \
    "$firefox_dir/firefox/firefox" "$retest/firefox-avc-300" \
    --codec-daemon "$codec" --fixture "$inputs/firefox/avc.mp4" \
    --expected-frames 300 --queue-depth 2
```

独立的 Firefox 显式 EOS 候选与 VA `-7` 也有实机复测。候选使用临时 VA 库目录，可对同一导入实例复测单帧、B 帧、CFR、AVC3 尺寸切换和三次 seek。候选文件、校验和命令

OpenCL 按默认清单验证 clvk、Mali-G615 和 PanVK ICD。验收涵盖 65,536 元素的 vector-add 回读、20 项选定 CTS 用例和六类 image 共 792 个子测试。默认单项超时为 240 秒。脚本把结果、逐项日志和内核检查写入 `build/opencl/smoke-evidence/`。媒体脚本使用 `build/codec/imported-media.*`，浏览器测试使用上面创建的 `$retest`。OpenCL 结果

```bash
ANDROID_SERIAL="$serial" opencl/scripts/run-cts-rootfs.sh --container \
    "$container" "$inputs/opencl/cts" "$inputs/opencl/vector-add"
```

## 复测 Anland 触控呈现

在 `MMGAKDE` 的同一 Plasma 会话中，维持 Android SELinux `Enforcing`，让交付 Anland consumer 保持横屏前台。将 `INPUT_ARTIFACTS` 设为 `perf/display/input/build.sh` 的输出目录，将 `TRACE_PROCESSOR` 设为 Kubuntu 的 Perfetto Trace Processor 可执行文件。构建配置见触控性能文档。脚本临时固定 60 Hz，在全屏 Wayland 客户端注入八次触控，并在退出时恢复刷新率和 TouchIdle。验收轮 8/8 次触控匹配实际呈现，软件注入到 SurfaceFlinger actual present 的 p50/p95 为 59.622/64.486 ms。[探针构建](PERF-SURFACEFLINGER-60HZ.md#合成触控到实际呈现) · 触控原始证据

```bash
scripts/run-opd2407-live-touch.sh \
    "$serial" "$boot_id" "$container" "$runtime_dir" "$hostpid" \
    "$INPUT_ARTIFACTS" "$TRACE_PROCESSOR" "$retest/live-touch"
```

## 复测 GLES 与 Vulkan 并发

在第一个终端停止 `run-anland-plasma.sh`，保持 `MMGAKDE` 容器运行，并用 Android 的 Home 键返回桌面。长跑脚本自行启动和停止独立的 Plasma 会话，临时锁定 60 Hz，结束时恢复显示设置。使用刚才的第二个终端，运行与交付验收相同的并发时长和最小重叠门槛。`client-overlap.txt` 记录两个客户端的 Wayland 持续提交重叠，`result.txt` 记录总结果。实机长跑参数与日志

```bash
scripts/run-opd2407-kde-soak.sh "$serial" "$boot_id" 610 \
    "$delivery/display-daemon" "$retest/soak-610" "$container" --imported \
    --consumer com.anland.consumer.mmga.depth/com.anland.consumer.MainActivity \
    --apk-sha256 7097e05bbbd548eee583b2c14f94855ed202c82c089ee842f79c8770c20efe6d \
    --buffer-extra 1 --display-60hz --minimum-overlap 600
```

## 历史 `va6` 归档的元数据

在 Kubuntu 通过 `qemu-aarch64 -strace` 用 v7.2.0 随包 ARM64 BusyBox 对 PAX 样本运行相同的 `tar -xzpf`。文件、硬链接和符号链接保留，样本的自定义 xattr 和 POSIX access/default ACL 丢失，系统调用记录无 xattr 写入。同归档用 GNU tar 开启 xattr/ACL 支持时保留这些属性。另用 root 用户命名空间对照确认 BusyBox 保留了样本 `6750` 权限和硬链接关系。[ARM64 BusyBox 资产](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/assets/binaries/busybox-aarch64)

归档共 89,259 个成员。89,205 个成员携带 `security.selinux`，Android 侧的标签应按设备策略决定。两个文件携带 `security.capability`，`/var/log/journal` 携带 access/default ACL 各一条。

| 路径 | 归档属性 | 影响 |
| --- | --- | --- |
| `/usr/bin/kwin_wayland` | `cap_sys_nice=ep` | Linux 的调度权限。已实测的 Anland host-PID 进程 `NoNewPrivs=1`、`CapEff=0`，此路径依靠普通用户权限执行。 |
| `/usr/lib/aarch64-linux-gnu/gstreamer1.0/gstreamer-1.0/gst-ptp-helper` | `cap_net_bind_service,cap_net_admin,cap_sys_nice=ep` | GStreamer PTP 时钟助手的网络和调度权限。 |
| `/var/log/journal` | 数值组 `4` 的 access/default `r-x` | journal 目录访问和新成员的 ACL 继承。 |

Anland host-PID 进程身份记录

首次启动后可以在容器内核对关键权限。`/dev/null` 在启动后可能由挂载的 `/dev` 提供，归档中的条目用 `tar` 列表作核对。

```bash
stat -c '%a %u:%g %F %n' /home/mmga /usr/bin/su /usr/bin/sudo /var/log/journal
getcap /usr/bin/kwin_wayland /usr/lib/aarch64-linux-gnu/gstreamer1.0/gstreamer-1.0/gst-ptp-helper
getfacl -n /var/log/journal
```

归档里 `/home/mmga` 为 `0700`、`62000:62000`，`su` 和 `sudo` 为 `4755`、`0:0`，`/var/log/journal` 为 `2755`、`0:999`。`/dev/null` 是 `0666`、`0:0` 的字符设备 `1:3`。

需要恢复这两项 capability 和 journal ACL 时，在刚导入且尚未启动桌面会话的 `va6` 容器里以 root 运行以下命令。`setcap` 和 `setfacl` 分别由 Debian 的 `libcap2-bin` 和 `acl` 提供。首先验证两个实际 ELF 和 journal 的身份，再按原值逐项恢复和读回。

```bash
set -eu
kwin=/usr/bin/kwin_wayland
ptp=/usr/lib/aarch64-linux-gnu/gstreamer1.0/gstreamer-1.0/gst-ptp-helper
journal=/var/log/journal
test -f "$kwin"
test ! -L "$kwin"
test -f "$ptp"
test ! -L "$ptp"
test -d "$journal"
test ! -L "$journal"
test "$(stat -c '%a %u:%g' "$journal")" = '2755 0:999'
printf '%s  %s\n' \
    1696c40dbcf1291c8622e0686b4e7988274b534a37d50a062c53a4aacaa8ffdb "$kwin" \
    44d1d9c11b156de47e6c279e618734910cdda3ca3d89bd463b00afe80a5c58a5 "$ptp" |
    sha256sum -c -

setcap cap_sys_nice=ep "$kwin"
setcap cap_net_bind_service,cap_net_admin,cap_sys_nice=ep "$ptp"
acl=u::rwx,g::r-x,g:4:r-x,m::r-x,o::r-x
setfacl --set "$acl" "$journal"
setfacl -d --set "$acl" "$journal"
getcap "$kwin" "$ptp"
getfacl -n "$journal"
test "$(stat -c '%a %u:%g' "$journal")" = '2755 0:999'
```

## 历史 `va6` 的 CLI ext4 镜像

需要交付一份预生成 ext4 时，从原 `.tar.zst` 构建。Kubuntu 需要 GNU tar、zstd、Python 3、util-linux、e2fsprogs 和可挂载 loop 设备的 root 权限。脚本将临时镜像只读重挂，比较 tar 数据和常规元数据，逐值复核归档中的 PAX xattr，再通过只读 `e2fsck` 后发布输出文件。文件 SHA-256 用于验证传输，重新构建会产生独立的 ext4 UUID 和时间字段。

```bash
va6_archive=build/opd2407-kde-delivery/rebuild-inputs/mmga-kde-va6-debian13-arm64.tar.zst
va6_sha256=82d51166c92ece18c11f565a88c06ab36c7c2534c45feac5ff2c2c5e68195060
sudo scripts/build-rootfs-ext4.sh "$va6_archive" build/mmga-debian13-arm64-va6.ext4 4 "$va6_sha256"
```

本机在 Kubuntu 的 Debian 13 KVM 客机上验证了 `va6` 的 4 GiB 镜像。`tar --compare` 通过，89,259 个归档成员中的 89,209 个 PAX 扩展属性逐值一致，`e2fsck -fn` 五阶段通过。复制到 Kubuntu 后 SHA-256 为 `68a4d507abe8429a49514e133237916b9f4ed6dd232357cab1fa4738b24888e2`，主机复核镜像 SHA-256 和 `e2fsck -fn` 均通过。

在 Android 本地存储准备可写镜像副本后，使用 Droidspaces CLI 的 `--rootfs-img` 指向该文件。第一次启动前核对传输 SHA-256。Droidspaces 可写启动会改变设备端副本的字节。[既有 ext4 镜像真机启动记录](anland-rootfs-image-runtime-probe-20261126.md)
