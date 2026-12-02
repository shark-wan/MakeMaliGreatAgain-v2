# 参考仓库本地索引

此目录保存项目 `AGENTS.md` 中列出的 17 个 GitHub 参考仓库，便于本地阅读源码、配置、历史和 issue 相关实现，减少反复打开 GitHub 网页。按 `所有者/仓库名` 存放；每项为独立 Git clone，未把上游源码并入本项目主仓库。

- **克隆日期：** 2026-11-25（UTC）
- **克隆方式：** 15 个仓库使用完整 clone；`leegao/bionic-vulkan-wrapper` 与 `lfdevs/mesa-for-android-container` 的完整历史 clone 在 pack 校验时因缺失对象失败，改为 `--depth=1` 浅克隆，满足当前查看默认分支源码的用途。全部检出 GitHub 默认分支；不递归克隆子模块。
- **远端：** 每个目录的 `origin` 指向对应 GitHub 仓库；本操作没有创建或推送 GitHub fork。
- **忽略规则：** 本目录 `.gitignore` 将仓库目录排除在主仓库跟踪之外；只跟踪本索引，避免嵌套 Git 仓库和上游代码污染主项目提交。
- **许可说明：** 表中的许可标识来自 GitHub 仓库元数据。`NOASSERTION` 表示 API 未提供可识别 SPDX 许可，不等于已确认无许可；复用或移植代码前，应检查对应仓库中的 LICENSE/COPYING 文件及其适用范围。
- **同步方式：** 进入相应目录后使用 `git fetch --all --tags` 获取上游更新；需要切换分支时先检查该仓库本地改动。索引中的 HEAD 是本次 clone 时记录的基线，不会自动随 fetch 改写。两份浅克隆如需完整历史，可在网络/上游对象问题排除后运行 `git fetch --unshallow`。

## 仓库清单

| GitHub 来源 / 本地相对路径 | 默认分支 | 克隆 HEAD | GitHub 许可元数据 | GitHub 元数据体积 | 状态 |
|---|---|---|---|---:|---|
| `misaka5202/droidspaces-lkm` | `master` | `89cbefcc214e6386fa6ea6fc67dadb22e2b1a064` | NOASSERTION | 2.0 MiB | 已克隆 |
| `ASEbrahim/MaliBridge` | `main` | `34542a9c4d9ee1fc83f30737d21587354cb68a2b` | GPL-3.0 | 11.3 MiB | 已克隆 |
| `zenithblue-oss/panvk-kbase-android` | `main` | `cf70e02b918e1864cbcd746a7fefa57b96c673ce` | NOASSERTION | 1066.3 MiB | 已克隆 |
| `leegao/bionic-vulkan-wrapper` | `wrapper` | `3abf48704a4d9303967a0811c0dc8ff8567d613b` | NOASSERTION | 398.1 MiB | 已克隆（浅克隆 `--depth=1`） |
| `bmdhacks/malisx2` | `main` | `9fbc7da2900938df9d078f0ed0afa1e58a779c48` | NOASSERTION | 1.4 MiB | 已克隆 |
| `leo-snczki/tessera-linux-mali` | `main` | `d5810dc0e6a3b98282f4d0fdf5a4ca21c6a2e355` | GPL-3.0 | 4.3 MiB | 已克隆 |
| `ginkage/vulkan-wsi-layer` | `main` | `cb898f876f39622700c3435b99006c2a99932913` | NOASSERTION | 1.6 MiB | 已克隆 |
| `SuperTurtleDev/anland` | `legacy` | `d60a2a5b977f7f66476a8f2ac476eb7a16c8d65f` | GPL-3.0 | 8.6 MiB | 已克隆 |
| `lfdevs/termux-va` | `main` | `8b3bb8dc87c6f018817da731d5642c644a13d39d` | GPL-3.0 | 0.3 MiB | 已克隆 |
| `Re-s/droidspaces-media-decode` | `master` | `5543c8e6e005396bbd3ea5c0d70f91554032feb7` | Apache-2.0 | 2.4 MiB | 已克隆 |
| `kpet/clvk` | `main` | `d73cb4bd452f1f1f0aefb953a813349d3c5f18e5` | Apache-2.0 | 1.9 MiB | 已克隆 |
| `google/clspv` | `main` | `5638be9f9aa104554753d9aa77d85f2d09531433` | Apache-2.0 | 12.0 MiB | 已克隆 |
| `ravindu644/Droidspaces-OSS` | `main` | `77e63323c937ae69e260aa8432d6f664997312c1` | GPL-3.0 | 30.5 MiB | 已克隆 |
| `Goldzxcbug/Droidspaces-rootfs-Desktop-builder` | `main` | `5017a8862874adea23862bb32b67cfcfec174dfb` | MIT | 2.7 MiB | 已克隆 |
| `misaka5202/Droidspaces-anland6-rootfs` | `main` | `0004af91180b062a00829801d22912c26dc1977f` | MIT | 1.9 MiB | 已克隆 |
| `Droidspaces/Droidspaces-rootfs-builder` | `main` | `50096dd3b37e98382b36f200f632ee995552f0ba` | NOASSERTION | 57.6 MiB | 已克隆 |
| `lfdevs/mesa-for-android-container` | `adreno-main` | `88bc9c3320a5e58bfebe6874be9a8dfd96c2b977` | NOASSERTION | 691.9 MiB | 已克隆（浅克隆 `--depth=1`） |

> 仓库体积是 clone 前从 GitHub API 读取的元数据值，粗略换算为 MiB，不代表本地磁盘实占。上游随时可能变化；如要复现当时源码，以表中 HEAD SHA 为准。浅克隆的 HEAD 可以检出和查看，但其父提交及历史不在本地。

## 项目内用途

- Mali/kbase/PanVK 主线：`panvk-kbase-android`、`malisx2`、`MaliBridge`、`bionic-vulkan-wrapper`。
- Wayland/显示与 Anland：`vulkan-wsi-layer`、`anland`、`tessera-linux-mali`、`mesa-for-android-container`。
- MediaCodec/VA-API：`termux-va`、`droidspaces-media-decode`。
- 容器和 rootfs：`droidspaces-lkm`、`Droidspaces-OSS`、两个 rootfs builder 项目。
- 可选 OpenCL：`clvk`、`clspv`。

该分类仅用于快速定位代码，不代表已验证兼容性、已移植或已通过项目验收。所有 GPU/Wayland/VA-API 技术结论仍须在本机 MT6897/Mali-G615 和 Debian 13 ARM64 环境实测。
