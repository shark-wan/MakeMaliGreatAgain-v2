# Microsoft Edge Stable Linux ARM64 APT 可用性核查

Kubuntu 主机在 2026 年 12 月 2 日（2026 年 12 月 1 日 19:47 UTC）读取
Microsoft 官方 Edge Stable 仓库。仓库的签名元数据将 `arm64`
列为架构，`main/binary-arm64/Packages` 和
`main/binary-all/Packages` 均为 0 字节。`amd64` 索引则有 208 条
`microsoft-edge-stable` 记录。ARM64 rootfs 通过这个仓库无法取得
Edge Stable 原生 APT 安装包。

使用 Microsoft 公共仓库密钥校验了 `InRelease` 的签名。随后下载
三套索引，解压并校验压缩包和明文的 SHA-256。
签名元数据 · 签名及下载摘要检查 ·
[索引摘要](verified-indexes.sha256)

当前候选选择 Google 官方 APT 的 Chrome Stable ARM64 作为默认浏览器。
OPD2407 软件包与默认关联证据

核查所用官方入口如下。

```text
https://packages.microsoft.com/repos/edge/dists/stable/InRelease
https://packages.microsoft.com/keys/microsoft.asc
```

离线复核归档签名。

```bash
scratch=$(mktemp -d)
gpg --batch --dearmor --output "$scratch/microsoft.gpg" microsoft.asc
gpgv --keyring "$scratch/microsoft.gpg" InRelease
```
