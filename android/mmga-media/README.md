# MMGA v2 Android MediaCodec

此 KernelSU 模块使用 Android NDK MediaCodec 和 Termux:VA 协议。它独立于
PanVK、kbase 适配和 Anland，并通过容器内
`/run/mmga-vaapi/termux-va.sock` 向 `MMGA` 主组提供访问。

```bash
scripts/build-mmga-v2-media.sh VERIFIED_TERMUX_VA mmga-v2 build/v2-media
```

构建使用 已重建的 Termux:VA daemon。
交付 daemon 的源代码由 [锁定的上游代码](../../vaapi/sources.lock)、
[本地补丁](../../vaapi/patches) 和 [构建脚本](../../vaapi/scripts/build-daemon.sh)
组成。Android 侧要求 ARM64、API 29 或更新版本，以及具备 root 的 KernelSU
环境。设备实际编解码器能力由 Android MediaCodec 提供。

## OPD2407 HEVC Main 10 P010

打包入口也接受 OPD2407 实机验证的 P010 daemon，SHA-256 为
`2597c87b955a7ca6b46c23423d6a2a275324246173d52693510f04d6e16b098d`。
它生成 `mmga-android-media-v0.1.0-hevc-p010.zip`。集成版构建可将同一
daemon 作为 `VERIFIED_TERMUX_VA` 参数。两个包默认由同一 socket 提供
8-bit NV12。P010 daemon 使用官方 Android NDK `r29-beta1` 自带的
Clang/LLD 20，已在 Kubuntu 逐字节重建。正常运行使用 daemon 默认日志级别。
[NDK 归档哈希](../../docs/anland-display-daemon-rebuild-20261130.md) ·
OPD2407 私有端到端证据

```sh
MMGA_VA_SHM_ON_CONTROL=1 MMGA_VA_ENCODER_CATALOG=1 \
  MMGA_VA_DECODER_TIMING=1 MMGA_VA_HEVC_P010=1 \
  vaapi/scripts/build-daemon.sh "$termux_va_source" "$output" "$ndk"
```

该模式要求 OPD2407、Android API 36、实测 Android fingerprint
`OnePlus/OPD2407/OP615AL1:16/UKQ1.231108.001/V.56a94d5-33cc06a:user/release-keys`
和匹配的 P010 VA 包。系统更新后若 fingerprint 改变，服务继续提供 NV12。
在 Android root shell 执行以下命令，然后在正常维护窗口重启 Android。
配置放在模块目录之外，KernelSU 更新模块时会保留它。关闭时删除
`/data/adb/mmga-vaapi/hevc-p010` 并重启 Android。

```sh
umask 077
mkdir -p /data/adb/mmga-vaapi
chown 0:0 /data/adb/mmga-vaapi
chmod 0700 /data/adb/mmga-vaapi
printf '1\n' >/data/adb/mmga-vaapi/hevc-p010
chown 0:0 /data/adb/mmga-vaapi/hevc-p010
chmod 0600 /data/adb/mmga-vaapi/hevc-p010
```

解包验收时，对独立 ZIP 使用下列 `path=payload`。集成 ZIP 使用
`path=components/media/payload`，先校验 ZIP 的发布 SHA-256，再确认
载荷和资格标志。8-bit 版 ZIP 没有 `hevc-p010` 标志。

```sh
unzip -t "$zip"
unzip -Z1 "$zip" | grep -x "$path/hevc-p010"
unzip -p "$zip" "$path/termux-va" | sha256sum
```

重启后用 root 运行本页的 `--probe`。集成版入口位于
`/data/adb/modules/mmga_v2/components/media/boot-completed.sh`。
探针显示 `Configured HEVC P010 decoder: c2.mtk.hevc.decoder.` 时，
在容器以 `MMGA` 运行下列命令，确认 `VAProfileHEVCMain10` 只在
应用显式使能后出现。daemon 会在 MediaCodec 能按组件名创建 decoder
时发布能力。使用 128×128、无 SPS conformance window 的 Main 10
夹具执行 FFmpeg 命令可确认硬解和 P010 读回。

```sh
socket=/run/mmga-vaapi/termux-va.sock
mmga-vaapi "$socket" vainfo --display drm --device /dev/mali0
TERMUX_VA_HEVC_P010=1 mmga-vaapi "$socket" vainfo --display drm --device /dev/mali0
TERMUX_VA_HEVC_P010=1 mmga-vaapi "$socket" ffmpeg -hide_banner -nostdin -xerror \
  -vaapi_device /dev/mali0 -hwaccel vaapi -hwaccel_output_format vaapi \
  -c:v hevc -threads 1 -i "$fixture" -map 0:v:0 \
  -vf hwdownload,format=p010le -pix_fmt p010le -fps_mode passthrough \
  -c:v rawvideo -threads:v 1 -f rawvideo "$output"
sha256sum "$output"
```

仓库的 30 帧参考输出 SHA-256 为
`5c179bf502c496869d7da9c99a6f7566295826e80524d412d07b962595476ef8`。
[夹具与支持范围](../../vaapi/10bit-decode.md#hevc-main-10-实验桥接)

在 Kubuntu 上可用一条命令验收已部署的集成版，默认连 `127.0.0.1:5555`，
使用 `--serial` 可指定 USB。它核对实际 daemon 进程环境、已安装 `-8`
驱动、两项 VA-API 枚举、inline 和 control SHM 协商、各 30 帧的像素
哈希与 session end。默认 daemon 日志级别下，terminal EOS 列标记为
`unobserved`。私有端到端测试的诊断日志单独保存了 EOS 证据。

```sh
vaapi/tests/run-hevc-p010-release.sh mmga-v2 "$fixture_dir" "$new_evidence_dir"
```

## Daemon 生命周期

包内 `container.name` 由构建参数写入。启动前会等待 Android 完成开机和该
Droidspaces 容器出现。容器须使用 host 网络，运行于独立 PID 命名空间，
提供 root 所有的 `/run` tmpfs 和 `/etc/mmga/vaapi-bridge-version`（内容为
`2` 和换行）。模块读取容器 `MMGA` 账号的主组 GID，使用该组发布权限为
`0660` 的 socket。在容器退出或替换时停止旧 daemon，再为新容器重建端点。

通过 root ADB 执行以下只读预检和查看日志。

```sh
/system/bin/sh /data/adb/modules/mmga_media/boot-completed.sh --probe
tail -n 40 /data/adb/modules/mmga_media/run/service.log
tail -n 40 /data/adb/modules/mmga_media/run/daemon.log
```

## 验证记录

2026-12-01 在 Linux 用户命名空间和 OPD2407 的 Android mksh 下，用模拟
Unix socket 监听器验证发布、重复启动和退出清理。平板测试以 GID `1050`
发布端点，目录和 socket 的 `uid:gid:mode` 分别为 `0:1050:750` 和
`0:1050:660`。共享脚本在 v1.3.3 与 v2 模块 ZIP 中均与仓库源文件一致。
真实 Termux:VA 载荷通过 OPD2407 宿主预检，`--probe` 拒绝现有 v1 容器。
Ubuntu v2 容器上的 `vainfo` 和端到端硬件编解码待装机验证。
