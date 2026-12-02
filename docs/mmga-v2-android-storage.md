# v2 Android 存储

Ubuntu 26.04 预设开启 Droidspaces 的 Android 存储，并将
`/data/media/0/Download/MMGA` 以可写方式绑定到 `/mnt/mmga-share`。
桌面账号 `MMGA` 加入 Android 媒体组 `1023`，在 Dolphin 访问该挂载。
Debian v1 在 OPD2407 上实测，UID 9000 直接访问 `/storage/emulated/0`
返回 `EFAULT`，通过专用绑定双向读写成功。
[v1 实机记录](droidspaces-rootfs-import.md#持久保存专用-android-共享目录)

解锁 Android 用户 0，导入 v2 rootfs 前在 Kubuntu 运行以下命令。
省略参数时使用 `127.0.0.1:5555`，也可传 USB ADB 序列号。脚本需要
Android root，新建目录的模式为 `2770`，所有者和组为 `1023:1023`，
并以 `restorecon` 应用 Android 文件标签。已有目录通过同一权限检查，
其文件保留各自的所有者和权限。

```bash
scripts/prepare-mmga-v2-android-share.sh
```

在 Droidspaces 导入向导检查预设的绑定目标为 `/mnt/mmga-share`。
若已导入旧版预设，可停止该容器，在高级设置中加入同一读写绑定后启动。
Droidspaces 开机会使用已保存的挂载。如果 Android 用户存储在容器启动时
还未解锁，解锁后重启该容器，让 Droidspaces 重新挂载。
[Droidspaces 绑定实现](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/src/rootfs/binds.c)

`scripts/test-mmga-v2.sh` 验证标准 `/storage/emulated/0` 和专用
`/mnt/mmga-share` 挂载。
Android 从 `/storage/emulated/0/Download/MMGA` 写入一次性标记，
`MMGA` 从 `/mnt/mmga-share` 回读并写入另一个标记，Android 再回读。
脚本退出时清理两个标记，测试日志记录在 `storage.txt` 和
`storage-guest.txt`。

MediaCodec 由 v2 KernelSU ZIP 内的媒体组件提供。
`components/media/container.name` 保存导入时的 Droidspaces 名称。媒体组件
在开机后检查该容器的身份和运行目录，并将 Unix socket 发布至容器的
`/run/mmga-vaapi/termux-va.sock`。这条路径不依赖共享目录。
[v2 安装](mmga-v2-rootfs-release.md) · [MediaCodec 组件](../android/mmga-media/README.md)
