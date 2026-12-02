# OPD2407 rootfs 打包与复核

2026-11-30 验收使用 Debian 13 ARM64 的 OPD2407 KDE 归档。Kubuntu 从已验证的 `.tar.zst` 可重新生成字节一致的 Droidspaces `.tar.gz` 导入包。

## GitHub Actions 构建

在仓库的默认分支手动运行 `Build OPD2407 Debian 13 rootfs`，默认配置为 `panel`。Actions 在原生 ARM64 runner 下载 `rootfs-inputs-20261130` 的 VA6 归档及 Debian APT 归档，按照仓库里的 SHA-256 固定输入。Debian 安装过程使用本地签名索引和软件包，并运行在独立网络命名空间。KWin、Mesa PanVK/Zink、Wayland、clvk 和 VA-API 使用已验收的 ARM64 二进制。构建校验 916 项 Debian 软件包状态和关键运行时文件，然后发布 Droidspaces 可直接导入的 `.tar.gz` 与 `SHA256SUMS`。`panel` 配置还打包并校验开机启动 Plasma 的 systemd 服务和启动脚本。Actions 保留校验日志和软件包清单。[工作流](../.github/workflows/opd2407-rootfs.yml) · [构建入口](../scripts/build-opd2407-rootfs-release.sh)

`panel` 从首个面板 Release `rootfs-panel-46339656770-1` 下载已实测的 Anland APK 和临时 Mali KO。工作流核对仓库锁定的 SHA-256，通过后将两个附件和 `SHA256SUMS.host` 一起发布。`base` 发布 `.tar.gz` 和 `SHA256SUMS`。面板宿主工件来源 · [宿主工件 SHA-256 锁](../rootfs/opd2407/panel-host.sha256) · [面板导入与 KO 适用条件](opd2407-droidspaces-panel-import.md)

```bash
repo=<GitHub repository with the original v1 build inputs>
profile=panel
gh workflow run opd2407-rootfs.yml --repo "$repo" -f profile="$profile"
gh run list --repo "$repo" --workflow opd2407-rootfs.yml
```

完成后打开对应的 Actions run，使用 Summary 中的 Release 入口下载。也可用 run ID 查询结果，再按 Release 标签下载和复核。`attempt` 在重新运行时递增。

```bash
attempt=$(gh api "repos/$repo/actions/runs/$run_id" --jq '.run_attempt')
patterns=(--pattern '*.tar.gz' --pattern SHA256SUMS)
if [[ $profile == panel ]]; then
    patterns+=(--pattern anland-5.24-mmga-panel.apk --pattern mmga_mali_pidns.ko --pattern SHA256SUMS.host)
fi
gh release download "rootfs-$profile-$run_id-$attempt" --repo "$repo" \
    "${patterns[@]}"
sha256sum --check --strict SHA256SUMS
if [[ $profile == panel ]]; then
    sha256sum --check --strict SHA256SUMS.host
fi
```

需要在 Kubuntu 本地运行同一构建入口时，使用能执行 ARM64 `chroot` 的 Debian 客机，准备 GNU tar、zstd、systemd 工具和目标架构 C 工具链。下例使用 x86_64 Debian 客机和注册到 `binfmt_misc` 的 QEMU AArch64。

```bash
inputs=$PWD/build/opd2407-kde-delivery/rebuild-inputs
output=$(mktemp -d "$PWD/build/opd2407-actions-replay.XXXXXXXX")
sudo env CC=aarch64-linux-gnu-gcc NM=aarch64-linux-gnu-nm \
    READELF=aarch64-linux-gnu-readelf \
    scripts/build-opd2407-rootfs-release.sh base "$inputs" "$output"
```

2026-11-30 在 Kubuntu 的 Debian 13 KVM 客机离线复跑 `base`，成功安装锁定的 29 个新增包，916 项已安装软件包和锁文件逐行一致。导入归档通过严格验证器和 `SHA256SUMS` 复核，本轮 SHA-256 为 `594bf2c203e561ca674b7ae9fc885e10adb175e27d1d2b08e10e6c67f4694fa9`。APT 本次运行产生的日志等元数据会影响归档哈希。

## 归档来源

| 归档 | SHA-256 |
| --- | --- |
| KDE + clvk `-3` | `d824f87f435588ff8d5c854383834215d30f53ad082c7c3505eb40c184e0e6bb` |
| KDE + VA-API `-6` | `82d51166c92ece18c11f565a88c06ab36c7c2534c45feac5ff2c2c5e68195060` |
| Debian KDE 桌面中间包 `mmga-rootfs-debian13-kde-arm64.tar.zst` | `bdb7e3ed837ddb94b48142241677b5d51c79c4360291590f98bc984486051daf` |
| OPD2407 `mmga-opd2407-debian13-kde-arm64.tar.zst` | `af53ad2d5d6f60afcdc178e7f6ba1ff0e188876053fe142cec3dfbabc75372fd` |
| OPD2407 `mmga-opd2407-debian13-kde-arm64.tar.gz` | `b371f978628a59722fb02dd3ff708fd3b4118ff6c35d3568cdd5a169ea44a852` |
| 两个 OPD2407 归档的未压缩 tar 流 | `c22d527b5539cacbdbe113bd5af763deddf064814484a8c19b9bb18b83993a83` |

VA-API `-6` 从 KDE + clvk `-3` 升级包得到。桌面中间包加入 Debian 的 Chromium、Firefox ESR、FFmpeg、MPV 等软件。OPD2407 步骤将已预置软件的中间包重新打包，设置 `mmga` 的 UID/GID 9000、共享目录补充组 1023，并启用 MediaTek DRM `card0` 服务。八项应用的版本和架构见包清单。VA6 来源 · [应用版本](../evidence/opd2407-droidspaces-import-20261130/packages.tsv)

从仓库根目录设置以下变量。后文的交付归档和工作目录均使用它们。

```bash
set -euo pipefail
delivery=$PWD/build/opd2407-kde-delivery
work=$(mktemp -d "$PWD/build/opd2407-packaging.XXXXXXXX")
manifest=$PWD/evidence/opd2407-droidspaces-import-20261130/SHA256SUMS
zst_sha=af53ad2d5d6f60afcdc178e7f6ba1ff0e188876053fe142cec3dfbabc75372fd
gz_sha=b371f978628a59722fb02dd3ff708fd3b4118ff6c35d3568cdd5a169ea44a852
```

拿到完整交付目录时，运行全量校验。清单覆盖安装归档、软件包清单、Anland consumer APK、display daemon、Termux:VA daemon、Firefox queue-depth 2 构建和验收输入包。交付校验清单

```bash
(cd "$delivery" && sha256sum --check --strict "$manifest")
```

## 软件包来源与本机保留的输入

交付归档内的 `/var/lib/dpkg/status` 包含 916 个已安装包，其中 797 个为 `arm64`、119 个为 `all`。桌面中间包和最终 OPD2407 的 dpkg 状态文件逐字节一致。VA6 已安装 887 个包。APT 事务增加 29 个包，包含八项应用及 21 项依赖，未升级或删除已有包。保留的下载记录来自生成桌面中间包的那一轮。[完整安装清单](../evidence/opd2407-droidspaces-import-20261130/packaging/installed-packages.tsv) · [APT 新增清单](../evidence/opd2407-droidspaces-import-20261130/packaging/desktop-apt-packages.tsv) · APT 事务 · 仓库与版本

本机交付目录的 `rebuild-inputs/` 保留了 KDE + clvk `-3`、VA-API `-6` 两级 rootfs 和实际使用的 clvk、Mesa/Wayland、VA-API 三个项目 `.deb`。仓库中的保留清单可独立校验这些文件。该目录另外保留了五个来自早期 Debian 构建的同版本 `.deb`，其包内文件 MD5 清单与交付 rootfs 的 dpkg 记录一致。它们的 SHA-256 对应本机保留副本。项目的 Mesa/Wayland 有两个相同版本的构建，选用副本的包内 MD5 清单与目标一致，另一副本的清单不同。[保留文件 SHA-256](../evidence/opd2407-droidspaces-import-20261130/packaging/rebuild-inputs.sha256)

从交付归档复核包清单只需 GNU tar、zstd 和 dpkg-query。以下操作只提取 dpkg 状态文件和 APT 事务日志，可以在 Kubuntu 无 root、无网络运行。

```bash
packaging=$PWD/evidence/opd2407-droidspaces-import-20261130/packaging
(cd "$packaging" && sha256sum --check --strict SHA256SUMS)
(cd "$delivery/rebuild-inputs" && sha256sum --check --strict "$packaging/rebuild-inputs.sha256")
mkdir "$work/package-state"
tar --zstd -xf "$delivery/mmga-opd2407-debian13-kde-arm64.tar.zst" \
    -C "$work/package-state" ./var/lib/dpkg/status ./var/log/apt/history.log
LC_ALL=C dpkg-query --admindir="$work/package-state/var/lib/dpkg" -W \
    -f='${Package}\t${Version}\t${Architecture}\t${Status}\n' |
    awk -F '\t' '$4 == "install ok installed"' |
    LC_ALL=C sort > "$work/installed-packages.tsv"
cmp "$work/installed-packages.tsv" "$packaging/installed-packages.tsv"
cmp "$work/package-state/var/log/apt/history.log" "$packaging/apt-history.log"
```

原事务在打包前清除了下载缓存和索引。验收期间从 Debian 官方镜像取回了 `trixie`、`trixie-updates` 和 `trixie-security` 的签名 `InRelease` 与三个 ARM64 `Packages.xz`。索引日期早于事务开始时间，文件大小与原 APT 下载日志匹配。用固定 VA6 归档中的 Debian 密钥环验证签名，再用签名内容中的 SHA-256 验证索引。保留的 29 个 `.deb` 逐个匹配签名索引中的套件、名称、版本、架构、字节数与 SHA-256。29 个包的文件 MD5 清单也逐个与交付 rootfs 的 dpkg 记录字节一致。[索引来源](../evidence/opd2407-droidspaces-import-20261130/packaging/debian-apt-indexes.tsv) · [Debian 包锁](../evidence/opd2407-droidspaces-import-20261130/packaging/debian-desktop-debs.tsv)

本机 `rebuild-inputs/mmga-opd2407-apt-inputs.tar.zst` 保存了两个可供 APT 使用的本地归档树、三个签名索引和验证密钥环。外层 SHA-256 在 `rebuild-inputs.sha256`，解包后 36 个文件用 `debian-apt.sha256` 复核。[解包校验清单](../evidence/opd2407-droidspaces-import-20261130/packaging/debian-apt.sha256)

## Android 宿主组件

交付的 `display-daemon` 和 `termux-va` 都在 Kubuntu 从锁定源码和工具链独立重建，并通过完整 ELF 的字节比对。Anland consumer 离线重编译并使用同一本机签名证书重新签出，与交付 APK 逐字节一致。Anland 的固定源码归档保存在 `rebuild-inputs/anland-display-daemon/` 和 `rebuild-inputs/anland-consumer/`，各目录含独立 SHA-256 清单。[display-daemon 重建](anland-display-daemon-rebuild-20261130.md) · Termux:VA 重建 · [Anland APK 重建](anland-consumer-apk-rebuild-20261130.md)

## 重新生成导入包

Kubuntu 需要 Bash、GNU coreutils、zstd 和 gzip。本机使用 zstd 1.5.7 和 gzip 1.14 复核。脚本使用 `gzip -n -1`，逐一比较源和目标解压后的 tar 流。用上节的变量执行，输出写入独立目录。[导入打包脚本](../scripts/package-droidspaces-import.sh)

```bash
app_archive=$work/mmga-opd2407-debian13-kde-arm64.tar.gz
scripts/package-droidspaces-import.sh \
    "$delivery/mmga-opd2407-debian13-kde-arm64.tar.zst" "$app_archive" "$zst_sha"
printf '%s  %s\n' "$gz_sha" "$app_archive" | sha256sum --check --strict
```

面板版只需传入 `--panel`。脚本把 [OPD2407 导入预设](../rootfs/opd2407/container.config) 写成首个 USTAR 成员，再逐字节核对后续的解压数据与原 tar 流一致。也可直接传入已验收的旧 `.tar.gz` 生成带预设的新包。Droidspaces 7.2.0 从压缩文件的前 64 KiB 读取该成员，在导入向导填好网络与设备选项，并要求用户在推荐配置页查看后继续导入。 [读取实现](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/util/RootfsConfig.kt#L13-L47) · [导入向导](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/ui/viewmodel/ContainerInstallationViewModel.kt#L63-L88)

## 从 VA6 归档重新打包

本次在 Kubuntu 的 Debian 13 KVM 客机执行打包和校验。需要 root、GNU tar（支持 PAX、ACL 和 xattr）、zstd、Debian 的 dpkg/APT 和 systemd 工具，以及运行 ARM64 `chroot` 的环境。x86_64 客机使用注册到 `binfmt_misc` 的 QEMU AArch64。

从仓库根目录设置本文开头的变量。用固定 VA6、签名索引和 29 个软件包离线安装桌面软件，并应用 OPD2407 配置。脚本用 `unshare --net` 在独立网络命名空间执行 APT，仍验证本地 `InRelease` 的签名和软件包哈希。该步骤生成的 APT 日志、安装时间等元数据随本次构建记录。

```bash
packaging=$PWD/evidence/opd2407-droidspaces-import-20261130/packaging
apt_inputs=$work/apt-inputs
apt_archive=mmga-opd2407-apt-inputs.tar.zst
apt_sha=$(awk -v file="$apt_archive" '$2 == file {print $1}' "$packaging/rebuild-inputs.sha256")
va6=$delivery/rebuild-inputs/mmga-kde-va6-debian13-arm64.tar.zst
va6_sha=82d51166c92ece18c11f565a88c06ab36c7c2534c45feac5ff2c2c5e68195060
opd2407=$work/mmga-opd2407-debian13-kde-arm64.tar.zst
printf '%s  %s\n' "$apt_sha" "$delivery/rebuild-inputs/$apt_archive" | sha256sum --check --strict
mkdir "$apt_inputs"
tar --zstd -xf "$delivery/rebuild-inputs/$apt_archive" -C "$apt_inputs"
(cd "$apt_inputs" && sha256sum --check --strict "$packaging/debian-apt.sha256")
sudo scripts/add-rootfs-desktop-apps.sh --opd2407 --apt-inputs "$apt_inputs" "$va6" "$va6_sha" "$opd2407"
```

也可用固定的桌面中间包完成 OPD2407 步骤。该中间包已经安装桌面软件。

```bash
desktop=$delivery/mmga-rootfs-debian13-kde-arm64.tar.zst
desktop_sha=bdb7e3ed837ddb94b48142241677b5d51c79c4360291590f98bc984486051daf
opd2407=$work/mmga-opd2407-from-desktop.tar.zst
sudo scripts/add-rootfs-desktop-apps.sh --opd2407 "$desktop" "$desktop_sha" "$opd2407"
```

两条命令均校验 KWin、PanVK、EGL、Wayland、clvk、VA-API DSO 及 Plasma 启动器，输出安装的应用版本。KVM 离线重打包的 916 个软件包状态与原交付归档逐字节一致，新生成的 OPD2407 归档通过严格验证器。需要逐字节生成验收用 `.tar.gz` 时使用固定交付 `.tar.zst`。全源码归档的字节级重建还需固定整个 Debian base、交叉工具链和所有生成文件的 tar 元数据。离线复测 · [桌面打包脚本](../scripts/add-rootfs-desktop-apps.sh)

## 独立复核两个交付归档

验证器需要 root、可执行 ARM64 `chroot` 的环境、目标架构 C 编译器和 binutils。下面是 x86_64 上的参数。原生 ARM64 环境可使用 `gcc`、`nm` 和 `readelf`。两个归档分别解包到新目录。

```bash
verify_archive() {
    sudo env ROOTFS_UID=9000 REQUIRE_ANLAND_KOPPER=1 REQUIRE_OPENCL=1 REQUIRE_VAAPI=1 \
        CC=aarch64-linux-gnu-gcc NM=aarch64-linux-gnu-nm READELF=aarch64-linux-gnu-readelf \
        EXPECTED_KWIN_SHA256=1696c40dbcf1291c8622e0686b4e7988274b534a37d50a062c53a4aacaa8ffdb \
        EXPECTED_PANVK_SHA256=ca11608d5cb6afae68e70a21f9b77c934c88342fa92958fa3693aa073fdf5450 \
        EXPECTED_EGL_SHA256=deed6fc31ac9652027d34d7c8d09a4199f1746ca0873d020500dde4fab3b5a17 \
        EXPECTED_WAYLAND_SHA256=e0c81246f625ef57a78a277cba4ecf89e23c3285b32f00e9c8583e8bbd0d54af \
        EXPECTED_CLVK_SHA256=a127e14f7b71d85872b3f1b1a71b435e44ee01e11077b7ee3699d1ba818138e9 \
        VERIFY_OUT="$work/verify-$1" \
        scripts/verify-rootfs.sh "$delivery/mmga-opd2407-debian13-kde-arm64.tar.$1" "$2"
}
verify_archive zst "$zst_sha"
verify_archive gz "$gz_sha"
```

验证器检查 Debian 版本、包版本和文件归属、VA-API 和 OpenCL 源锁及运行库、桌面账号、Mesa 配置、`kwin_wayland --anland`、GBM backend 和 Vulkan ICD loader。另在解包目录核对 `/home/mmga` 的 `0700` 权限、9000:9000 所有权、补充组 1023、`mmga-opd2407-card0.service` 启用状态和 `.packages` 清单。实机 GPU、显示和网络由导入后的验收记录覆盖。zstd 校验 · gzip 校验 · 静态运行配置 · [导入手册](droidspaces-rootfs-import.md)
