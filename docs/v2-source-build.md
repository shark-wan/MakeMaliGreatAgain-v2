# 从源码构建 v2

在 Linux 构建机完成软件包和内核交叉编译。Ubuntu rootfs 的组装需要 root，并要求原生 ARM64 或已启用 QEMU AArch64 binfmt 的 x86-64 主机。

## Linux 运行包

把四组构建产物中的 ARM64 或 `all` 运行包放到同一目录。每个构建脚本都以本仓库根为工作目录。

| 运行包 | 源码与入口 |
| --- | --- |
| `mmga-mesa-wayland` | Mesa `9bf1c21d848cc6995240682977302735878c900c` 和本仓库 PanVK 补丁。使用 `scripts/build-panvk-v2.sh` 和 `scripts/package-panvk-v2.sh`。[交叉工具、参数和源码](panvk-v2-source-qualification.md#linux-build) |
| KWin、Xwayland | Ubuntu KWin `4:6.6.7-0ubuntu0.1`、Xwayland `2:24.1.10-1`，叠加 Anland `715e8e08c246d0f1808a39c3d2d27e53d9ea8a30` 的生产端补丁。在 Ubuntu 26.04 ARM64 启用 `deb-src` 并安装这两个源包的构建依赖后，运行 `scripts/build-v2-anland-debs.sh --build "$anland_checkout" build/v2-anland`。[源包校验表](../rootfs/ubuntu2604/anland-sources.sha256) |
| `mmga-vaapi` | [固定的 Mesa 和 Termux:VA 源码](../vaapi/sources.lock)。使用 `vaapi/scripts/build-mesa-candidate.sh` 和 `vaapi/scripts/package-mesa-candidate.sh`。发行版使用包含 P010 的 `-8`，常规应用默认走 NV12。[P010 版本和包校验值](../vaapi/evidence/kubuntu-p010-rootfs-repack-20261202/README.md) |
| `mmga-clvk` 和 `mmga-v2-runtime-checks` | [clvk、clspv、LLVM 与头文件锁](../opencl/sources.lock)。通过 [clvk 构建与打包](../opencl/README.md#打包组装与归档校验2026-11-28) 生成 DSO 和 ICD。将 OpenCL-Headers 的 include 目录和 ARM64 ICD loader 的 `libOpenCL.so.1` 传给 [验收工具打包器](../scripts/package-mmga-v2-runtime-checks.sh)。 |

将 Ubuntu 官方的 `ubuntu-26.04-server-cloudimg-arm64-root.tar.xz`、`SHA256SUMS` 和 `SHA256SUMS.gpg` 置于同一输入目录，在构建机安装 Ubuntu cloud image 签名 keyring。构建脚本先校验签名和 tarball 摘要，再安装 Kubuntu 与运行包。发布模式校验 Google ARM64 APT 索引，Chrome 由容器首次联网启动时安装。

```bash
mkdir -p build
sudo scripts/build-v2-ubuntu-rootfs.sh --release "$ubuntu_input" "$runtime_debs" build/v2-rootfs
```

APT 仓库会更新。要复核一次构建的输入，保存构建输出中的底包签名、运行包 SHA-256 和最终安装包清单。

## Android 端

| 产物 | 源码、工具链与输入 |
| --- | --- |
| `mmga_mali_pidns.ko` | 使用 [OPD2407 Kbuild 说明](../kernel/opd2407-mali-pidns/README.md#离线构建) 和 `scripts/build-opd2407-mali-pidns.sh`。准备 OnePlus OSS ARM64 内核源码和 Kbuild 输出、Clang r487747c，以及匹配设备的 BTF、dsext kernel payload 恢复 ELF、原厂 Mali KO。 |
| Anland JNI | 下载 Anland `715e8e08c246d0f1808a39c3d2d27e53d9ea8a30` 的源码 tarball，准备匹配的原版 Anland 5.24 APK。设置 Android SDK 36、Build Tools 36.0.0、NDK r27d 和 CMake，运行 `scripts/build-opd2407-anland-jni.sh "$anland_tar" "$stock_apk" build/v2-anland-jni`。脚本校验原版输入、应用补丁并检查 JNI 导出和 ELF 对齐。[源码校验和工具链](anland-consumer-apk-rebuild-20261130.md) |
| Termux:VA daemon | 使用 [固定提交](../vaapi/sources.lock) 和 `vaapi/scripts/build-daemon.sh`，配合 Android NDK r29-beta1。它和 Linux 侧 VA 包必须支持相同的协议和功能。[构建与 P010 配对](../android/mmga-media/README.md) |

用构建输出中通过校验的 `.ko`、JNI 目录、daemon 及同一 Mesa `.deb` 组装 KernelSU ZIP。

```bash
scripts/build-mmga-v2-kernelsu.sh "$verified_mali_ko" "$anland_jni_dir" \
    "$termux_va_daemon" "$mesa_deb" build/v2-kernelsu
```

按 [设备安装与验收](mmga-v2-rootfs-release.md) 导入 rootfs、安装 KernelSU 模块并运行验收脚本。设备探测流程见 [驱动匹配与移植](mmga-v2-driver-selection.md)。
