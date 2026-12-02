# Microsoft Edge Linux APT 五个入口复核

Kubuntu 主机于 2026-12-01 23:31–23:32 UTC（本机时间 2026-12-02 07:31–07:32）下载 `packages.microsoft.com` 官方 APT 的 `edge`、`edge-stable`、`edge-beta`、`edge-dev` 和 `edge-canary` 五个入口。五个入口的 `dists/stable/InRelease` 字节一致，签名快照的日期是 2026-12-01 21:57:38 UTC。Microsoft 公共仓库签名密钥的指纹为 `BC528686B50D79E339D3721CEB3E94ADBE1229CF`。

每个入口的 `amd64`、`arm64` 和 `all` 索引都通过了压缩包及解压后明文的签名声明大小和 SHA-256 校验。`arm64` 和 `all` 均为 0 字节。`amd64` 列出 Microsoft Edge Stable、Beta、Dev 和 Canary 四种包。v2.0.0 的 Ubuntu ARM64 实机默认关联指向 Google Chrome ARM64 APT，官方 ARM64 APT 版 Edge 的默认浏览器要求仍待完成。实机关联

2026-12-02 01:05–01:06 UTC 重新请求五个入口，`gpgv` 和四份 `arm64`、`all` 索引校验均通过。五个入口的 `InRelease` 与下方保留的文件 SHA-256 相同，两种架构的明文索引仍为 0 字节。

签名元数据和压缩索引各留一份，所有入口的下载摘要在 [verification.tsv](verification.tsv)。以下命令在本目录离线校验归档签名及索引。

```bash
set -euo pipefail
scratch=$(mktemp -d)
trap 'rm -r "$scratch"' EXIT
gpg --batch --dearmor --output "$scratch/microsoft.gpg" ../kubuntu-edge-stable-arm64-20261202/microsoft.asc
gpgv --keyring "$scratch/microsoft.gpg" InRelease
for arch in amd64 arm64 all; do
    mkdir -p "$scratch/main/binary-$arch"
    cp "main/binary-$arch/Packages.gz" "$scratch/main/binary-$arch/Packages.gz"
    gzip -dc "main/binary-$arch/Packages.gz" > "$scratch/main/binary-$arch/Packages"
done
awk '/^SHA256:/ { section = 1; next } /^SHA512:/ { exit }
     section && $3 ~ /^main\/binary-(amd64|arm64|all)\/Packages(\.gz)?$/ {
         print $1 "  " $3
     }' InRelease > "$scratch/signed.sha256"
(cd "$scratch" && sha256sum -c signed.sha256)
```
