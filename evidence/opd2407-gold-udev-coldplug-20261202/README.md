# OPD2407 Gold KDE 冷插拔与 AVC 解码对照

2026-12-02，在 OnePlus Pad OPD2407 测试初版 Ubuntu 26.04 Gold KDE 候选。
`Hardware Access` 让 Droidspaces guest 与 Android 共用 `/dev` 节点。Ubuntu
启动时的 `systemd-udev-trigger.service` 触发已有设备的 `add` 事件。运行后
`/dev/mdp_sync` 和 `/dev/mtk_mdp` 的权限偏离 Android 固件基线。

以同一个 AVC 文件（SHA-256
`7edf461425e1e8113fe4a44887fe141f388392e42a6a2ce4470937ec4cf9c6cb`）
在初版候选复测。五轮均通过 SHM 与 `c2.mtk.avc.decoder` 握手。

| 节点状态 | 客户端 | MediaCodec 输出 |
| --- | --- | ---: |
| 首次启动后的属性 | Firefox ESR | 0 帧，`-10000` |
| 首次启动后的属性 | mpv | 0 帧，`-10000` |
| 只恢复 `/dev/mdp_sync` 的所有者 | mpv | 0 帧，`-10000` |
| 两个节点恢复到 `0640 1000:1000` | mpv | 300 帧 |
| 两个节点恢复到 `0640 1000:1000` | Firefox ESR | 300 帧 |

Firefox ESR 恢复后以 `Seccomp=2` 的 RDD 完成 300 帧 VA-API 输出，浏览器
播到第 10 秒片尾，页面报告零掉帧。该轮使用独立运行的 Firefox ESR，测试目的
是隔离 Android 节点属性对 MediaCodec 的影响。[MediaCodec 日志节选](mediacodec.txt)

先前的独立 OPD2407 归档对照在默认镜像上仅追加冷插拔 drop-in。实机首次启动
记录 `ConditionResult=no`、`ExecMainStartTimestampMonotonic=0`。两个节点的
设备号、inode、模式、所有者和 ctime 与启动前一致。[旧归档对照节选](guarded-first-boot.txt)

当前 Gold KDE 配方在 `/run/droidspaces/container.config` 存在时跳过 guest
冷插拔。联合验收检查该 drop-in 已加载、条件已求值且服务从未执行。
[rootfs 配置](../../rootfs/ubuntu2604/systemd-udev-trigger-droidspaces.conf) ·
[联合验收](../../scripts/test-mmga-v2.sh)
