# Ubuntu 可选 Firefox AVC 验收构建

OPD2407 的 Ubuntu 26.04 与已安装的 VA `-7` 已通过 Firefox ESR 153.7.0
显式 EOS 候选的 300 帧 AVC 验收。候选从独立归档启动，使用系统
MediaCodec daemon 和 RDD seccomp。Google Chrome 继续由官方 APT 安装
并保持默认浏览器关联。Ubuntu 真机记录

## 源码重建与复验

在 Kubuntu 上的 amd64 Debian 13 KVM 使用
[ARM64 交叉构建依赖](vaapi-acceptance.md#firefox-rdd-候选)和 Mozilla
的 `firefox-153.7.0esr.source.tar.xz`。构建入口校验上游归档 SHA-256
`7f8715ee7de2cf36a156216a9b1c7f26d1653010e65793bb2fce66e12edb6ea0`，
按顺序应用显式 VA-API、RDD broker、RDD 软件 EGL、定点计时、异步队列和
显式 EOS 补丁。已有候选的配置、编译器版本和归档哈希随构建证据保留。
[Mozilla 源码目录](https://ftp.mozilla.org/pub/firefox/releases/153.7.0esr/source/) ·
[构建入口](scripts/build-firefox-arm64.sh) ·
[历史构建证据](evidence/firefox-explicit-eos-arm64-20261130)

```bash
repo="$PWD"
work="$repo/build/firefox-esr153-eos"
source_tarball=/path/to/firefox-153.7.0esr.source.tar.xz
MMGA_FIREFOX_VAAPI_TIMING=1 MMGA_FIREFOX_VAAPI_QUEUE=1 \
  MMGA_FIREFOX_VAAPI_EXPLICIT_EOS=1 \
  "$repo/clients/browser/scripts/build-firefox-arm64.sh" "$source_tarball" "$work"

(
  cd -- "$work/firefox-153.7.0"
  MOZCONFIG="$repo/clients/browser/firefox-arm64.mozconfig" \
    MOZBUILD_STATE_PATH="$work/mozbuild-state" ./mach package
)
sha256sum -- "$work/firefox-153.7.0/obj-mmga-arm64/dist/firefox-153.7.0.en-US.linux-aarch64.tar.xz"
```

已实测的归档文件为 `firefox-153.7.0-mmga-explicit-eos-linux-aarch64.tar.xz`，
SHA-256 为 `94bae9a529a8290cf0f5b70d8caaec399fb57fa46c0b8340fb197eccb60c41da`。
Ubuntu 一键脚本固定该哈希。重新构建会生成新的构建 ID 和归档哈希，
应保存其输入、重新锁定归档并复测。300 帧离线检查直接使用已归档日志。
[验收脚本](scripts/run-mmga-v2-firefox.sh) ·
[真机命令](../../codec/v2-media-qualification.md#chrome-和-firefox)

## 分发条件

此测试归档为 70,881,176 字节。2,100,700,073 字节的 Ubuntu rootfs
候选距 GitHub 单文件 2 GiB 上限为 46,783,575 字节。把已压缩的 Firefox
归档单独用 `gzip -n -9` 再压后为 70,891,694 字节。对解包后的原始
Firefox tar 使用同一 gzip 参数得到 102,538,988 字节，两种放法均超过
该候选的余量。
当前发行的两个文件为 KernelSU ZIP 和 Ubuntu rootfs。
[GitHub Release 大小限制](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases)

实测归档的 `browser/omni.ja` 使用 Nightly 品牌，含 Firefox 与 Mozilla
字样，构建配置关闭自更新。若发行修改后的二进制，MPL 2.0 §3.2 要求让
收件人取得对应源码。需要随包提供 Mozilla 源码版本、实际补丁与取得
方法，并核对第三方许可。Mozilla 商标指引要求自行选择品牌，或取得对
现有商标的授权。[MPL 2.0](https://www.mozilla.org/en-US/MPL/2.0/#distribution-of-executable-form) ·
[Mozilla 开源项目商标指引](https://www.mozilla.org/en-US/foundation/trademarks/policy/#open-source-guidelines)

153.7.0 归档用于隔离验收。Mozilla 已于 2026-11-24 发布包含高影响安全
修复的 ESR 153.8.0。面向日常使用的可选包需要把补丁移植到受支持 ESR，
以独立品牌交付，并通过包仓库维护安全更新。当前 Ubuntu 结果覆盖 AVC
CFR；换版时要复测 RDD sandbox、MediaCodec 逐帧结果、B 帧 EOS 和
seek。[Mozilla 安全公告](https://www.mozilla.org/security/advisories/mfsa2026-133/)
