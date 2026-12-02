# OPD2407 清理 Droidspaces 前的备份与回退

干净导入从 Droidspaces 的空容器列表开始。停止旧容器后，把登记目录移出 `/data/local/Droidspaces/Containers`，保留 Android 同文件系统上的原数据，再从 App 导入新容器。提前把完整离线副本留在 Kubuntu，以便平板存储异常时也能恢复。

## 清点并停止旧容器

1. 记录 Android 和 Droidspaces 版本、`droidspaces --json show` 的运行状态、App 列表及 `/data/local/Droidspaces/Containers/` 的所有登记目录。对每个容器记录真实名称、登记目录、`rootfs_path`、`env_file`、`bind_mounts`、开机启动开关和当前 PID。由 CLI 使用独立 `--conf` 启动的容器也纳入清点。
2. 保存每个登记目录的 `container.config`、`.env` 和其他持久文件。配置声明了外置路径时，记录原始路径、解析后的路径及存储卷。区分目录 rootfs、ext4 镜像及块设备。标明共享 rootfs、外置环境文件和可写绑定源，尤其是项目所用的 Android 侧 Anland 配置、脚本和资源。清理范围外的通用 Android 共享存储保持原位。
3. 在停止 Debian 主容器前核对 `/root/MakeMaliGreatAgain/` 和 `/root/mmga-sessions/` 在容器内的挂载来源。离线 rootfs 包含其原生文件。通过 bind 提供的 Git 目录、构建产物和 session 工作树由对应的宿主源备份。
4. 停止清单内的容器。重新确认 `droidspaces --json show` 空、每个 `droidspaces --name=NAME pid` 为 `NONE`、之前的 PID 和其 mount namespace 已消失。在 Android init 和 root ADB 的 mount namespace 核对 `/proc/1/mountinfo` 和 `/proc/self/mountinfo`，并检查 stop 前记录的独立 namespace。记录 `losetup -a` 或 `/sys/block/loop*/loop/backing_file`，确认涉及的镜像已脱离 loop、`/mnt/Droidspaces/NAME` 已卸载，目录 rootfs 和待移出的登记目录下没有挂载。逐项核对 mountinfo，因为同一文件系统上的 bind mount 可能绕过 GNU tar 的 `--one-file-system`。

参考工作树 `Droidspaces-OSS-main` 的 `94f6694` 中，App 从 `Containers/*/` 读取每个登记目录的 `container.config`。卸载会递归删除该目录。如果配置引用登记目录以外、名称恰为 `rootfs` 或 `rootfs.img` 的外置路径，App 还会尝试删除该路径。备份时按 `rootfs_path` 查找，回退时按原路径恢复。[Droidspaces Android 暂存与 CLI 记录](anland-device-staging-preflight-20261126.md)

## 制作 Kubuntu 离线副本

为原始配置、挂载清单和备份建立 `0700` 目录，传输时使用 `umask 077`。本机的 `build/` 存放原始证据。验收提交记录脱敏的对象数量、体积、哈希及验证结果。镜像、`.env`、未脱敏路径清单及含账号资料的 rootfs 不进 Git。

### ext4 镜像

以 root ADB 在镜像卸载后读取镜像。在 Kubuntu 使用 Bash。以下变量分别指设备序列号、已确认的 Android 镜像路径，以及私有目录下的新备份文件名。命令示例使用不含单引号的 Android 路径。块设备需要另外记录设备标识、逻辑大小和分区归属。

```bash
set -euo pipefail
umask 077
test "$(adb -s "$serial" shell -T id -u)" = 0
test ! -e "$host_image"
test ! -e "$host_image.partial"
android_size=$(adb -s "$serial" shell -T "stat -c %s '$android_image'")
android_sha=$(adb -s "$serial" shell -T "sha256sum '$android_image'" | awk '{print $1}')
adb -s "$serial" shell -T "cat '$android_image'" |
    dd of="$host_image.partial" bs=64K iflag=fullblock conv=sparse status=progress
test "$(stat -c %s "$host_image.partial")" = "$android_size"
printf '%s  %s\n' "$android_sha" "$host_image.partial" | sha256sum -c -
e2fsck -fn "$host_image.partial"
mv -- "$host_image.partial" "$host_image"
```

对缺失、读取失败或 fsck 报错的对象保留诊断并核对原路径。已有镜像的字节副本应保持原状。若需要修复文件系统，在副本上试验，并用未修改的备份保留原状。

### 目录 rootfs 与外置数据

从能读取离线树的 root 环境运行支持 PAX、ACL、xattrs 和稀疏文件的 GNU tar。以下示例用已在 Android 上验证、只读访问离线根目录的 GNU tar 路径。登记目录和外置数据也可按各自挂载边界归档。若一份档案已经包含登记目录中的 rootfs，避免再复制同一份数据。

```bash
set -euo pipefail
umask 077
test "$(adb -s "$serial" shell -T id -u)" = 0
test ! -e "$host_archive"
test ! -e "$host_archive.partial"
adb -s "$serial" shell -T \
    "'$android_gnu_tar' --one-file-system --format=pax --numeric-owner --sparse \
      --acls --xattrs --xattrs-include='*' -cpf - -C '$android_tree' ." \
    > "$host_archive.partial"
tar --numeric-owner --acls --xattrs --xattrs-include='*' -tf "$host_archive.partial" > "$host_archive.members"
mv -- "$host_archive.partial" "$host_archive"
sha256sum "$host_archive" > "$host_archive.sha256"
```

在能还原这些属性的独立文件系统中以 root 执行 `tar --numeric-owner --acls --xattrs --xattrs-include='*' -xpf ARCHIVE -C RESTORED`，并使用 `tar --compare` 检查内容、所有者和常规元数据。有离线源树时，用 `rsync -naciHAXx --numeric-ids --delete SOURCE/ RESTORED/` 检查内容、硬链接、ACL 与 xattrs，再逐项验证设备节点、稀疏文件块数、文件 capability、SELinux 标签和数值 UID/GID。Android 设备若缺少可用的 GNU tar 或读取属性所需权限，保留原目录和挂载卷，直到有能够保留这些属性的完整副本。v7.2.0 的 App tar 导入器会丢弃 PAX ACL 和 xattrs，适合按发布文档导入新容器。[App 导入的元数据验证](droidspaces-rootfs-import.md)

## 清空列表及回退

1. 在 `Containers/` 之外建立仅 root 可访问的回退目录。核对每个登记目录与目标父目录的 `stat -c %d` 一致，目标路径尚未存在，再逐个 `mv`，记录原路径、回退路径及移动前后的设备号、inode。外置共享路径留在原位，便于保持原挂载及多容器共享关系。将移动清单写入 Kubuntu 私有备份目录。
2. 刷新 Droidspaces App，保存空容器列表截图，核对 CLI 无运行实例和目录登记项。用新名称走文件选择器、权限选项和启动流程，避免与回退清单的外置路径重叠。
3. 需要恢复时停掉验收容器并复核挂载。确认原路径未被新容器占用，将旧登记目录移回原位，并核对 inode、配置和外置路径。原目录不可用时，从经验证的 Kubuntu 副本恢复到相同路径。镜像先传到同卷的临时文件，核对大小与 SHA-256 后再改名。传输若无法保留稀疏区，要为镜像的逻辑大小预留设备空间。目录恢复使用 root 与 GNU tar，核对 ACL、xattrs、设备节点及所有者后再恢复登记文件。
4. 按迁移前的启动状态恢复旧容器，核对 Debian 主容器项目树、session 树及网络。回退记录标明实际执行的检查及对象。

## 2026-11-29 本机验证

从 `build/opd2407-clean-import-preflight/backup/` 读取现有源码副本，两份文件与原 SHA-256 清单一致，`git bundle verify` 通过。Git bundle 为 23,394,314 字节，未跟踪文件 tar 为 40,960 字节。这一组合覆盖 Git 历史及单独保存的本地文件，完整容器数据需要上面的离线副本。

- GNU tar PAX 样本在 Kubuntu 的 root 用户命名空间中成功往返。只读 rsync 比对为空，另核对 capability、POSIX access/default ACL、自定义 xattr、硬链接和符号链接、FIFO、权限和稀疏文件。
- 64 MiB ext4 样本经稀疏流式写入和复制恢复后，源、备份、恢复文件的 SHA-256 一致。恢复文件的 `e2fsck -fn` 五阶段通过。镜像内读回数值所有者 `62000:62000`、字符设备 `1:3`、ACL 和 xattrs。目录恢复样本使用用户命名空间，字符设备与非映射 UID/GID 在镜像样本验证。
- 本机模拟结果保存在 `build/opd2407-backup-rehearsal.YUxczMu6/`。

## OPD2407 实际备份

本次从空列表导入前，停止旧实例，把 11 个原登记目录同卷移到
`/data/local/Droidspaces/mmga-rollback-20261129-2345/`，逐项核对设备号和
inode。保留的外置路径仍可由原登记文件解析。新容器验收期间，从卸载的旧
Debian 镜像通过 USB 流式传输 GNU tar PAX 稀疏归档。源 inode、长度和
mtime/ctime 前后一致，Android 和 Kubuntu 的 128 GiB 逻辑镜像 SHA-256
一致。本机 `e2fsck -fn` 五阶段通过后发布完整副本。
移存记录 · 备份校验结果

Kubuntu 私有目录 `build/opd2407-clean-import-preflight/backup/` 保存
`debian-main.rootfs.ext4`、旧 Git bundle、单独保存的未跟踪文件，以及与
Android 回退区逐字节匹配的 11 份 `container.config`。从该目录运行
`sha256sum --check --strict SHA256SUMS` 可复核四份文件。交付验收时运行的
实例为 `MMGAKDE`，旧容器当时仍在 Android 回退区。

## 2026-11-30 清理后从 Kubuntu 回退

平板上的旧回退区已清理。旧 Debian 主镜像仍使用上述 `debian-main.rootfs.ext4`。
同一备份目录下的 `storage-cleanup-20261130/rollback.tar.zst` 保存另外十个容器的
完整登记目录和 rootfs，以及 Debian 的登记目录。`staging.tar.zst` 保存本次清理的
测试暂存文件，包括部分旧登记配置引用的绑定源。两个压缩归档分别使用同目录的
`SHA256SUMS` 与 `STAGING.SHA256SUMS` 校验。归档跳过了离线测试留下的 Unix socket，
启动对应进程时会重新创建这些临时节点。

需要回退时，先按上文恢复归档中的登记目录和 rootfs，把单独保存的 Debian 镜像
恢复到 `Debian/rootfs.img`，再按各配置恢复所需的暂存绑定源。对于已经登记的同名
实例，先核对原路径。两种项目导入包的副本仍位于 Kubuntu 的 `build/` 下。
清理和运行状态记录
