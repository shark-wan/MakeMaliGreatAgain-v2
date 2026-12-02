# OPD2407 SELinux enforcing 依赖审计

2026 年 11 月 29 日的离线对照找到一个重复的 Droidspaces 自执行权限缺口。
`droidspacesd` 两次访问 `droidspacesd_exec` 的 `file execute` 均留下 AVC，
触控窗口还记录了 `execute_no_trans`、`open` 和 `read`。五个历史窗口
共记录 525 条 AVC，均为 `permissive=1`，且五个窗口都有 audit rate limit。
当前仍缺少真实 enforcing 下的 workload 证据。
逐窗口计数 ·
自执行原始记录

## 现有规则与运行路径

本机 OnePlusPad 项目的 `artifacts/Droidspaces-v7.2.0.apk` 含
`assets/boot-module/sepolicy.rule`。该 APK SHA-256 为
`b1499be2448641ffd6fc7305fd2f60fb5266fef4845c39263714f6e74568d1d2`，规则
SHA-256 为 `4f2b392004f45aca78792f5c0e81adb3db0c5aad579b2151c7eda3bb961c7d84`。
本次从这个工件读取规则。设备历史窗口没有保存完整的已加载策略，待设备
采样时确认部署的规则和 per-domain 状态。

| 路径 | 已有规则或访问条件 |
| --- | --- |
| Droidspaces v7.2.0 boot module | 声明 `droidspacesd` 为 permissive domain，给 `init`、`ksu`、`magisk`、`su` 增加相应的执行或进入 `droidspacesd` 权限。daemon 模式脚本把 Droidspaces 二进制标为 `droidspacesd_exec`。module 路径还把 rootfs `.img` 的外层文件标为 `vold_data_file`，供 kernel 打开。 |
| Anland | APK 已给 `untrusted_app`、`surfaceflinger`、`hal_graphics_composer_default` 从 `droidspacesd` 接收 FD 的 `fd use`。另有 `untrusted_app` 对 `su` 的 Unix stream 读写规则。新候选使用 `/run/mmga-anland/display.sock` 和私有 bind mount，仍需确认实际 Anland app domain、socket 标签与当前 host-PID 生产者的 FD 标签。 |
| Binder / allocator | APK 已给 `hwservicemanager` 到 `droidspacesd` 的 Binder `transfer`，用于容器客户端接收 HIDL gralloc service。现有厂商 MediaCodec 路径使用独立 Android daemon，AVC 编码日志中的 allocator AIDL 查询成功发生在 Permissive 窗口。 |
| host-PID PanVK / Zink / clvk | 入口使用目标 `/proc/<pid>/root`、mount namespace 和私有 procfs，再降为桌面 UID。历史记录显示继承 `ksu`。组 786、设备挂载与节点权限提供 DAC。曾采到 Android `/dev/mali0` 为 `gpu_device`，安装版 `kwin_wayland` 为 `unlabeled`，两者仍需记录实际进程域和目标对象类型对。 |
| VA-API 和浏览器 | `--vaapi-devices` 给桌面 UID 保留 `/dev/mali0`、`/dev/dri/card0`、`/dev/dma_heap/system` 和 `/dev/shm`，隔离 V4L2。MediaCodec 由 Android daemon 通过 Binder 调用，Linux 端使用 VA socket、memfd 和可选 DMA-BUF。VA socket 的 DAC 和 Firefox RDD broker 有各自的证据，仍缺少 enforcing 下 socket、FD 与节点的 MAC 测试。 |

全局 `getenforce=Enforcing` 与 `droidspacesd` 域执行 enforcing 是两个验收项。
若加载了上述规则，前一项可成立，同时 `droidspacesd` 发出的访问仍按
per-domain permissive 处理。Anland app、SurfaceFlinger 和 HWC 各自
发出的跨域访问应按对应源域和 FD 标签检查。普通容器曾记录
`selinux_permissive=0`，当时全局仍为 Permissive。
[普通容器配置](anland-rootfs-image-runtime-probe-20261126.md) ·
[host-PID 运行契约](../RUNTIME-hostpid.md) ·
VA 私有设备视图 ·
[Mali 设备标签](droiddeck-compositor-mali-audit-20261126.md) ·
KWin 标签

## 重复观察到的 AVC

- 五个窗口都有 `[ds-monitor]` 读取 `droidspacesd` 目标的 `/proc` 元数据，
  包括 `file open/read`、`dir search/open/read` 和 `lnk_file read`。历史
  OpenCL 窗口另有反复的 `systemd-udevd` Unix datagram 和 `sshd`
  socket 操作。先复测容器启动、monitor 控制和 SSH，再定位哪项 AVC
  对成功路径有影响。
- VA 运行和触控两个窗口都命中同一 `dm-73` inode `31766`。触控窗口
  记录路径 `/data/local/Droidspaces/bin/droidspaces`。打包规则第 14 行
  对 `droidspacesd_exec` 文件授权时，源类型也是 `droidspacesd_exec`。
  AVC 的源类型实际为 `droidspacesd`。核对已加载策略后，可以只验证
  这一条增量，保留标签与已有的 init 和 root 入口规则。

  ```text
  allow droidspacesd droidspacesd_exec file { execute execute_no_trans open read }
  ```

  在 2026 年 11 月 29 日恢复启动时，同一路径和 inode 的早期记录还包含
  `entrypoint`、`map` 和 `read execute`。已运行进程的复执行和 daemon
  冷启动需要分别复验。启动期摘录

- VA 运行窗口有 6 次 `ksu` 的 Bash 对 `priv_app` Unix stream 调用
  `0x540f`（`TIOCGPGRP`），同时 `mmlistservice` 对 `priv_app` 的
  `/proc/*/cmdline` 有多次 AVC。两者都未与 VA 协议失败关联。当前样本
  也没有把 GPU 字符设备、dma-heap、Anland 的 FD 接收或 VA Binder
  denial 与 workload 失败配对。由于日志丢失，下一轮必须记录具体
  失败操作、实际域和审计计数变化。

按源域、目标域、对象类和权限汇总

## 复核方法

解析器只读取已有 dmesg 文件，按同一 boot 的 preflight 最新内核时间
裁剪历史环形缓冲区，按 audit ID 和访问字段去重，保留 ioctl 编号和
完整 SELinux 上下文。

```bash
python3 scripts/summarize-selinux-avc.py --before "$BEFORE_DMESG" "$LIVE_DMESG"
```

2026 年 11 月 28 日的 OpenCL 窗口用已提交的 `kernel-live.log`，无
preflight 则省略 `--before`。其余四个窗口使用日志清单中的对应
`before` 和 `live` 文件，从仓库根核对 SHA-256 后复跑。清单中的
`build/` 日志保存在采集机，仓库随附统计和关键摘录。
原始日志哈希

## 可回退的全局 enforcing 试验

在 boot `13a9b42c-99d1-43c2-af03-582f6baed3ac` 上，容器列表为空时，
USB root ADB 曾以 `u:r:ksu:s0` 在全局 Enforcing 下读取设备信息。
同一 boot 在 56.910349 秒和 61.442608 秒记录 `enforcing=0`，
主 Debian 自动恢复后为 Permissive。到首条 `enforcing=0` 记录前，
日志已有 26 条 `droidspacesd` 的 `permissive=1`，同时有 20 条其它
域的 `permissive=0`，包括夹在 daemon 启动前后的 `init_insmod_sh`
和 `init` 事件。该记录与 APK 的 per-domain 设置一致。现有切换日志缺少发起者身份。
Droidspaces CLI 内含 `--selinux-permissive`，候选容器的启动过程是否
切换全局 mode 仍需单独测量。
恢复记录 ·
模式切换与内核配置摘录

同一 boot 采集的内核配置含 `CONFIG_SECURITY_SELINUX_DEVELOP=y`。
OnePlus 开源内核 `c90a943feed12176302cd479087bf7aa955486e4` 的
`security/selinux/selinuxfs.c` 中，`sel_write_enforce()` 在实际改变 mode
时用 `current_sid()` 检查 `security:setenforce`。历史 USB 读权限只能
证明当时 ADB 可达。启用前需从实际运行策略确认负责切换和恢复的进程
有写入 SELinux 接口所需权限，以及 `security:setenforce`。

1. 保存 `getenforce`、`/sys/fs/selinux/policy` 的摘要及加载策略中的
   per-domain permissive 列表。按 PID 记录 Droidspaces monitor/init、
   host-PID 运行器、KWin、Anland app 及 termux-va 与 MediaCodec 的上下文。
   记录 GPU、DRM、dma-heap、显示和编解码 socket 的 `ls -Z`。
2. 确认恢复进程的实际域和可执行文件访问权限，测试独立于 USB 和 SSH
   会话的设备本地定时恢复。成功启动恢复进程后短时切换，并在到期时
   核对 mode 已回到原值。历史普通重启发生过 WLAN shutdown watchdog，
   设备本地定时恢复承担本试验的回退。
3. 按路径分别验收容器基本启停/SSH、PanVK 离屏回读、Anland 屏幕与输入、
   VA 解码/编码和 Firefox RDD。持续记录全局 mode，按同一 boot 中的
   独立窗口核对 `permissive=0`、调用返回值和 `audit_lost`。容器启动若
   把全局改回 Permissive，切换后的采样只能作为 Permissive 对照。

全局试验仅能覆盖在全局 Enforcing 期间实际受强制约束的访问源域。
若有效策略仍声明 `droidspacesd` 或 `ksu` 为 permissive，对应的发起
路径仍需独立的可回退策略试验。本轮使用本机工件和旧日志，当前状态以
后续设备采样为准。

## 实时策略采样

同日稍后通过 selinuxfs 决策接口确认，当前 `ksu` 和 `droidspacesd`
均设为 per-domain permissive。`ksu` 有 `setenforce` 与 selinuxfs
写权限，`droidspacesd` 对其可执行文件缺少 `execute_no_trans`，
与历史 AVC 一致。SurfaceFlinger 的源域处于 enforcing 规则范围，允许
从这两个域接收 FD。全局模式仍为 Permissive。
实时决策和域标签
