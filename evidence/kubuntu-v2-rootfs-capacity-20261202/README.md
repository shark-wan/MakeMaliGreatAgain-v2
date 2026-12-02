# v2.0.0 稀疏镜像容量复核

2026-12-02，OPD2407 冷启动时 Droidspaces 7.2.0 在生产 `mmga-v2` 的 `.old_root` 创建阶段报 `ENOSPC`。镜像的 4,096 个 4 KiB 空闲块对应 16 MiB，空闲 inode 为 323,430。Android 数据分区另有约 97 GiB 空闲。发布归档未写入稀疏镜像容量，真机导入记录为 8 GiB。冷启动取证 · 生产导入配置

固定核对 Droidspaces 7.2.0 的 `cdadb9eb5d0f86aacffff60776333e6f6b73a30a`。导入器读取压缩流前 64 KiB 内的 `container.config`。`RootfsConfig.parse` 先写入 `use_sparse_image=1` 和 `sparse_image_size_gb=8`，再解析归档字段，同名字段以后出现的值为准。向导使用解析值。安装器用 `truncate` 创建稀疏文件、格式化 ext4，并取消保留块。[归档读取及默认值](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/util/RootfsConfig.kt#L13-L59) · [字段解析](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/util/ContainerManager.kt#L312-L339) · [向导预填](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/ui/viewmodel/ContainerInstallationViewModel.kt#L69-L78) · [镜像分配](https://github.com/ravindu644/Droidspaces-OSS/blob/cdadb9eb5d0f86aacffff60776333e6f6b73a30a/Android/app/src/main/java/com/droidspaces/app/util/SparseImageInstaller.kt#L39-L59)

使用 BusyBox 1.37 对发布归档和采用构建脚本同样的 ustar 首条目生成的最小归档各读取 65,536 个压缩字节，按上游的字段覆盖顺序分别得到 8 GiB 和 16 GiB。最小归档的 `container.config` 为 340 字节，与源文件逐字节一致。发布归档 SHA-256 为 `19432fce009f867f495c1b971f6a9b03febc007dac2803e12ee1cfef6c61304c`。[发布校验清单](../opd2407-v2-final-20261202/release-assets/SHA256SUMS)

另从已回下载校验的 v2.0.0 归档生成了 16 GiB 真机导入候选。首个 tar 成员仍为 `container.config`，只附加 `use_sparse_image=1` 和 `sparse_image_size_gb=16`。解开两个归档逐字节比较，首个成员之后的 5,433,578,496 字节完全一致。用 Droidspaces 的 BusyBox 读取流程从候选前 65,536 个压缩字节取得完整的 340 字节预设。候选为 2,108,628,277 字节，SHA-256 为 `ba2cecb8d12c24fc98bbd9a4861cbea5c6b7ef9ff701c109daad0ca137163225`。仍需在 OPD2407 的另名容器验收导入与重启。[候选复核记录](repacked-import.txt)

用同一发布归档在 Kubuntu 上创建两份离线镜像。`mke2fs` 1.47.2 使用 `-d` 读取 tar，测量为首次在线 APT 安装前的状态。两份镜像均通过 `e2fsck -fn`。发布日志另记录官方 Chrome ARM64 首次在线安装，所用包声明 `Installed-Size: 459175` KiB。生产镜像后续块分配明细尚待检查。首次在线安装

| 稀疏 ext4 镜像 | 4 KiB 空闲块 | 可用空间 GiB | 空闲 inode |
| --- | ---: | ---: | ---: |
| 8 GiB | 750,189 | 2.862 | 330,347 |
| 16 GiB | 2,795,989 | 10.666 | 854,635 |

另将离线 8 GiB 镜像复制为独立文件，检查后用 `truncate -s 16G` 和 `resize2fs` 扩容副本。扩容后 `e2fsck -fn` 通过，副本空闲块增至 2,812,395，`/usr/lib/os-release`、`/usr/bin/sudo` 和 `/var/lib/dpkg/status` 与原镜像逐字节一致，原镜像的 SHA-256 未变化。扩容验证使用离线生成的镜像副本，生产镜像仍待接回设备后检查。

```bash
sha256sum --strict --check SHA256SUMS
archive=mmga-ubuntu2604-kde-arm64.tar.gz
for size in 8 16; do
    image=$(mktemp)
    truncate -s "${size}G" "$image"
    LC_ALL=C.UTF-8 mke2fs -F -t ext4 -E lazy_itable_init=0,lazy_journal_init=0 \
        -m 0 -L droidspaces-root -d "$archive" "$image"
    LC_ALL=C dumpe2fs -h "$image" | grep -E '^(Block count|Reserved block count|Free blocks|Free inodes|Block size):'
    e2fsck -fn "$image"
    rm -- "$image"
done
```
