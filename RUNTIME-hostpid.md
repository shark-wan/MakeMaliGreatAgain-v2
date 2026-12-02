# Host-PID 运行时入口：普通桌面 UID 的 GPU 启动契约

本文件记录"保留 Android 初始 PID 命名空间 + 使用 Droidspaces 真实 mount 上下文"的启动入口、A/B 真机证据、边界与复测命令。它对应 Droidspaces v7.2.0 与 OPD2407（MT6897 / Mali-G615 MC6）的实测。

## 结论先行

- **Droidspaces 官方没有 host-PID 配置。** v7.2.0 的 monitor 固定 fork 一个中间进程并 `unshare(CLONE_NEWPID)` 后再 fork init（`src/monitor/monitor.c`），因此容器进程必然处于嵌套 PID 命名空间。该命名空间正是 Mali kbase `SET_FLAGS` 失败的原因，无法靠现有 per-container 配置规避。
- **可用入口是"只进 mount 命名空间、不进 PID 命名空间"的 host-PID 执行器。** `scripts/mmga-hostpid-exec` 打开目标 `/proc/<init>/root` 与 `/proc/<init>/ns/mnt`，`setns` 进容器 mount 树，`chroot` 后 `unshare(CLONE_NEWNS)` 做私有副本，再挂一个绑定到 Android 初始 PID 命名空间的新 procfs，最后成组降权并 `exec`。
- **普通桌面 UID 实测通过。** UID 1000（附加组 786 `droidspaces-gpu`）在 host-PID 下完成 PanVK 枚举、compute、离屏渲染、同步、LogicOp 与 Zink DMA-BUF/native fence；同一 UID 在嵌套 PID 命名空间复现 `SET_FLAGS` `ENOMEM`。
- **不改现有容器。** 运行时不编辑 Debian 容器配置、不覆盖其 `/proc`、不写共享宿主配置；临时目录前缀 `mmga-`，位于容器内 `/tmp`。

## 根因（复述）

`kbase_create_context()` 设置 `kctx->tgid = current->tgid`（初始命名空间值），随后用 `find_get_pid()` 在**调用者当前**的 PID 命名空间解析。容器进程里两者不一致：查找失败 → `kbase_create_context()` 返回 `-ESRCH` → `kbase_file_create_kctx()` 映射为 `-ENOMEM` → 用户态只见 `KBASE_IOCTL_SET_FLAGS failed: Cannot allocate memory`，dmesg 才有 `Failed to get pid pointer` 与 `Common context initialization failed error = -3`。把 GPU 使用进程留在 Android 初始 PID 命名空间即可恢复，无需 ioctl 代理、内核模块或改驱动。

## 启动契约（给显示/rootfs/KWin 接入方）

`scripts/mmga-hostpid-exec` 的保证与参数语义：

| 项 | 行为 |
|---|---|
| PID 命名空间 | 保持 Android 初始 PID 命名空间，`/proc/self/ns/pid` 与 adb shell 相同；`--fork-pidns` 仅供负例诊断 |
| mount 命名空间 | 加入目标容器 mount 树后 `unshare(CLONE_NEWNS)` 做私有副本，`/` 设 `MS_REC\|MS_PRIVATE`，任何挂载都不会回传到运行中的容器 |
| `/proc` | 默认挂新 procfs（`hidepid=2`，不支持则回退无 hidepid），绑定初始 PID 命名空间，`/proc/self`、`/proc/self/fd` 正常；`--no-proc` 关闭 |
| root | `chroot` 到容器根，`/` 即容器 rootfs |
| 用户 | `--uid`/`--gid` 严格十进制全串解析；`--groups G1,G2` 显式设置，省略则清空全部补充组（必须在 `setgid/setuid` 前，避免继承 Android root 的 `tty/video/input` 组） |
| 提权 | 默认 `PR_SET_NO_NEW_PRIVS=1`，setuid 二进制无法再提权；`--allow-new-privs` 关闭 |
| 工作目录 | `--chdir` 必须绝对路径，`chroot` 之后解析 |
| 设备 | 直接使用容器 `/dev/mali0`、`/dev/dma_heap/*`，为真实 kbase 提交，无代理 |
| display/DBus | `/run/display.sock`（Anland 显示入口）与 `/run/dbus/system_bus_socket` 均在容器 mount 内可见；Unix socket 权限 `srw-rw-rw-`，root 与 UID 1000 都能 `connect` |

典型用法（`STAGE` 为 `scripts/build-panvk.sh` 打印的 `stage/`）：

```bash
scripts/mmga-hostpid-exec --target-pid <容器init PID> \
  --uid 1000 --gid 1000 --groups 786 --chdir /home/<user> -- \
  /usr/bin/env -i PATH=/usr/bin:/bin HOME=/home/<user> \
  XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 \
  LD_LIBRARY_PATH=<mesa-lib>:<wayland-lib> <desktop-command>
```

完整 GPU 冒烟用 `scripts/mmga-hostpid-smoke.sh`（自动构建执行器、staging、编译测试并跑 PanVK+Zink）。

## VA-API 客户端的设备视图

需要隔离 Android V4L2 的 VA-API 客户端可向 host-PID 启动器传入
`--vaapi-devices`，并指定非 root UID/GID 和 `droidspaces-gpu` 组。
启动器在自己的 mount namespace 中挂载私有 `/dev`，仅绑定基本字符设备、
`/dev/mali0`、`/dev/dri/card0`、`/dev/dma_heap/system` 和已有的
`/dev/shm`。缺少必要节点或挂载失败时，启动器会在执行客户端之前退出。
该模式需要新的 procfs 和默认的 `NoNewPrivs`，GPU 和 MediaCodec
的文件描述符权限继续由各自的运行时策略控制。
OPD2407 实机设备视图

## 真机 A/B（OPD2407，2026-11-25）

两组使用同一 Debian 13 rootfs、同一 Mesa `stage`（ICD `sha256:322089898c71…`）、同一测试二进制、同一 UID 1000/组 786，唯一变量是 PID 命名空间。

| 路径 | 结果 |
|---|---|
| host-PID 执行器（UID 1000） | `vulkaninfo` 唯一设备 Mali-G615 MC6 `0xb8a31030`，`DRIVER_ID_MESA_PANVK`，Vulkan `1.4.363`；compute `D+E-PASS`、离屏 `F-PASS`（内部红/背景蓝）、`SYNC-PASS`、LogicOp `LOP-PASS 4/4`。 |
| Zink（UID 1000，host-PID） | Renderer `zink Vulkan 1.4(Mali-G615 MC6 (MESA_PANVK))`；`system` 与 `mtk_mm` 两 heap：pbuffer 回读、DMA-BUF 导入回读、Mali native fence `sync_file` 均 PASS。 |
| 嵌套 PID 命名空间（同 UID 1000） | `KBASE_IOCTL_SET_FLAGS failed: Cannot allocate memory`，`VK_ERROR_INCOMPATIBLE_DRIVER`；dmesg `Failed to get pid pointer for vulkaninfo/<pid>` 与 `Common context initialization failed error = -3`。 |

设备侧环境事实：UID 1000 无特权命名空间（`CapEff=0`、`NoNewPrivs=1`），`/dev/mali0` 属组 786、权限 `0660`，`/proc` 新挂显示 `hidepid=invisible`。host-PID 下 `/proc/self/ns/pid` 恒为 `4026531836`（Android 初始），mount 为新私有 inode。

## 复测命令

```bash
# 正例：普通 UID 全量 PanVK/Zink
scripts/mmga-hostpid-smoke.sh \
  --wayland-lib /root/MakeMaliGreatAgain/build/panvk/wayland-prefix/lib \
  --uid 1000 --gid 1000 --groups 786 \
  /root/MakeMaliGreatAgain/build/panvk/source.7Qqq6gXI/stage

# 只看器件
/data/local/tmp/mmga-runtime-smoke --target-pid 27107 --uid 1000 --gid 1000 \
  --groups 786 --chdir /tmp -- \
  /usr/bin/env -i PATH=/usr/bin:/bin LD_LIBRARY_PATH=<stage-lib>:<wl-lib> \
  VK_DRIVER_FILES=<bundle>/icd.json /usr/bin/vulkaninfo --summary

# 负例：同一路径加 --fork-pidns（进入嵌套 PID 命名空间）
```

设备采集的完整日志在 `build/runtime/logs/hostpid-uid1000-*.log` 与 `build/runtime/logs/hostpid-negative-uid1000-*.log`（`build/` 不入库）。

## 已知边界与待办

- **SELinux enforcing。** 历史 host-PID 入口继承 `ksu`，Droidspaces v7.2.0 boot module 的打包规则则声明 `droidspacesd` 为 permissive domain。两条路径需要各自核对有效策略和 AVC。[离线审计与复验方法](docs/selinux-enforcing-audit-20261129.md)
- **UID 冲突的可见性。** Android 的 UID 1000 是 `system`；测试中 Linux 侧 UID 1000 只是普通桌面标识。host-PID 下该进程的宿主凭证确实是 1000（system），仅凭内核 DAC 可达 `system` 拥有的宿主文件；SELinux 现为 permissive，域继承 `ksu`。因此这是**测试用**入口，不应把真实桌面 UID 直接映射到 Android system。正式接入需为桌面账号规划独立宿主 UID 或限制其对宿主路径的可见性，后续用容器 side 的用户命名空间/独立 UID 收敛。本 commit 未在线上容器修改任何 UID/权限。
- **hidepid=2 的含义。** 仅隐藏 `/proc` 中其他用户进程；不影响本进程 `/proc/self`。若某内核拒绝 `hidepid=2`，执行器回退为无 hidepid 并可打印提示。
- **KWin/Anland 端到端上屏未在本提交验收。** 已验证 `/run/display.sock` 可连（root 与 UID 1000），但 KWin legacy 后端经 Anland 的 buffer import、present fence、合成与延迟未测；桌面进程实际以 host-PID 启动后的完整 KDE 会话也未跑。这是下一步显示侧工作。
- **LogicOp 差异教训。** `build/panvk/stage`（`4d9b…`）与 `source.7Qqq6gXI/stage`（`3220…`）是不同构建，前者 LogicOp 2/4，后者 4/4；同一 binary `7e18…` 证明差异来自 stage，不是执行器或 UID。复测必须锁定 `3220…` 或重新按脚本构建。
- **未做。** 未安装内核模块、未用 preload 安全绕过、未改共享宿主配置、未重启、未动现有 Debian/Codex 容器或其它 track。
