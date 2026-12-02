# OPD2407 Anland display daemon 溯源与重建

2026 年 11 月 30 日，Kubuntu 从 Anland commit
`d6aa6bb852f63bf287bf10521976ad1ffed205a8` 的源码重新构建 Android
`display_daemon`。重建 ELF 与 OPD2407 交付的 `display-daemon`
逐字节一致，均为 43,272 字节，Build ID 为
`d3d3fb8e4e46caa99ec3bb352d3b7150aadb42d7`。
[Anland 源码 commit](https://github.com/SuperTurtleDev/anland/commit/d6aa6bb852f63bf287bf10521976ad1ffed205a8) ·
交付校验清单

源码归档内的 `magisk_module/display_daemon` 可直接恢复交付文件，其
SHA-256 与独立重建一致。本机邻仓 `MaliBridge-AnlandNext-OnePlusPad`
commit `355253b3a1d43852e704cec08c48437a41106815` 的
`参考项目/anland-legacy/magisk_module/display_daemon` 也包含同一 ELF，
Git blob 为 `9141ed36423808eb746f15cab6758cea3758621b`。同目录的
`anland-legacy.zip` 来自 `d60a2a5b977f7f66476a8f2ac476eb7a16c8d65f`，
保留同一 ELF，其源码已经拆分 daemon 逻辑。交付 Anland 5.24 consumer
APK 与 KWin backend 的源码 pin 见各自记录。
[官方树内的 ELF](https://github.com/SuperTurtleDev/anland/blob/d6aa6bb852f63bf287bf10521976ad1ffed205a8/magisk_module/display_daemon) ·
Consumer 构建 ·
[KWin 构建](anland-display-validation.md)

| 输入或产物 | SHA-256 |
| --- | --- |
| `anland-d6aa6bb852f63bf287bf10521976ad1ffed205a8.tar.gz` | `850a5e79698be0462a81ffa0f7c2023f60452a405c93f6716b1cf5abe2b1aa6b` |
| `android-ndk-r29-beta1-linux.zip` | `0bbaf4d0632152dcdcf3d0a5d385c760949898c88488375b18971dd669094388` |
| `daemon/daemon.c` | `e84f08b3fa84b79a838cf65cc6315f501f5a07fb239b606d4e355c3b3145dfd4` |
| `common/socket_utils.c` | `805b4d91354916696483b8b23f0c9a5bf9a9849933d013ee16a2bfcd9b544a9a` |
| `common/socket_utils.h` | `a5413440c2b8160bcb68fa4900d8d73446170d8a184d60f92ef517bf03b1a19b` |
| `common/protocol.h` | `60c4796171f26e74442db80275e5f56619983a3a76ff61ab3f61039c47291d92` |
| `build_daemon_android.sh` | `084bce7ec8324f6a533bbb27a78ef3610497510807755748477959d0f6fdfc47` |
| `CMakeLists.txt` | `7c208a6777e1aa40fa9b5c8ee6cf868013dfafbfd7ddd5fbc7c24b58ef6def19` |
| 邻仓 `anland-legacy.zip` | `89f3454b1aa1ef61001a79f80ab3520539344faaf95c6949b1f887ca4a719ef6` |
| 重建和交付 `display-daemon` | `269db819779b3caec8f296b350078ea0127c33c93d56d31e83c3d76140e92c43` |

交付 ELF 的 `.note.android.ident` 对应 Android API 30、NDK
`29.0.13113456-beta1`。`.comment` 记录 Clang/LLD 20.0.0，LLVM commit
`b718bcaf8c198c82f3021447d943401e3ab5bd54`。DWARF 中 `main`、
`handle_client_data`、`send_fds` 和 `recv_fds` 的定义行分别为 252、
132、10 和 38，与固定源码一致。在普通临时路径的初次构建中，去掉两份
ELF 的调试节与 build ID 后 `cmp` 通过。路径改写 `-fdebug-prefix-map`
仍留下 `.debug_line` 路径差异。保持原始源码和 NDK 目录布局的私有挂载
使四组数据全部一致，包括 DWARF、ELF build ID、段内容与最终 SHA-256。

## 在独立目录复核

本机交付目录的 `rebuild-inputs/anland-display-daemon/` 保留固定源码归档。
下列命令从仓库根目录运行，使用 bubblewrap 0.11.1、GNU Make 4.4.1 和
本机缓存的 Kubuntu CMake 4.2.3。上游脚本启用 `arm64-v8a`、Android API
30 和 Release。bubblewrap 只在构建进程看到的 `/home` 内挂载工作目录，
原路径用于重建 ELF 调试记录。
[上游构建脚本](https://github.com/SuperTurtleDev/anland/blob/d6aa6bb852f63bf287bf10521976ad1ffed205a8/build_daemon_android.sh)

```bash
set -euo pipefail
delivery=$PWD/build/opd2407-kde-delivery
work=$(mktemp -d "$PWD/build/display-daemon-rebuild.XXXXXXXX")
rev=d6aa6bb852f63bf287bf10521976ad1ffed205a8
archive=$delivery/rebuild-inputs/anland-display-daemon/anland-$rev.tar.gz
ndk_zip=$work/android-ndk-r29-beta1-linux.zip
toolchain=$HOME/.cache/mmga-kubuntu-toolchain/root/usr

curl -fL https://dl.google.com/android/repository/android-ndk-r29-beta1-linux.zip \
    -o "$ndk_zip"
printf '%s  %s\n' \
    850a5e79698be0462a81ffa0f7c2023f60452a405c93f6716b1cf5abe2b1aa6b "$archive" \
    0bbaf4d0632152dcdcf3d0a5d385c760949898c88488375b18971dd669094388 "$ndk_zip" |
    sha256sum --check --strict

layout=$work/layout
source=$layout/anlandkwin/consumer
ndk_location=$layout/linuxvm/build_tools/android-sdk/ndk
mkdir -p "$source" "$ndk_location"
tar -xzf "$archive" --strip-components=1 -C "$source"
unzip -q "$ndk_zip" -d "$work"
ln -s "$work/android-ndk-r29-beta1" "$ndk_location/29.0.13113456"
cmp "$source/magisk_module/display_daemon" "$delivery/display-daemon"

bwrap --ro-bind / / --tmpfs /home --ro-bind "$HOME" "$HOME" \
    --bind "$layout" /home/wyb --tmpfs /tmp --dev /dev --proc /proc \
    --chdir /home/wyb/anlandkwin/consumer \
    --setenv PATH "$toolchain/bin:$PATH" \
    --setenv LD_LIBRARY_PATH "$toolchain/lib/x86_64-linux-gnu" \
    --setenv NDK_DIR /home/wyb/linuxvm/build_tools/android-sdk/ndk/29.0.13113456 \
    /bin/bash /home/wyb/anlandkwin/consumer/build_daemon_android.sh

rebuilt=$source/build_daemon_android/display_daemon
sha256sum "$rebuilt" "$delivery/display-daemon"
cmp "$rebuilt" "$delivery/display-daemon"
```
