# MMGA v2 设备准备与刷入

MMGA v2 的刷入指在 KernelSU Manager 安装模块 ZIP，并在 Droidspaces 导入 Linux rootfs。设备的启动镜像和 KernelSU 由设备维护者按其机型准备。只有 OPD2407 的指定固件组合通过了整套实机验证。

## 开始前

1. 准备可在本机型上恢复的原厂启动镜像、用户数据备份和可用的 USB ADB。用 `adb devices` 找到设备序列号并赋给构建机 shell 的 `serial`。用 `adb -s "$serial" shell su -c id` 确认能取得 UID 0。如果 ADB 本身已是 root，可执行 `adb -s "$serial" shell id`。
2. 安装与当前 Android 内核匹配的 KernelSU、Droidspaces 和原版 Anland 5.24。先用现有容器确认 Droidspaces 和 Anland 能启动，保留其数据和导入配置。
3. 把模块与本地构建的 rootfs 放在 Android 可选取的目录，分别按照 Release 和构建输出的 `SHA256SUMS` 校验。为新容器准备至少 16 GiB 的稀疏 ext4 容量。旧版预构建 rootfs 已撤回。[当前构建步骤](v2-source-build.md#组装-ubuntu-rootfs)

## OPD2407 刷入

1. 用 [OPD2407 配置](mmga-v2-driver-selection.md#opd2407-kbase-pid-namespace-adapter) 核对固件、Kbase 模块、Android 内核和 Anland APK。如果更换固件，先重新跑能力探测。
2. 从 [v2.0.0 Release](https://github.com/shark-wan/MakeMaliGreatAgain-v2/releases/tag/v2.0.0) 下载 `mmga-opd2407-kernelsu-v2.0.0.zip` 及 `SHA256SUMS`，或[从源码构建](v2-source-build.md#android-端)。在 KernelSU Manager 禁用或卸载旧 MMGA 模块，按提示重启使旧模块设置生效。确认原版 Anland 5.24 APK 仍安装，再安装已校验的新 ZIP 并重启 Android。集成 ZIP 有自己的 Kbase、Anland 和 MediaCodec 服务。
3. 在 Droidspaces 新建名为 `mmga-v2` 的容器，选择已校验的 `mmga-ubuntu2604-gold-kde-arm64.tar.gz`。确认主机网络、IPv6、DNS `8.8.8.8`、Android 存储、硬件访问、Anland 和 Full 权限，选 16 GiB 或以上的稀疏 ext4 镜像。首次可暂时取消预设的开机自启。
4. 手动启动容器并打开 Anland，进入 Plasma 后修改默认密码。检查简体中文、Fcitx5 拼音和 Firefox，再运行联合验收核对图形、OpenCL 和 MediaCodec。最后启用开机自启并重启确认桌面可用。[导入界面和验收](mmga-v2-rootfs-release.md)

```bash
mkdir -p build
scripts/test-mmga-v2.sh --serial "$serial" mmga-v2 build/opd2407-acceptance
```

遇到黑屏或启动失败时，在 KernelSU Manager 禁用新模块并重启，停止新容器并重新启动先前的容器。Android 无法进入系统时，按设备和 KernelSU 版本的恢复流程操作。[KernelSU 模块恢复](https://kernelsu.org/guide/rescue-from-bootloop.html)

## 其他 Mali 设备

1. 在刷入任何 MMGA 模块前，从 Linux 构建机用 root ADB 运行只读的 Android 探测。它记录 Mali product/variant、JM 或 CSF、Kbase UAPI、页大小、内核和 Anland 信息。可先不提供 Mesa 包，随后带 `--mesa-deb "$mesa_deb"` 重跑到新的输出目录以核对匹配。

   ```bash
   mkdir -p build
   scripts/test-mmga-v2.sh --serial "$serial" --host-only build/mali-host
   scripts/test-mmga-v2.sh --serial "$serial" --mesa-deb "$mesa_deb" \
     --host-only build/mali-mesa-match
   ```

2. 对照 [GPU 与 Kbase 支持表](mmga-v2-driver-selection.md#porting-to-another-mali-device) 检查架构、product/variant、提交接口和页大小。驱动目录目前只验收了 OPD2407。新设备即使出现在 Mesa 型号表，也要先在独立 Linux 测试容器里用普通用户通过 Vulkan 设备枚举、离屏渲染、计算回读和 Wayland 上屏，然后再登记其 Mesa 构建。
3. 先测试原厂 Kbase 能否在 Droidspaces 的 PID namespace 内建立 GPU context。若创建失败并确认是 PID namespace 兼容问题，从该设备的内核源码、Kbuild 输出、BTF 和原厂模块构建并验证设备专属适配。OPD2407 集成 ZIP 的内核模块、ColorOS 刷新策略和 JNI 条件只适用于已验收组合。Anland 和 MediaCodec 各自单测，先验证 APK/JNI 和画面，再测硬解、硬编与音频。
4. 用设备对应的 Mesa 包、Anland 生产端和运行包[构建 Ubuntu rootfs](v2-source-build.md)，再用设备适配产物组装 KernelSU ZIP。把已校验的 ZIP 和 rootfs 传到 Android，在 KernelSU Manager 安装 ZIP 后重启。确认能力报告匹配当前设备，再在 Droidspaces 新建独立测试容器，选择至少 16 GiB 的稀疏 ext4 存储。MediaCodec 模块的目标容器名须与导入名称一致。
5. 保持 SELinux Enforcing，手动启动测试容器并按移植验收顺序分项验证，通过后再打开自启动。整套验收脚本包含 OPD2407 模块检查，其他机型先用 `--host-only` 并记录独立测试结果。[移植验收顺序](mmga-v2-driver-selection.md#porting-to-another-mali-device)

GPU SKU 或内核 ABI 无法确认时，保留探测结果并停在安装前。提交移植结果时可提供设备型号、固件版本、GPU ID、Kbase UAPI、页大小及测试输出，移除设备序列号和个人路径。
