# Ubuntu 26.04 ARM64 P010 候选包与 rootfs

Kubuntu 上用现有的 `package-mesa-candidate.sh` 独立打包两次，
得到字节一致的 `mmga-vaapi_27.0.0~devel+git07cd3a1-8_arm64.deb`。
候选 DSO、DRM shim 与 OPD2407 私有 socket 实测使用的输入一致。
包与旧版具有相同的 NEEDED、GLIBC 符号版本、VA 初始化及 EOS 导出。
[DEB 校验值](deb.sha256) · [运行时校验值](runtime.sha256) ·
OPD2407 实机结果及输入

```bash
mesa=/path/to/clean-mesa-checkout-at-07cd3a1148a88aa8b939c48ddab5fb2fb03c2b94
va_build=/path/to/qualified-va-build
output=/path/to/new-output-directory
export LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH=1793208326 VAAPI_DEB_REVISION=8
vaapi/scripts/package-mesa-candidate.sh "$va_build" "$mesa" \
  "$output/mmga-vaapi_27.0.0~devel+git07cd3a1-8_arm64.deb"
```

使用 `dpkg 1.23.7ubuntu1` 和 `libzstd1 1.5.7+dfsg-3`。打包器
核对锁定的 Mesa commit、补丁清单、候选 DSO 校验值及链接布局。
环境变量和发行运行时默认值沿用原包。

从 [最终 Ubuntu 归档](../../../evidence/opd2407-ubuntu2604-v2-20261201/rootfs-repacked/)
重打本地候选。重打逐段比较整个 tar 并只更新六个 VA 包记录。
`container.config` 仍是 194,055 个成员的唯一首条记录。原有
`termuxva_drv_video.so` 相对链接、shim、启动器与托管默认配置保持一致。
`dpkg-query` 识别 `-8` 已安装，安装清单仅改变该包的版本。
校验包内所有常规文件的 dpkg MD5 和两份 DSO 的运行时 SHA-256。
重打输入 · 改动记录 ·
包状态与校验

候选 `mmga-ubuntu2604-kde-arm64.tar.gz` 为 2,100,703,364 字节，
比最终 Ubuntu 归档多 3,291 字节。用相同的 `pigz -n -1 -p 8`
独立压缩得到同一摘要。压缩流解包与校验后的 tar 逐字节一致。
本机重打与复验总计 142.74 秒。归档位于
`build/p010-rootfs-repack/stage.5lHgnZbD/`。
候选归档校验值

部署 `-8` 后，P010 仍需 Linux 客户端 `TERMUX_VA_HEVC_P010=1`
及兼容 Android daemon 的显式配置和能力协商。原有 Android 模块、
GitHub 草稿和发行资产均保留原样。实机记录对应私有 socket 与
相同 DSO，新归档只在主机上校验。
