# 从源码构建 v2

在 Linux 构建机完成软件包和内核交叉编译。Ubuntu rootfs 的组装需要 root，并要求原生 ARM64 或已启用 QEMU AArch64 binfmt 的 x86-64 主机。

## Linux 运行包

把四组构建产物中的 ARM64 或 `all` 运行包放到同一目录。每个构建脚本都以本仓库根为工作目录。

| 运行包 | 源码与入口 |
| --- | --- |
| `mmga-mesa-wayland` | Mesa `9bf1c21d848cc6995240682977302735878c900c` 和本仓库 PanVK 补丁。使用 `scripts/build-panvk-v2.sh` 和 `scripts/package-panvk-v2.sh`。[交叉工具、参数和源码](panvk-v2-source-qualification.md#linux-build) |
| KWin、Xwayland | Ubuntu KWin `4:6.6.7-0ubuntu0.1`、Xwayland `2:24.1.10-1`，叠加 Anland `715e8e08c246d0f1808a39c3d2d27e53d9ea8a30` 的生产端补丁。在 Ubuntu 26.04 ARM64 启用 `deb-src` 并安装这两个源包的构建依赖后，运行 `scripts/build-v2-anland-debs.sh --build "$anland_checkout" build/v2-anland`。[源包校验表](../rootfs/ubuntu2604/anland-sources.sha256) |
| `mmga-vaapi` | [固定的 Mesa 和 Termux:VA 源码](../vaapi/sources.lock)。使用 `vaapi/scripts/build-mesa-candidate.sh` 和 `vaapi/scripts/package-mesa-candidate.sh`。v2.0.0 使用包含 P010 的 `-8`，常规应用默认走 NV12。新设备需要核对 Android daemon 与 Linux VA 包的协议配对。[P010 版本和包校验值](../vaapi/evidence/kubuntu-p010-rootfs-repack-20261202/README.md) |
| `mmga-clvk` 和 `mmga-v2-runtime-checks` | [clvk、clspv、LLVM 与头文件锁](../opencl/sources.lock)。通过 [clvk 构建与打包](../opencl/README.md#打包组装与归档校验2026-11-28) 生成 DSO 和 ICD。将 OpenCL-Headers 的 include 目录和 ARM64 ICD loader 的 `libOpenCL.so.1` 传给 [验收工具打包器](../scripts/package-mmga-v2-runtime-checks.sh)。 |

## 组装 Ubuntu rootfs

将 Ubuntu 官方的 `ubuntu-26.04-server-cloudimg-arm64-root.tar.xz`、`SHA256SUMS` 和 `SHA256SUMS.gpg` 置于同一输入目录，在构建机安装 Ubuntu cloud image 签名 keyring。用当前源码和上方四组运行包构建候选，输出目录须为新目录。[Ubuntu Server cloud image](https://cloud-images.ubuntu.com/releases/26.04/release/)

桌面包表沿用 Goldzxcbug 的 Ubuntu 26.04 KDE 配方，固定上游提交为 `7b37ff3ef24b33fce71a55f68b4c2fe94f289b06`。MMGA 在签名校验后的 Ubuntu Server 底包安装 `kde-plasma-desktop` 和 KDE 软件，接入自己的 Anland、Mali 和媒体运行包。适配代码保留 Goldzxcbug 的 MIT 署名与许可。[上游 KDE 配方](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/7b37ff3ef24b33fce71a55f68b4c2fe94f289b06/scripts/desktops/kde.sh) · [适配代码](../rootfs/ubuntu2604/install-gold-kde.sh) · [MIT 许可原文](../rootfs/opd2407/kde-full/LICENSE-Goldzxcbug)

构建时从带独立签名 keyring 的 Mozilla APT 源安装 ARM64 Firefox 和简体中文语言包。Plasma 默认使用 `zh_CN.UTF-8`，包含 Fcitx5 拼音和 CJK 字体。打包前移除 SSH host key、TLS 默认私钥与证书。容器启动后由发行版服务生成本机所需的 TLS 密钥。[Mozilla APT 配置](../rootfs/ubuntu2604/firefox-apt.sh) · [桌面语言与输入法配置](../rootfs/ubuntu2604/configure-desktop.sh) · [打包前清理](../rootfs/ubuntu2604/configure.sh)

```bash
mkdir -p build
sudo scripts/build-v2-ubuntu-rootfs.sh --release "$ubuntu_input" "$runtime_debs" build/v2-rootfs
(cd build/v2-rootfs && sha256sum --check --strict SHA256SUMS)
```

产物为 `build/v2-rootfs/mmga-ubuntu2604-gold-kde-arm64.tar.gz`。APT 会更新，保留输出中的底包签名、运行包 SHA-256 和最终安装包清单可追溯本次用到的软件版本。预构建镜像的公开再分发授权仍待核实，请在本地构建和导入。

## Android 端

| 产物 | 源码、工具链与输入 |
| --- | --- |
| `mmga_mali_pidns.ko` | 使用 [OPD2407 Kbuild 说明](../kernel/opd2407-mali-pidns/README.md#离线构建) 和 `scripts/build-opd2407-mali-pidns.sh`。准备 OnePlus OSS ARM64 内核源码和 Kbuild 输出、Clang r487747c，以及匹配设备的 BTF、dsext kernel payload 恢复 ELF、原厂 Mali KO。 |
| Anland JNI | 下载 Anland `715e8e08c246d0f1808a39c3d2d27e53d9ea8a30` 的源码 tarball，准备匹配的原版 Anland 5.24 APK。设置 Android SDK 36、Build Tools 36.0.0、NDK r27d 和 CMake，运行 `scripts/build-opd2407-anland-jni.sh "$anland_tar" "$stock_apk" build/v2-anland-jni`。脚本校验原版输入、应用补丁并检查 JNI 导出和 ELF 对齐。[源码校验和工具链](anland-consumer-apk-rebuild-20261130.md) |
| Termux:VA daemon | 使用 [固定提交](../vaapi/sources.lock) 和 `vaapi/scripts/build-daemon.sh`，配合 Android NDK r29-beta1。它和 Linux 侧 VA 包必须支持相同的协议和功能。[构建与 P010 配对](../android/mmga-media/README.md) |

OPD2407 用构建输出中通过校验的 `.ko`、JNI 目录、daemon 及同一 Mesa `.deb` 组装 KernelSU ZIP。其他设备先做 ABI 探测并独立验证其 Android 组件。[其他 Mali 设备](v2-device-install.md#其他-mali-设备)

```bash
scripts/build-mmga-v2-kernelsu.sh "$verified_mali_ko" "$anland_jni_dir" \
    "$termux_va_daemon" "$mesa_deb" build/v2-kernelsu
```

按 [设备安装与验收](mmga-v2-rootfs-release.md) 导入 rootfs、安装 KernelSU 模块并运行验收脚本。设备探测流程见 [驱动匹配与移植](mmga-v2-driver-selection.md)。
