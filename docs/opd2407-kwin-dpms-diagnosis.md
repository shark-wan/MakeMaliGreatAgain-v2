# OPD2407 KDE 黑屏的 DPMS 取证

发行候选出现黑屏时，Anland 的 Android SurfaceView 仍在排队，KWin 报告
OpenGL 合成 active，Spectacle 从 KWin 得到 5,600,000 个纯黑像素。
空闲复现期间，Android 保持 Awake，KWin 的唯一活跃效果为 `kscreen`，
PowerDevil AC 档报告 DPMSControl 可用。同一 KWin 进程卸载该效果后，
桌面在 3 秒内恢复。
发行候选黑屏证据

## 请求如何传到合成器

- PowerDevil 6.6.7 的 `DPMSControl` idle 回调请求 `KScreen::Dpms::Off`。
  libkscreen 6.6.4 在看到 `org_kde_kwin_dpms_manager` 全局时即把管理器
  标为 supported。它在 `Toggle` 分支检查每个输出的 supported 标志，直接
  `Off` 分支则向已建立 DPMS 对象的每个输出发送 `set(Off)`。
  [libkscreen 客户端](https://invent.kde.org/plasma/libkscreen/-/blob/v6.6.4/src/libdpms/waylanddpmshelper.cpp) ·
  [PowerDevil action](https://invent.kde.org/plasma/powerdevil/-/blob/v6.6.7/daemon/actions/bundled/dpms.cpp)
- AnlandOutput 宣告的能力为 HDR/WCG 或空。KWin 6.6.7 的 Wayland
  `DpmsInterface::org_kde_kwin_dpms_set()` 验证输出对象后调用全局
  `Workspace::requestDpmsState()`。该路径未检查输出的 DPMS capability。
  Anland 使用的 `BackendOutput::applyChanges()` 保留当前 `dpmsMode`。
  Workspace 同时发出 `AboutToTurnOff`，KScreen effect 为每个输出启动淡出，
  到 `StateFadedOut` 后以零透明度和亮度绘制窗口。KWin 还会对客户端发出
  `xdg_toplevel` suspended 状态。
  [KWin DPMS](https://invent.kde.org/plasma/kwin/-/blob/v6.6.7/src/wayland/dpms.cpp) ·
  [KScreen effect](https://invent.kde.org/plasma/kwin/-/blob/v6.6.7/src/plugins/kscreen/kscreen.cpp)

| 桌面 profile | 默认暗屏（秒） | 默认 DPMS（秒） | 默认自动挂起（秒） |
| --- | ---: | ---: | ---: |
| AC | 300 | 600 | 900 |
| Battery | 120 | 300 | 600 |
| LowBattery | 60 | 120 | 300 |

自动挂起还受 `canSuspend` 和虚拟机判断控制。用户的 `powerdevilrc`
可覆盖这些默认值。Ubuntu 发布的 PowerDevil `4:6.6.7-0ubuntu0.1` 与
libkscreen `4:6.6.4-0ubuntu1` 上游归档按 APT 源描述中的 SHA-256 核对。
[PowerDevil 默认值](https://invent.kde.org/plasma/powerdevil/-/blob/v6.6.7/daemon/powerdevilsettingsdefaults.cpp) ·
[PowerDevil 源描述](https://archive.ubuntu.com/ubuntu/pool/universe/p/powerdevil/powerdevil_6.6.7-0ubuntu0.1.dsc) ·
[libkscreen 源描述](https://archive.ubuntu.com/ubuntu/pool/universe/libk/libkscreen/libkscreen_6.6.4-0ubuntu1.dsc)

## 在同一 Plasma 会话读取状态

用 KWin 进程的 `DBUS_SESSION_BUS_ADDRESS` 与 `XDG_RUNTIME_DIR`，以
`MMGA` 在健康和黑屏时各采集一次。采集黑屏时先保留 Android 截图，再运行
D-Bus 查询和 KWin 内部截图。Spectacle 会向 KWin 请求一次绘制。

```sh
service=org.kde.Solid.PowerManagement
object=/org/kde/Solid/PowerManagement
timeout 3s busctl --user call "$service" "$object" "$service" currentProfile
timeout 3s busctl --user call "$service" "$object" "$service" isActionSupported s DPMSControl
timeout 3s busctl --user call "$service" "$object" "$service" isActionSupported s DimDisplay
timeout 3s busctl --user get-property org.kde.KWin /Effects org.kde.kwin.Effects activeEffects
timeout 3s qdbus6 org.kde.screensaver /ScreenSaver org.freedesktop.ScreenSaver.GetActive
timeout 3s env WAYLAND_DEBUG=client kscreen-doctor --dpms show > dpms-wayland.log 2>&1
```

`DPMSControl` 和 `DimDisplay` 自身不注册 D-Bus action 对象，用
`isActionSupported` 直接判断。`kscreen` 默认已加载，`activeEffects` 中出现
`kscreen` 才表示其场景状态正在生效。协议的 `supported(0)` 来自输出能力，
`mode(0)` 对应输出 `On`。它们读取的是 BackendOutput。全局 Workspace 已淡出时，
Anland 输出仍可报告 `On`。`currentProfile` 返回 `AC` 时可按
以下命令读取当前的超时，另两个 profile 使用上表对应的默认值。

```sh
kreadconfig6 --file powerdevilrc --group AC --group Display \
    --key TurnOffDisplayWhenIdle --default true
kreadconfig6 --file powerdevilrc --group AC --group Display \
    --key TurnOffDisplayIdleTimeoutSec --default 600
```

黑屏伴随 `kscreen` 活跃时，将实际最后一次 guest 输入时间与当前 profile
门槛对照。若没有活跃的 KScreen effect，仍可用声明支持相应 xdg-shell 版本
的短寿命测试窗口查看 `xdg_toplevel.configure` 中是否包含状态 9（suspended），
再对照 Android 层的活跃缓冲和 KWin 的 renderer、journal。
