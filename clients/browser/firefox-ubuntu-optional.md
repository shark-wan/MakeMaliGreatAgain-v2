# Ubuntu 可选 Firefox AVC 验收构建

OPD2407 的 Ubuntu 26.04 已通过 Firefox ESR 153.7.0 显式 EOS 候选的
300 帧 AVC 验收。候选从独立归档启动，使用系统 MediaCodec daemon 和
RDD seccomp。Gold KDE rootfs 的默认浏览器由 Mozilla APT 提供，独立
候选的验收单独进行。[Gold KDE 真机对照](../../evidence/opd2407-gold-udev-coldplug-20261202/README.md)

## 源码重建与复验

在 Kubuntu 上的 amd64 Debian 13 KVM 使用
[ARM64 交叉构建依赖](vaapi-acceptance.md#firefox-rdd-候选)和 Mozilla
的 `firefox-153.8.0esr.source.tar.xz`。构建入口按源归档 SHA-256 选择版本。
153.8.0 的哈希为 `824d5e0bbcae30825ee4ec3267d21018b01d33ac2fda50065de8c41153d4ec85`，
已通过 Mozilla 签名的 `SHA256SUMS` 核对。显式 VA-API、RDD broker、RDD 软件 EGL、
定点计时、异步队列和显式 EOS 六份补丁已在该源码上按顺序应用。
[Mozilla 源码目录](https://archive.mozilla.org/pub/firefox/releases/153.8.0esr/source/) ·
[Mozilla 签名清单](https://archive.mozilla.org/pub/firefox/releases/153.8.0esr/SHA256SUMS.asc) ·
[构建入口](scripts/build-firefox-arm64.sh)

```bash
repo="$PWD"
work="$repo/build/firefox-esr153.8-eos"
source_tarball=/path/to/firefox-153.8.0esr.source.tar.xz
MMGA_FIREFOX_VAAPI_TIMING=1 MMGA_FIREFOX_VAAPI_QUEUE=1 \
  MMGA_FIREFOX_VAAPI_EXPLICIT_EOS=1 \
  "$repo/clients/browser/scripts/build-firefox-arm64.sh" "$source_tarball" "$work"

(
  cd -- "$work/firefox-153.8.0"
  MOZCONFIG="$repo/clients/browser/firefox-arm64.mozconfig" \
    MOZBUILD_STATE_PATH="$work/mozbuild-state" ./mach package
)
archive="$work/firefox-153.8.0/obj-mmga-arm64/dist/firefox-153.8.0.en-US.linux-aarch64.tar.xz"
sha256sum -- "$archive"
```

153.7.0 的历史验收归档 SHA-256 为
`94bae9a529a8290cf0f5b70d8caaec399fb57fa46c0b8340fb197eccb60c41da`。
验收脚本默认使用这一哈希。复验新构建时，传入构建阶段记录的 SHA-256。
输入需要 300 帧 AVC 样片，结果目录须尚未创建。
[验收脚本](scripts/run-mmga-v2-firefox.sh) · [真机命令](../../codec/v2-media-qualification.md#chrome-和-firefox)

```bash
clients/browser/scripts/run-mmga-v2-firefox.sh \
  --archive-sha256 "$verified_sha256" "$container" "$archive" "$avc_fixture" "$output"
```

## 分发条件

验收构建沿用上游非官方 Nightly 品牌配置，并关闭自更新。发布修改后的
二进制时须提供对应源码、实际补丁、获取方法及第三方许可。发行改版采用
独立品牌，或取得使用现有商标的授权。
[MPL 2.0 §3.2](https://www.mozilla.org/en-US/MPL/2.0/#distribution-of-executable-form) ·
[Mozilla 开源项目商标指引](https://www.mozilla.org/en-US/foundation/trademarks/policy/#open-source-guidelines)

Mozilla 已于 2026-11-24 发布包含高影响安全修复的 ESR 153.8.0。面向日常
使用的改版需维护受支持 ESR 的安全更新，并在每次换版后复测 RDD sandbox、
MediaCodec 逐帧结果、B 帧 EOS 和 seek。上游 `mach repackage deb` 支持
`aarch64`，按 `application.ini` 的 `RemotingName` 生成包名和安装路径。
独立安装使用自己的品牌、profile、包名、简中语言包与签名 APT 源。
[Mozilla 安全公告](https://www.mozilla.org/security/advisories/mfsa2026-133/)
