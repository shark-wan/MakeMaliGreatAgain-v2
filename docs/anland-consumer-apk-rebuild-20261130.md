# OPD2407 Anland 5.24 consumer APK 字节重建

2026 年 11 月 30 日在 Kubuntu 的独立目录重新构建、对齐并签名
Anland 5.24 Mali consumer。重建 APK 与 OPD2407 交付的
`anland-5.24-buffer-depth.apk` 逐字节一致，SHA-256 为
`7097e05bbbd548eee583b2c14f94855ed202c82c089ee842f79c8770c20efe6d`。
交付校验清单

固定源码为 Anland 5.24 commit `715e8e08c246d0f1808a39c3d2d27e53d9ea8a30`。
按当前仓库的构建脚本应用两份补丁，并生成 `local.properties`，设置
SDK Build Tools 36.0.0、Gradle Android 插件 8.10.1、NDK r27d 和
CMake 4.2.3。用固定归档得到的 412 个文件逐一与原 APK 构建树 `cmp`，
全部一致。该组输入包含 `ae0ecd3` 的 Enforcing DMA-BUF 识别修订。
[源码 commit](https://github.com/SuperTurtleDev/anland/commit/715e8e08c246d0f1808a39c3d2d27e53d9ea8a30) ·
[构建脚本](../scripts/build-anland-buffer-depth-apk.sh) ·
[DMA-BUF 补丁](../patches/anland/0001-consumer-select-pixel-dmabuf.patch) ·
[BufferQueue 补丁](../patches/anland/0003-consumer-buffer-depth-probe.patch)

| 输入或产物 | SHA-256 |
| --- | --- |
| `anland-5.24.tar.gz` | `3f19ce2e5a9ac129e4a1bf972d9c20b09dbe3a5459b2ef5645d96cec583c5dce` |
| `0001-consumer-select-pixel-dmabuf.patch` | `c19bac362397f8ac74c67782e548a1fd068ba7f8e5f1caac8c1cfbdd0ab983d5` |
| `0003-consumer-buffer-depth-probe.patch` | `bb250d6d82414750de97004ee78ca85578b98346684af9f8c1729998eccde52a` |
| `build-anland-buffer-depth-apk.sh` | `818fca13e9b94ae4f0f7b80d187dc9ddad6ae2b25abf3a9b2965e0b7742fe2bc` |
| `zipalign -P 16 -f 4` 生成的 `aligned.apk` | `798591ace2e3f7c2ad587bf64035808af2fb4dde997b36ee33525cdc2e58c629` |
| APK 签名证书 | `8fbe0c65a0ea6d6acb2b5e8ec8b0f76d564f4a4ad017247a0e5ab71acadad4ca` |

重建使用 OpenJDK 17、Gradle 8.11.1、CMake 4.2.3、Ninja 1.13.2、
Android SDK 36、NDK 27.3.13750724。清除独立源码副本的 Gradle/CMake
对象与缓存后，使用 bubblewrap 将副本暂时挂载为原构建目录。
相同绝对路径使本地 JNI ELF build ID 一致。离线 Gradle 重跑 44/44
任务，随后用相同本地 Android Debug 证书重签。对齐 APK 和最终 APK
都通过 `cmp`。复现完全相同的最终签名需要本机原签名密钥。

在原 Kubuntu 工作区复核时，可使用下面的命令。固定源码归档保存在交付包
的 `rebuild-inputs/anland-consumer/`。原构建目录是 Gradle 的逻辑路径，
实际生成的文件写入独立副本。

```bash
set -euo pipefail
original=$PWD/build/opd2407-anland-enforcing/work.orWRK3ht
out=$(mktemp -d "$PWD/build/anland-consumer-rebuild.XXXXXXXX")
stage=$out/staged-work
relative=anland/consumers/anland_v5/android_consumer
project=$stage/$relative
cp -a -- "$original" "$stage"
for generated in "$project/.gradle" "$project/.kotlin" "$project/build" \
        "$project/app/.cxx" "$project/app/build"; do
    if [ -d "$generated" ]; then find "$generated" -depth -delete; fi
done

jdk=/usr/lib/jvm/java-17-openjdk-amd64
sdk=/usr/lib/android-sdk
ndk=$HOME/.cache/mmga-display-vkcube/android-ndk-r27d
cmake=$HOME/.cache/mmga-kubuntu-toolchain/root/usr
tools=$sdk/build-tools/36.0.0
bwrap --ro-bind / / --bind "$stage" "$original" --bind "$HOME/.gradle" "$HOME/.gradle" \
    --tmpfs /tmp --dev /dev --proc /proc --chdir "$original/$relative" \
    --setenv JAVA_HOME "$jdk" --setenv ANDROID_HOME "$sdk" --setenv ANDROID_SDK_ROOT "$sdk" \
    --setenv ANDROID_NDK_HOME "$ndk" --setenv CMAKE_POLICY_VERSION_MINIMUM 3.5 \
    --setenv LD_LIBRARY_PATH "$cmake/lib/x86_64-linux-gnu" \
    /bin/bash ./gradlew --offline --no-daemon :app:assemblePlainRelease -x :app:lintVitalPlainRelease

unsigned=$project/app/build/outputs/apk/plain/release/app-plain-release-unsigned.apk
"$tools/zipalign" -P 16 -f 4 "$unsigned" "$out/aligned.apk"
cmp "$out/aligned.apk" "$original/aligned.apk"
JAVA_HOME=$jdk "$tools/apksigner" sign --ks "$HOME/.android/debug.keystore" \
    --ks-key-alias androiddebugkey --ks-pass pass:android --key-pass pass:android \
    --out "$out/rebuilt.apk" "$out/aligned.apk"
cmp "$out/rebuilt.apk" build/opd2407-kde-delivery/anland-5.24-buffer-depth.apk
```
