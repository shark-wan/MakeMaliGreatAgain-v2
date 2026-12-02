# Anland 5.24 Droidspaces 面板 APK

面板候选 `anland-5.24-mmga-panel.apk` 使用 `com.anland.consumer`、versionCode `447`、versionName `5.24-715e8e0-mmga-panel`，同时包含 Mali DMA-BUF 修复和 BufferQueue 深度补丁。Droidspaces v7.2.0 向公开的 `com.anland.consumer.SecondaryActivity` 传入 `socket_path` 和 `window_name`。对 APK 解包并反汇编 DEX 后，确认 `SecondaryActivity` 继承 `MainActivity`，其继承的 `onCreate()` 读取两项 extras，并在没有 `mmga_buffer_extra` 时将值 `1` 传给 `Native(int)`。显示队列使用 `min_undequeued + 1` 个缓冲区。显式深度 `1` 或 `2` 仍可用于对照。 [面板契约](droidspaces-panel-kde-reference-audit-20261130.md) · [Anland 5.24 源码](https://github.com/SuperTurtleDev/anland/commit/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30) · [Mali 补丁](../patches/anland/0001-consumer-select-pixel-dmabuf.patch) · [BufferQueue 补丁](../patches/anland/0003-consumer-buffer-depth-probe.patch)

| 输入或产物 | SHA-256 |
| --- | --- |
| `anland-5.24.tar.gz` | `3f19ce2e5a9ac129e4a1bf972d9c20b09dbe3a5459b2ef5645d96cec583c5dce` |
| `anland-5.24-mmga-panel.apk` | `1b3f92daba4ab7e3c21bef72d666e37ec9937def846798a17c8daded05d5a1fb` |
| MMGA 本机签名证书 | `8fbe0c65a0ea6d6acb2b5e8ec8b0f76d564f4a4ad017247a0e5ab71acadad4ca` |
| 上游 `Anland-v5.24.apk` | `b28078d39d93e7a24104c7cba2e97b2bfc0936ace622f44bb782f7b1eb525720` |
| 上游 5.24 APK 签名证书 | `3b9380fbab2f26dd9ef2ad314bf0b85484ddc0145ed128803971b93347a2f281` |

上游 `Anland-v5.24.apk` 的 versionCode 为 `446`。Android 对同一包名的升级检查签名证书，已安装上游证书版本的设备需先卸载该包才能安装 MMGA 候选。卸载会删除该应用在相应 Android 用户下的数据。KernelSU 对面板候选的 root 授权应在安装后核对。 [Anland 5.24 Release](https://github.com/SuperTurtleDev/anland/releases/tag/5.24) · [Droidspaces v7.2.0 的 root 授权要求](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Documentation/Anland.md#step-2-install-the-anland-app)

## 在 Kubuntu 复建并核对

使用 OpenJDK 17、Gradle 8.11.1、AGP 8.10.1、CMake 4.2.3、Android SDK 36 及 NDK `27.3.13750724`。构建采用与 BufferQueue 探针相同的本机证书。Gradle 使用本地缓存离线构建，44 个任务全部执行完成。构建脚本检查 APK 签名、16 KiB zipalign、安装包名和 `SecondaryActivity` 的 `android:exported=true`。脚本写出 `gradle.log`、`badging.txt`、`manifest.txt`、`signature.txt` 和 `SHA256SUMS`。APK 哈希记录本次产物，源码和工具的绝对路径会影响 JNI ELF build ID。逐字节重建须保留原构建路径及签名密钥。 [构建脚本](../scripts/build-anland-buffer-depth-apk.sh) · [原 BufferQueue APK 重建和路径验证](anland-consumer-apk-rebuild-20261130.md)

```bash
set -euo pipefail
archive=$PWD/build/opd2407-kde-delivery/rebuild-inputs/anland-consumer/anland-5.24.tar.gz
printf '%s  %s\n' 3f19ce2e5a9ac129e4a1bf972d9c20b09dbe3a5459b2ef5645d96cec583c5dce "$archive" |
    sha256sum --check --strict
work=$(mktemp -d)
mkdir "$work/source"
tar -xzf "$archive" --strip-components=1 -C "$work/source"

cmake=$HOME/.cache/mmga-kubuntu-toolchain/root/usr
JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 \
ANDROID_SDK_ROOT=/usr/lib/android-sdk \
ANDROID_NDK_HOME="$HOME/.cache/mmga-display-vkcube/android-ndk-r27d" \
ANDROID_CMAKE_HOME="$cmake" \
LD_LIBRARY_PATH="$cmake/lib/x86_64-linux-gnu" \
    scripts/build-anland-buffer-depth-apk.sh --droidspaces-panel "$work/source" "$work/panel"
(cd "$work/panel" && sha256sum --check --strict SHA256SUMS)
```
