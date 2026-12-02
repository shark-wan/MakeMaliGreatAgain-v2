# DroidDeck Wayland 合成器与 Mali PanVK 路线审计

日期：2026-11-26。本文固定审计 DroidDeck 官方 `main` 源码，并核对外部 The412Banner `droiddeck-nonadreno-drivers` 仓库提供的 Mali PanVK 配对包；该包不是 DroidDeck 主仓的官方 asset。本文只读比较 OPD2407 的硬件/Android 前提。本轮没有通过 `adb shell` 直接 `open()` `/dev/mali0`、对其执行 kbase ioctl 或向 GPU 提交 workload；`cmd gpu vkjson` 的输出不作为渲染验证。该查询可能经 Android GPU service 加载 Vulkan runtime；service/runtime 是否因此间接打开 Mali 设备或创建 `VkDevice` 未 trace，不能断言未发生。

## 结论

DroidDeck 确实提供一条独立的 Android Linux 桌面显示路线：Android app 自带 Wayland server 和 Vulkan presenter，Linux runtime 中的 KWin 以 nested Wayland compositor 输出到该 server。当前源码还包含 Mali-G615 PanVK-kbase driver pair 的选择和安装路径。OPD2407 的 Android API、Mali 型号、CSF/uAPI 与该路线的静态选择条件相符，`/dev/mali0` 当前权限也满足普通 UID 的 DAC 访问条件。

但它不是 `DROIDSPACES --anland` 的 compositor 插件，也不直接启动本项目的 Debian 13 ext4 rootfs 或 Anland 5.24 backend。Stock DroidDeck 管理自己的 Ubuntu runtime，并运行自己的 Android app host/compositor 和 nested KWin。把它作为独立桌面产品使用是可行候选；把它当成当前验收路线的直接替代则不成立。

PanVK-kbase 路线值得保留为实现参考，但目标 OPD2407 上的 DroidDeck runtime、KWin present 和端到端性能均未验证。上游包中的 Android PanVK binary 标记为 patch series 不可复现，打包时未重新验证；不能把“release asset 可下载”当作本机通过或性能达标证据。

## 固定输入

| 输入 | 固定值 | 说明 |
|---|---|---|
| 官方 app 源码 | [`Droid-Deck/DroidDeck` `96e4bd4eab03dee81d21b27eaed3a93858050dbd`](https://github.com/Droid-Deck/DroidDeck/tree/96e4bd4eab03dee81d21b27eaed3a93858050dbd) | 审计时 `main` HEAD，提交日期 2026-11-26。 |
| 官方发布版 | `0.7.11` | GitHub release 于 2026-11-25 18:14 UTC 发布；审计源码 HEAD 比 release tag 新。 |
| 外部 PanVK 配对包来源（非 DroidDeck 主仓官方 asset） | [`droiddeck-nonadreno-drivers` `panvk-mali-kbase` tag commit `f3f9032de51c440590035a87c39148dab21d8030`](https://github.com/The412Banner/droiddeck-nonadreno-drivers/tree/f3f9032de51c440590035a87c39148dab21d8030) | [`drivers.json`](https://github.com/The412Banner/droiddeck-nonadreno-drivers/blob/f3f9032de51c440590035a87c39148dab21d8030/drivers.json) 声明 Linux half 使用 `g615-v11-csf`、`kbase`，源为 `zenithblue-oss/panvk-kbase-android` 的 `panvk-kbase-v0.1.0-rc3`。该源 tag peeled commit 为 `fd6ed91eff1c8d3a83307a2348b959bb93797011`。 |
| 实际下载的外部配对包 | `PanVK-Mali-kbase-Pair.zip`，SHA-256 `0736016642e492bfe0f1a11aed27681f121eb0df0dc84dd9de8b0766f7339671` | 从 The412Banner 仓库对应 release 下载后本机重新计算 SHA-256，与 GitHub API asset digest 相同。Release assets 会原位更新，复现时应以此 digest 而非 tag 名作为内容标识。 |
| 配对包内容版本 | Android `panvk-kbase-v0.1.0-rc4-lowmem` + Linux `9be6dd63442aaefa95378b4dd8354a1b8c04c40d` | 包内 `manifest.json`、`android/meta.json`、`android/SOURCE.json`、`android/VALIDATION.json`、`linux/meta.json`。Android 与 Linux half 不是同一构建产物。 |

源代码入口：[DroidDeck README](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/README.md)、[DriverPairs.kt](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/app/src/main/java/com/droiddeck/launcher/gpu/DriverPairs.kt)、[DriverMenus.kt](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/app/src/main/java/com/droiddeck/launcher/DriverMenus.kt)、[LinuxRuntime.java](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/app/src/main/java/com/droiddeck/launcher/runtime/LinuxRuntime.java)、[LinuxRuntimeInstaller.java](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/app/src/main/java/com/droiddeck/launcher/runtime/LinuxRuntimeInstaller.java)、[WaylandCompositor.java](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/app/src/main/java/com/droiddeck/launcher/wayland/WaylandCompositor.java)、[compositor.c](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/app/src/main/cpp/waylandcomp/src/compositor.c)、[desktop session launcher](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/tools/linuxfs/desktop/droiddeck-desktop)、[KWin nested wrapper](https://github.com/Droid-Deck/DroidDeck/blob/96e4bd4eab03dee81d21b27eaed3a93858050dbd/tools/linuxfs/desktop/kwin_wayland_wrapper)。

## 显示架构

1. Android app 以 `Surface` 启动 JNI/native Wayland compositor。Native compositor 创建 `wayland-0` server，接收 Linux client 的 Wayland surface；源码包含 `xdg-shell`、`linux-dmabuf-v1`、`wl_shm`、presentation-time 等协议实现。
2. DMA-BUF surface 可经 Android `AHardwareBuffer` 导入，或回退到 Vulkan DMA-BUF import；`wl_shm` 则上传像素到 compositor image。Android presenter 最终向 app 的 `Surface` present。这是一套面向 DroidDeck app 的 Android-host Wayland/Surface 路径，不是 Anland consumer socket。
3. Desktop wrapper 在 `DD_DESKTOP=1` 时把 KWin 配为 nested compositor：上游 socket 是 `wayland-0`，KWin 自己再建立 `wayland-1`。因此 KWin 的桌面 surface 交给 DroidDeck native Wayland server，而不是经 Anland 5.24 output backend。
4. `LinuxRuntimeInstaller.CATALOG_URL` 指向 DroidDeck-Components 的 `linuxfs-ubuntu.json`。Linux session 由 app 管理，并通过其 PRoot/native-userland launcher 和 bind 规则运行；源码没有导入 Droidspaces ext4 image、Droidspaces `--anland` 启动器或 Anland backend 的接口。

所以 DroidDeck 可以让手机直接显示它自己 runtime 中的 KDE/Linux 桌面，但 Stock app 不能原样拿来显示本项目的 Debian 13 rootfs，也不能只替换一条 compositor 命令就接管 Anland KWin。移植至少需要把本项目 KWin/rootfs/session 接到 DroidDeck Wayland host，并放弃或重写 Anland output path；这属于新的 Android app/launcher 集成，不是现成配置。

## Mali PanVK 路线

官方 app 将 Mali driver 选择分为 Linux guest half 与 Android display half：

- DroidDeck 官方 `DriverPairs.kt` 为 Mali G615 提供专用 PanVK pair，同时定义 Android API 35+ 的共享 PanVK-kbase v9-v13 pair；其覆盖列表明确包含 Mali-G615/G715，所用 profile 为 G615 v11 CSF。此处是 app 内的选择/安装逻辑；本文核对的 `PanVK-Mali-kbase-Pair.zip` 来自 The412Banner 外部仓库，不是 DroidDeck 主仓官方 asset。
- OPD2407 为 Android API 36、Mali-G615 MC6。按源码的 API 与 GPU-family 选择条件，设备满足共享 `PanVK-Mali-kbase` 的静态选择条件；这只代表代码会选择该候选，不代表该包已在 OPD2407 初始化成功。
- 在 Mali 设备上，`DriverMenus.kt` 将 Android compositor display driver 设为系统默认 driver，而将 PanVK 选为 Linux guest driver。源码注释说明：把 PanVK Android half 用作 display driver 会卡在 Mali gralloc/首帧等待。这个“guest PanVK + host 原厂 driver”拆分与本项目目标相关，但没有 Anland 集成。
- 外部配对包仓库在固定 `drivers.json` 中报告 PanProbe 38/38，并列出使用 Mali-G615 的 Poco X6 Pro 等作者测试设备；这属于上游 driver project 的测试声明，不是 OPD2407 结果。配对包自己的 `VALIDATION.json` 明确说 packaging 阶段没有重新跑验证。
- LinuxRuntime 以宿主 `/dev/mali0` 为设备源，将它 bind 到 guest 合成的 `/dev/dri/renderD${minor}`，并补齐相应的 DRM render-node/sysfs stand-in，供要求 DRM node 的 guest client 使用。当前 OPD2407 `/dev/mali0` 是字符设备、权限 `0666`，SELinux 为 permissive；因此静态 DAC/SELinux 前提成立。没有以 DroidDeck app UID 实际执行 `open()` 或 kbase ioctl。
- 共享配对包 Android metadata 声明 Mesa `5a07217f034b3e50d8c7c7794f97a2df1742613b`、`v11-csf`、kbase uAPI `1.21`，但 `patchSeriesId` 为 `not-reproducible`。`VALIDATION.json` 标为 `not-revalidated-by-packaging`，Android binary 来自既有 release asset。Linux half 源 commit 是 `9be6dd...`，Mesa base 相同，metadata 声明 `minGlibc=2.38`。该包是可核验 digest 的实验配对包，不等价于我们从已固定 patch stack 构建并验证过的 Debian 13 driver。

DroidDeck 还有 Mali Venus fallback：Linux guest `libvulkan_virtio.so` 经 Unix socket 把 Vulkan call 送到 Android app 内的 vtest/virglrenderer server，后端调用手机 Vulkan driver；guest env 明确设置 `MESA_VK_WSI_DEBUG=sw`。其历史记录解释该 WSI 会将 frame readback 到 host-visible memory，再 memcpy 到 `wl_shm`，之后 gamescope 还要上传该 SHM buffer。`docs/development/mali-venus.md` 自己声明 Pixel 9 Pro / Mali-G715 的原型数字不验证当前集成；并记录 MT6897 Mali-G615 r44p1 的 vendor shader compiler 曾在特定 Venus shader path 崩溃。因此不能把 Venus 当成直接 PanVK 路线，也不能将其原型帧率外推到目标机。

## OPD2407 只读对照

| 条件 | 当前记录 | 判断 |
|---|---|---|
| Android API / SoC | API 36，MT6897 | 高于 PanVK-kbase 路线 API 35 gate；满足静态 OS 条件。 |
| GPU / kbase | Mali-G615 MC6、ID `0xb8a31030`、v11 CSF、uAPI 1.21、原厂 r44p1 | 与 `g615-v11-csf` profile 对齐；与本项目现有 PanVK host-PID 测试设备相同。 |
| Android device node | `ls -lnZ /dev/mali0`：`crw-rw-rw-`、UID 1000/GID 1003、`u:object_r:gpu_device:s0` | DAC 对普通 UID 开放；不能替代 app domain 的实际 open/ioctl 验证。 |
| SELinux | `getenforce` 返回 `Permissive` | 当前没有 enforcing-domain gate；没有更改策略。 |
| DroidDeck runtime / Anland | Stock runtime catalog 指向 Ubuntu；DroidDeck 自己的 Wayland host/KWin wrapper；未发现 Anland backend | 不满足“Debian 13 ext4 + Anland 5.24 + Droidspaces”的直接替换条件。 |
| DroidDeck 性能 | 没有 OPD2407 DroidDeck GPU workload、KWin present 或 end-to-end trace | **NOT RUN / NOT VERIFIED**；不能签收性能或显示验收。 |

范围说明：本轮 ADB 操作限于只读查询，包括 `getprop`、`cmd gpu vkjson`、`ls -lnZ /dev/mali0` 和 `getenforce`。受上轮交办禁止设备访问的范围限制，没有安装 APK、启动 rootfs，也没有以目标 app UID 验证 Mali 访问或提交 workload；因此这里的运行时结论仅来自静态条件和只读查询。本轮没有通过 `adb shell` 直接对 `/dev/mali0` 调用 `open()` 或 kbase ioctl。另一方面，`cmd gpu vkjson` 可能经 Android GPU service 加载 Vulkan runtime；service/runtime 是否因此间接打开 Mali 设备或创建 `VkDevice` 未 trace，不能断言未发生。查询到的 driver/device properties 不是渲染或 workload 验证；也没有读取或写入 DroidDeck app 私有数据、改变设备权限或运行 benchmark。

## 性能与复用判断

PanVK-kbase 比 Venus 更接近本项目的低拷贝目标：guest Vulkan 由 Linux PanVK 直接走 kbase；Android outer compositor 使用厂商 Vulkan driver，并可导入 DMA-BUF/AHardwareBuffer。源码有 AHB/DMA-BUF import 以及 zero-copy/layer presentation 的条件路径，但这些机制是否对 OPD2407 的 KWin desktop buffer 生效、是否零拷贝，仍需目标机 trace 证明。

本项目当前 OPD2407 PanVK offscreen compute A/B 的 GPU timestamp 中位数为 198.8–395.9 µs，Android 原厂为 18.8–20.1 µs，即该 compute bracket 中 PanVK 慢 10.5–21.1 倍；测试不含 CPU fence wait，也不能外推 compositor/present。DroidDeck 配对包 Linux half 的构建 commit 与 Android patch series 不完全等同于本项目当前可复现构建，因此这不是对 DroidDeck binary 的实测结论；但它足以说明不能因 PanVK 能枚举或上屏就默认“接近原生性能”。

建议：

- 不更改本项目当前 Anland 5.24 / Debian 13 验收路线，也不把 stock DroidDeck 当直接替代。
- 将 DroidDeck 保留为独立桌面候选和源码参考，重点借鉴 guest PanVK / Android 原厂 display driver 拆分、Mali kbase DRM render-node stand-in、DMA-BUF/AHB import 与 present/fence 处理。
- 若后续要比较 DroidDeck，先固定配对包 digest 和所有 ICD/runtime 依赖，再在不改变当前 Anland 基线的单独试验中验证普通 app UID 的 kbase open、PanVK workload、KWin accepted present、屏幕像素和端到端 frame/fence latency。不能以枚举 smoke 或 Venus prototype FPS 替代这些门槛。
- DroidDeck 主仓为 GPL-3.0；移植 Android compositor 或 launcher 代码前需单独审查许可证兼容性。
