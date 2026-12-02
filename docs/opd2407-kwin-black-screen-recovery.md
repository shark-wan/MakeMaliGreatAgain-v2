# OPD2407 Anland 黑屏软恢复与 VPN 修复

2026 年 12 月 1 日捕获到 Mali `GPU_SHAREABILITY_FAULT` 后的 SurfaceFlinger fence 超时。故障期间 Android 内核、`system_server` 和 SurfaceFlinger 的进程标识保持一致，SystemUI 三次退出后重新启动。12 月 1 日事件记录

## KWin 黑屏的恢复路径

在 KernelSU Manager 打开 `MMGA OPD2407 Droidspaces` 模块并运行 Action。模块重启当前 Debian 容器，等待 KDE Wayland 响应。容器原先处于停止状态时，Action 会启动它。Action 完成后从 Droidspaces 面板重开 Anland。v1.3.3 已实机验证此流程，容器 PID 更新，Android boot ID 和 SystemUI PID 保持一致，KDE 和 MediaCodec 恢复可用。12 月 1 日实机回归

也可用 Android root shell 重启容器，再从 Droidspaces 面板重开 Anland。

```sh
/data/local/Droidspaces/bin/droidspaces --name=mmgakdefull restart
```

v1.3.3 校验 Android 与 KWin 的缓冲区 fence，并限制异常缓冲池的重建次数。Mali `GPU_SHAREABILITY_FAULT 0x88` 的发起访问仍待定位。反复出现 GPU 故障时，可用下节的方法让 KDE 使用 llvmpipe。

## 软件渲染隔离

2026 年 12 月 1 日的 `kde-full` 归档可用 systemd drop-in 让 KDE 使用 llvmpipe。以下命令在 Debian 容器内以 root 执行。桌面服务重启会关闭现有桌面窗口，先保存工作。[归档及安装](opd2407-kde-full-install.md)

```sh
install -d /etc/systemd/system/mmga-droidspaces-desktop.service.d
cat >/etc/systemd/system/mmga-droidspaces-desktop.service.d/90-software-recovery.conf <<'EOF'
[Service]
Environment=MMGA_DESKTOP_RENDERER=software
InaccessiblePaths=/dev/mali0
EOF
systemctl daemon-reload
systemctl restart mmga-droidspaces-desktop.service
```

从 Droidspaces 面板重新打开 Anland。软件模式覆盖桌面服务和它启动的程序。独立的 `droidspaces run` 进程及其他服务仍取决于容器的设备访问设置。要再启用桌面 PanVK，删除上述 drop-in 后重新加载并重启桌面服务。[桌面入口](../rootfs/opd2407/mmga-droidspaces-desktop) · [Plasma launcher](../scripts/start-anland-plasma.sh)

## 11 月 30 日恢复记录

2026 年 11 月 30 日在 OPD2407、Droidspaces 7.2.0、Debian 13 KDE 与原版 Anland 5.24 上出现 Mali CSF `exception 0x88`、subqueue timeout 和 Zink `DEVICE LOST`。单独重启桌面服务后，新会话再次触发 CSF 故障。重开 Anland consumer 后，broker 收到四个 2800×2000 DMA-BUF，屏幕仍为黑色。

Droidspaces 容器重启后，Plasma 恢复显示。空闲观察 60 秒期间，KWin PID、桌面服务 InvocationID 和重启计数保持一致，journal 没有新增 CSF fatal、`DEVICE LOST` 或 KCrash。一次容器停止等待 15 秒后经 SIGKILL 完成，随后正常启动。统一 KernelSU 模块 v1.2.0 将这条恢复路径加入 `action.sh`。[KernelSU 模块 Action](https://kernelsu.org/guide/module.html)

## V2RayNG 无法建立 VPN

平板安装的是 V2RayNG `com.v2ray.ang` 2.3.15。Droidspaces 容器原配置为 host 网络并设置 `disable_ipv6=1`。该模式会关闭宿主网络命名空间 IPv6。本轮启动 VPN 时，Android VpnService 为 `tun0` 添加 `fc00::10:10:14:1/126` 返回 `Permission denied`，VPN 接口创建失败。

已将 `/data/local/Droidspaces/Containers/mmgakdefull/container.config` 中的 `disable_ipv6` 改为 `0`，重启容器，并将宿主各网络接口的 `disable_ipv6` sysctl 恢复为 `0`。重新启动 V2RayNG 后，Android connectivity 将 `tun0` 注册为 `VPN CONNECTED` 且 `IS_VALIDATED`。`tun0` 同时持有 IPv4 和 IPv6 地址。

Debian 容器以 UID 0 发起 HTTPS 请求时，`1.1.1.1` 的 IPv4 路由和 Cloudflare IPv6 测试地址的 IPv6 路由均指向 `tun0`。容器访问 HTTPS 出口查询成功，返回地址与 V2RayNG 当前选中的节点出口一致。将 Anland 重新置前后，VPN network 仍保持已验证状态。

容器配置保存在 Droidspaces 中。后续若重新导入或重置容器设置，应保持 host 网络下 `disable_ipv6=0`，否则 Android VPN 的 IPv6 接口地址可能再次无法添加。

## 实机证据

验收记录 包含故障恢复过程、60 秒空闲观察、V2RayNG 隧道状态和容器路由验证。
