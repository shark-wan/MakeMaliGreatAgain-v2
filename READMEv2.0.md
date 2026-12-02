# MakeMaliGreatAgain v2.0 开发日志

## 2026-12-02 · Gold KDE / Firefox rootfs 候选

- 旧版 `mmga-ubuntu2604-kde-arm64.tar.gz` 已从 v2.0.0 发行附件撤回。旧归档包含构建时生成的 TLS 私钥，Ubuntu 与 Kubuntu 品牌镜像的再分发授权仍待核实。Release 保留源码、OPD2407 模块及其对应源码和校验清单。下方 v2.0.0 数据仍可用作回归基线。[公开发行](https://github.com/shark-wan/MakeMaliGreatAgain-v2/releases/tag/v2.0.0) · [Canonical 政策](https://canonical.com/legal/intellectual-property-policy)
- 新候选从签名校验过的 Ubuntu 26.04 Server ARM64 底包组装。桌面包表改用 Goldzxcbug 的 Ubuntu 26.04 KDE 配方，固定至 `7b37ff3ef24b33fce71a55f68b4c2fe94f289b06`，保留上游 MIT 许可及署名。Anland KWin/Xwayland、PanVK、clvk 和 MediaCodec 继续使用 MMGA 的构建产物。[Goldzxcbug 配方](https://github.com/Goldzxcbug/Droidspaces-rootfs-Desktop-builder/blob/7b37ff3ef24b33fce71a55f68b4c2fe94f289b06/scripts/desktops/kde.sh) · [源码构建](docs/v2-source-build.md)
- 新配方安装 Plasma 简体中文、Fcitx5 拼音和 Mozilla APT 版 Firefox，HTML、HTTP 和 HTTPS 默认关联到 Firefox。Firefox 浏览与 VA-API 硬解各自验收。[安装与验收](docs/mmga-v2-rootfs-release.md)
- 初版 Gold 候选启动时，Ubuntu udev 冷插拔重设了 Android 共享的 MDP 节点权限，MediaCodec AVC 随后无法输出画面。rootfs 在 Droidspaces 内跳过 `systemd-udev-trigger.service`，联合验收记录该条件实际求值并核对服务未执行。[冷插拔实机对照](evidence/opd2407-gold-udev-coldplug-20261202/README.md) · [联合验收](scripts/test-mmga-v2.sh)

源码快照保留开发记录、版本标识、构建锁、测试夹具和关键性能对照。历史条目中提到的部分实机日志和发布附件由内部项目归档保管。复验请使用仓库中的脚本和[源码构建说明](docs/v2-source-build.md)。

## 2026-12-02 · 公开源码与刷入文档

- 公开版本包含 v1 沿用代码、v2 实现、固定上游版本、构建脚本和代表性实测数据。MMGA 自有且未另行标注的代码和文档采用 MIT。第三方许可、署名与源码来源按路径记录。[许可证与上游代码](docs/v2-licenses.md)
- 刷入指南分开记录 OPD2407 安装步骤和其他 Mali 设备的移植流程。其他设备先探测 GPU、Kbase UAPI、页大小和内核 ABI，再准备设备对应的 Android 模块和 Linux 运行包。[设备准备与刷入](docs/v2-device-install.md)
- rootfs 组装移除构建时生成的 TLS 私钥、证书与链接。每个导入的容器在启动时由 Ubuntu 的 `ssl-cert.service` 生成自己的证书。[构建配置](rootfs/ubuntu2604/configure.sh)

## 2026-12-02 · 源码发布准备

- GitHub 首页归纳实机支持、安装和性能数据。[v1 到 v2 的代码与来源](docs/v2-provenance.md)记录沿用实现、补丁和上游提交。[源码构建说明](docs/v2-source-build.md)列出 Ubuntu 运行包与 Android 模块的来源、工具链和设备输入。
- Mesa 图形包携带固定上游提交的完整许可目录，计算探针保留上游 MIT 版权与许可。Debian clvk 归档改用通用包替换入口。

## v2.0.0 交付验收

v2.0.0 用 Ubuntu 26.04 Server ARM64、Kubuntu Plasma Wayland、Mesa 27 PanVK Kraid、Zink、clvk 和 MediaCodec VA-API 完成验收。Android 侧使用单个集成 KernelSU 模块和原版 Anland 5.24。实机结果覆盖 OnePlus Pad OPD2407（天玑 8350、Mali-G615）及记录中的固件组合。[v2.0.0 历史校验值](evidence/opd2407-v2-final-20261202/release-assets/SHA256SUMS) · [能力匹配](docs/mmga-v2-driver-selection.md)

- 最终归档在 OPD2407 完成全新导入、首次 Chrome APT 安装、`MMGA` sudo 和两次 Android 自动启动。默认 DMA-BUF 通过 KWin、Plasma、Dolphin、Xwayland 和 GLX 像素回读。Anland 144 Hz 的实际呈现记录有 126 个精确匹配帧，帧间隔 p50/p95 为 13.980/21.040 ms，入队到呈现为 15.768/19.204 ms。导入与重启 · [运行时验收](evidence/opd2407-v2-final-20261202/release-runtime)
- 最终归档的默认 DMA-BUF 会话持续并发 609.816 秒，Zink 和 Vulkan 分别提交 168,777 与 86,604 次缓冲区。624 秒内的 13 张无输入截图均显示桌面。Android boot、Droidspaces 容器 PID 和 KWin PID 保持一致，GPU 故障监测零命中。并发、像素和会话证据
- 同机 WSI 对照将 Zink 从 18–19 提高到 83–87 FPS，Android 实际呈现间隔 p95 从约 48.5 降到 20.8 ms。离屏图形的墙钟中位为 Android 原厂的 0.996× 和 0.999×，两组逐轮范围均跨 1。六轮离屏计算的墙钟中位为 v1 的 0.507×、原厂的 1.054×。[WSI 对照](evidence/opd2407-ubuntu2604-v2-20261201/display-pacing-wsi-ab/README.md) · [原厂图形对照](perf/evidence/opd2407-v2-final-graphics-ab-20261202/README.md) · [计算对照](evidence/opd2407-vulkan-ab-v2-20261201/v2-v1-v2-stock-opd2407-compute/paired-ratios.tsv)
- 最终归档完成 OpenCL 65,536 元素回读、FFmpeg 四类已测 8-bit 码流和三个编码 profile、mpv 硬解 300 帧（显示掉 1 帧，解码掉 0 帧）以及四标记双向 PCM。HEVC Main 10 P010 显式启用后，两种传输各 30 帧像素匹配。Chrome 两轮软件解码各播完 300 帧、零掉帧，严格 Chrome/Chromium 沙箱硬解仍未通过。[最终媒体](evidence/opd2407-v2-final-20261202/release-runtime) · P010
- v2.0.0 在 OPD2407 上的默认浏览器为 Google Chrome `158.0.8127.88-1` ARM64 APT。复核 Microsoft Edge 的五个官方 APT 入口后确认，2026-12-01 21:57 UTC 签名快照中的 `arm64` 和 `all` 索引均为空。官方 ARM64 APT 版 Edge 默认浏览器要求仍待完成。实机浏览器关联 · [微软签名索引复核](evidence/kubuntu-edge-apt-channels-20261202/README.md)

## 2026-12-02 · Vulkan 百分比与 Linux GPU 能力核查

以同一台 OPD2407 的 Android 原厂 Mali r44p1 为 100%。性能百分比按同一负载的原厂耗时除以 v2 耗时换算，统计口径为逐轮配对耗时比的中位数取倒数。

| Vulkan 离屏负载 | v2 性能相当于原厂 |
| --- | ---: |
| 320×180 图形，启用 GPU timestamp query | 100.4%（逐轮 95.2%–102.6%） |
| 同一图形负载，关闭 GPU timestamp query | 100.1%（逐轮 97.7%–100.7%） |
| 单 dispatch，原厂/v1/v2 同轮 | 94.9%（逐轮 89.5%–99.4%） |
| 每次提交 4 次 dispatch | 80.6% |
| 每次提交 16 次 dispatch | 72.7% |

图形两组各六轮的范围均跨过 100%，且探针排除 Zink、KWin 和 Anland 上屏。GPU 标记区间耗时为原厂的 2.358 倍，标记执行与同步实现可能影响跨驱动对照。独立单 dispatch 试验的中位数为 105.3%，逐轮范围也跨过 100%。较重计算用同一发行 ICD 在早期测试容器完成，差距主要落在 fence 等待，现有数据无法拆出 shader 执行、调度及唤醒各自的贡献。[最终图形 A/B](perf/evidence/opd2407-v2-final-graphics-ab-20261202/README.md) · [单 dispatch 同轮和计算负载增长](evidence/opd2407-vulkan-ab-v2-20261201/README.md)

| Linux 使用场景 | OPD2407 v2.0.0 已验收 | 当前边界 |
| --- | --- | --- |
| Vulkan 3D 与计算 | PanVK 报告 Vulkan 1.4，离屏绘制、计算回读和 Wayland 上屏通过 | `conformanceVersion=0.0.0.0`。Vulkan Video 等额外扩展及复杂应用未完成发行验收。 |
| OpenGL、OpenGL ES、X11 应用 | Zink 在 Wayland 经 EGL 报告 OpenGL 4.6 和 GLES 3.2，实跑 glmark2 与 Xwayland GLX 像素回读 | 全量 API 一致性和具体游戏或图形应用兼容性未验收。 |
| 桌面合成、显示与缓冲区共享 | KWin/Plasma、Vulkan/Zink DMA-BUF 和 Anland 实际呈现通过 | 容器由 Anland 交给 Android 上屏。容器原生 DRM/KMS 直出未交付，HDR、VRR、外接多屏和完整显式同步未完成发行验收。 |
| OpenCL 通用计算 | clvk 报告 OpenCL 3.0，Mali 上 65,536 元素计算和回读通过 | 本发行版未跑完整 OpenCL CTS 或可选特性矩阵。 |
| 视频编解码与缓冲区互操作 | VA-API 接 MediaCodec，已测 AVC、HEVC、VP9 和基础 AV1 的 8-bit 硬解，AVC Main/High、HEVC Main 硬编，mpv AVC 硬解 | HEVC Main 10 P010 仅覆盖显式启用的短样本。AV1 film grain 和部分 alternate-reference 码流存在已知限制。其他 10-bit 路径和解码到上屏的全链路零拷贝未验收。 |
| 浏览器 GPU | Chrome 显式 PanVK 轮完成 WebGL 像素回读，独立 Firefox ESR 候选以 `Seccomp=2` 完成 AVC 硬解 | 发行版 Chrome 的实测视频走软件解码，Chrome/Chromium 沙箱内硬解与 WebGPU 未通过发行验收。 |

[最终图形、OpenCL 和 GLX](evidence/opd2407-v2-final-20261202/release-runtime) · 显示长测 · P010 · 独立 Firefox

[Linux DRM UAPI](https://docs.kernel.org/gpu/drm-uapi.html) · [Mesa Zink](https://docs.mesa3d.org/drivers/zink.html) · [Khronos 一致性测试](https://www.khronos.org/conformance/adopters) · [OpenCL 规范](https://registry.khronos.org/OpenCL/specs/unified/html/OpenCL_API.html) · [VA-API](https://github.com/intel/libva) · [WebGPU](https://www.w3.org/TR/webgpu/)

## 2026-12-01 · 发布基线

- v1.0 从 `544612deb1d850494d8c5b2050cbf7d39afbd778` 开始保留对照。现有 OPD2407 组合为 Debian 13 KDE ARM64、Droidspaces 7.2.0、Anland 5.24、KernelSU v1.3.3，包含 PanVK/Zink、clvk、MediaCodec VA-API。发布与实机验收
- v2 在 `codex/v2-development` 开发。保留 v1 归档做回归对照。平板由本机 USB ADB 连接，`su -c id` 返回 root。Kubuntu 的 `127.0.0.1:5555` 当前拒绝连接，自动验收入口继续以 TCP 为默认，并支持显式 USB 设备。
- Droidspaces 7.2.0 CLI 支持自定义 DNS。v2 导入预设使用 `net_mode=host`、`disable_ipv6=0`、`dns_servers=8.8.8.8`、Android 存储挂载、硬件访问、Anland、`privileged=full` 与 `run_at_boot=1`。宿主保持 SELinux Enforcing。
- v2 导入预设将 Android 的 `Download/MMGA` 绑定到 `/mnt/mmga-share`，用于桌面账号与 Android 双向读写。导入前用 `scripts/prepare-mmga-v2-android-share.sh` 准备专用目录。一键验收由 `MMGA` 和 Android 各写入临时文件并在对侧回读。本地模拟通过权限拒绝、双向读写和失败后的文件清理，Ubuntu 实机待验收。[共享目录准备与验收](docs/mmga-v2-android-storage.md)
- 发布准备采用 Google Chrome。2026-12-01 验证了 Google `InRelease` 签名、ARM64 `Packages` 哈希及 `google-chrome-stable` `158.0.8127.88-1` 的 `.deb` 校验值。使用 Ubuntu 26.04 ARM64 索引模拟安装通过。Microsoft Edge Stable 的签名仓库中 ARM64 与 `all` 索引均为空。[Google APT InRelease](https://dl.google.com/linux/chrome-stable/deb/dists/stable/InRelease) · [Edge APT 可用性核查](evidence/kubuntu-edge-stable-arm64-20261202/README.md)

## 2026-12-01 · Android 能力探测

- `scripts/mmga-v2-probe.sh` 默认通过 `127.0.0.1:5555` 使用 root ADB，接受显式 ADB 序列号。它记录 Mali 节点、GPU 产品 ID、加载中的 kbase、vendor 模块与内核 BTF 的校验值，以及 Droidspaces、Anland 和 MediaCodec 接口。`scripts/build-mmga-v2-capabilities.sh` 生成 KernelSU 探测模块，首装与开机完成后写入模块目录下权限为 `0600` 的 `capabilities.tsv`。[模块与匹配档案](android/mmga-capabilities)
- OPD2407 实机读取 Mali-G615 6 核 `r1p3`，产品 ID `0xB8A3`，驱动 `mali_kbase_mt6897_r44`，报告匹配 `opd2407-mt6897-r44-v1`。平板使用 Codec2 HIDL，Anland APK 校验值与 v1 一致。更改模拟报告的驱动 `srcversion` 会得到 `unqualified`，两次模块打包得到相同 SHA-256。
- 设备档案只声明已识别的内核 ABI。PanVK/Zink、clvk、VA-API Linux 客户端及 KWin 在 Kubuntu 或 CI 构建并由 rootfs 安装，Android 侧按 ABI 校验已构建组件。Mali namespace 修复依赖具体 vendor `.ko` 和内核 BTF，Anland JNI 依赖 APK/JNI 构建标识，MediaCodec 需要实际 codec catalog 和回读。未知机型先采集档案，再做原厂和容器 Vulkan、Wayland 和媒体路径的独立验收。设备上编译暂列为开发工具，发行安装流程采用预编译可校验产物。
- KernelSU 能力模块 v0.2.0 在 OPD2407 实测读到 GPU 架构 11、Kbase CSF `1.21` 与 4,096 字节页。基于这组 ABI 选出 Ubuntu 26.04 ARM64 Mesa 27 候选，保留独立的 Android 模块指纹匹配。使用 `test-mmga-v2.sh --mesa-deb` 核对容器包版本和实际 ICD 校验值，再验证普通用户 GPU 路径。[匹配流程与证据](docs/mmga-v2-driver-selection.md)
- Anland 5.24 JNI 已独立打包，可按 APK 与 JNI 校验值安装。平板预检通过，修改后的 JNI 被拒绝，现有组合模块启用时独立模块会等待迁移。Ubuntu 容器的显示回归随整机验收进行。[构建与迁移](android/mmga-anland/README.md)
- OPD2407 在 KernelSU 安装器暂存四个独立模块，禁用保留安装的 v1 组合模块后重启。系统保持 SELinux Enforcing，Kbase shim 在启动时激活，Anland 5.24 使用独立模块的只读 JNI，能力报告以 root 所有和 `0600` 权限重新生成。MediaCodec 服务已启动并等待 `mmga-v2` 容器。首次独立启动记录
- 最终 OPD2407 交付合并为一个 `mmga-opd2407-kernelsu-v2.0.0.zip`。四个组件仍各自校验，安装器在平板拒绝与活跃的旧模块共存。通过 KernelSU 标记移除 v1 和四个中间验收模块后，集成包通过安装及重启，系统仅保留 Droidspaces 和 `mmga_v2`。原版 Anland 5.24 APK 保持安装，JNI 只读挂载，Kbase shim 已激活，能力报告匹配 Mesa 27 交付包，MediaCodec 等待同名 Ubuntu 容器。实机迁移与校验值 · [集成构建](android/mmga-v2/README.md)
- OPD2407 的 Kbase PID namespace 适配已拆为独立 KernelSU 模块 v0.1.0。实机预检核对打包产物、内核和 vendor Mali 指纹；独立重启核对了 `active=Y`、build note 和内核的调用路径确认。预检输出
- Mesa 27 固定源码区分 v6–v7 的实验 JM、v9 的 JM 和 v10–v14 的 CSF。Kraid 从 v9 启用。设备档案按 GPU 产品、变体、Kbase UAPI 和页大小分开资格，OPD2407 以外的芯片和固件组合均待实机验证。[架构矩阵与移植步骤](docs/mmga-v2-driver-selection.md#porting-to-another-mali-device)

## 2026-12-01 · Mesa、Kubuntu 与验收

- 选定 lfdevs Mesa `27.0.0-devel`，提交 `9bf1c21d848cc6995240682977302735878c900c`，源码和三个本地补丁已通过准备检查。Mesa 上游采用拼写 **Kraid**。对同一候选的 `PAN_USE_KRAID=all` 和 `none` 路径分别测量，区分编译器和 Kbase 传输开销。[源码选择与构建](docs/panvk-v2-source-qualification.md)
- OPD2407 在同一 boot、固定 CPU 核上完成 4 轮交替原厂与 v1 PanVK 离屏计算。每个进程预热 20 帧、采集 30 帧，2,048 个计算值回读一致。v1 PanVK 墙钟 `submit + fence` 中位耗时为原厂的 2.86–3.48 倍，`submit` 为 0.32–0.35 倍，`fence` 为 3.07–3.74 倍。该轮使用 Mesa 26.3。[配对脚本和方法](perf/vulkan-ab.md) · 基准证据
- OPD2407 的 Mesa 27 三组各六轮离屏回读通过。Kraid 开启的计算墙钟为原厂的 0.838–1.019×，图形墙钟为 0.890–1.032×，图形 GPU 总区间为 2.165–2.299×。同 Mesa 的 Kraid 开关图形墙钟比为 0.983–1.010×，计算结果随轮次波动。同一 ICD 的宿主 PID 启动器计算墙钟为直接容器 PID 路径的 1.021–1.379×。图形 GPU 区间和 PID 启动路径都需继续单独归因。[回读与逐轮数据](evidence/opd2407-vulkan-ab-v2-20261201/README.md)
- 原厂、v1 与 v2 在同一 OPD2407 交替跑六轮离屏计算。v2 墙钟耗时为 v1 的 0.371–0.789×（逐轮中位 0.507×），为原厂的 1.006–1.118×。该结果衡量版本更替整包的变化，Kraid 开关结果单独记录。[三路配对数据](evidence/opd2407-vulkan-ab-v2-20261201/v2-v1-v2-stock-opd2407-compute/paired-ratios.tsv)
- 每次提交 4 次和 16 次 dispatch 的 Kraid 开启路径均通过六轮回读。相对原厂的墙钟比中位数分别为 1.240× 和 1.375×，差距主要落在 fence 区间。批量越大、等待占比越高的结果用于安排 shader、同步和调度的独立复测。[负载增长对照](evidence/opd2407-vulkan-ab-v2-20261201/README.md#计算负载增长)
- Mesa 27 已构建 NC DMA-BUF mutex 对比版。单独替换 Vulkan ICD，提交仅在设备首次登记需要清理的 DMA-BUF 之前跳过 mutex。后续提交沿用现有缓存维护路径。[构建与产物校验值](docs/panvk-v2-source-qualification.md#non-coherent-dma-buf-submit-experiment)
- OPD2407 的 NC DMA-BUF mutex 对比完成六轮，18 个进程的回读一致。实验版相对同源基线的提交耗时比中位数为 0.997×，墙钟比为 0.959×，两者逐轮范围均跨 1。当前离屏负载未显示稳定的提交收益，发行候选沿用基线。[逐轮数据与归因](evidence/opd2407-vulkan-ab-v2-20261201/README.md#kbase-dma-buf-提交锁)
- 同一启动器和 ICD 的六轮计算中，宿主 PID 对新 PID namespace 的墙钟耗时比中位为 0.929×，两轮短测方向相反。隔离试验没有复现此前宿主启动器对直接 Droidspaces 启动路径的 1.214× 中位数。[同启动器复测](evidence/opd2407-vulkan-ab-v2-20261201/README.md#同启动器-pid-namespace-对照)
- v2.0.0 的 Ubuntu ARM64 APT 依赖解析包含 `kubuntu-desktop` 和 KWin 6.6.7。该版的 `check-chrome` 验证 Google 签名和 Chrome 的 ARM64 APT 索引，`mmga-install-chrome.service` 在首次联网启动时从 Google APT 安装 Chrome。旧构建入口中的 `--release-local` 可在本地预装 Chrome。[v2.0.0 构建入口](https://github.com/shark-wan/MakeMaliGreatAgain-v2/blob/v2.0.0/scripts/build-v2-ubuntu-rootfs.sh)
- Anland KWin `6.6.7` 和 Xwayland `24.1.10` 的 Ubuntu ARM64 构建 `46668951762` 成功，下载后核对了全部五个软件包的 SHA-256。构建来源与校验值
- `scripts/test-mmga-v2.sh` 验证 Android、Droidspaces host 网络、Ubuntu 桌面、PanVK/Zink、clvk 枚举，以及 MediaCodec AVC 硬编硬解回读。USB 模式已通过平板宿主检查，并在现有 Debian 13 容器正确拒绝继续。完整运行时待 v2 归档导入，长跑和编解码矩阵单独验收。[验收入口](scripts/test-mmga-v2.sh)
- 原生 Android NDK ByteBuffer 探针在 OPD2407 验证了 128×128 HEVC Main 10 P010。30 帧、PTS 和逐位像素均与软件参考一致。后续配套候选增加显式启用的 P010 下载回读，默认视频桥接为 8-bit NV12。NDK 实机证据 · P010 私有候选

## 实机验收

| 路径 | 方法 | 当前证据 |
| --- | --- | --- |
| Vulkan 离屏 | 同台设备对照 Android 原厂驱动和 Mesa 27 Kraid。固定工作负载、记录 CPU 与 GPU 时间、交替运行，保留时钟状态和输出校验。 | v1 参考和 v2 计算、图形已测 |
| 容器与显示 | 同一 PanVK 构建复测 PID namespace，以原版 Anland 记录真实显示阶段和并发 Wayland 提交。 | [PID 对照](evidence/opd2407-vulkan-ab-v2-20261201/README.md#同启动器-pid-namespace-对照) · [最终 Anland 实际呈现](evidence/opd2407-v2-final-20261202/release-runtime) · 并发长测 |
| Ubuntu 26.04 Server ARM64 KDE | 全新导入并通过真实 Android 重启核对自动启动和桌面服务。 | 最终归档实机导入 |
| 端到端 GPU 与媒体 | 核查 PanVK、Zink、OpenCL 回读，媒体使用真实码流和双向 PCM 回读。 | [一键联合验收、FFmpeg、mpv、PCM 与 Chrome](evidence/opd2407-v2-final-20261202/release-runtime) |
| 跨设备适配 | 按 GPU 与 kbase ABI 收集实际能力，独立验收显示、MediaCodec 与 Kbase PID namespace。 | OPD2407 能力探测通过，其他设备待测 |

GPU 时间用于识别驱动与编译器差异。相同 PanVK 构建跨运行路径的 CPU、同步和呈现差异用于定位项目衔接开销。将已修复的开销用同机复测结果写回本日志。

## 2026-12-02 · Ubuntu 交付验收

- Kubuntu 的 ARM64 KVM 从固定源码快照 `46e02ebb5dbf` 生成原始 Ubuntu 26.04 Server KDE 归档，大小为 2,108,610,805 字节。归档已核对 `MMGA` 家目录权限、sudo 的 setuid、预设首条目及 GPU 软件包校验值。Droidspaces 导入向导读取了 `container.config`。构建输入与包清单
- Ubuntu 的 libwayland 1.24 日志用 32 位微秒计数输出毫秒。持续提交分析已处理计数回绕，并保留旧格式支持。Zink 和 Vulkan 并发验收直接使用 Ubuntu 的 KDE 服务和普通用户。旧实机日志、回绕样本以及缺少 Vulkan 提交时的失败模拟均通过。上屏帧时间单独以 SurfaceFlinger 实际呈现为准。[复测命令](docs/mmga-v2-rootfs-release.md#measure-the-installed-desktop) · [Wayland 1.24 日志实现](https://github.com/wayland-mirror/wayland/blob/1.24.0/src/connection.c#L1498-L1525)
- OPD2407 的 Mali devfreq 采用 `dummy` governor，`trans_stat` 返回 `File too large`。内核公布 `power/gpu_frequency` 及两种 MediaTek GED 事件。图形 A/B 可通过独立 tracefs 实例记录频率事件，同时以 `CLOCK_MONOTONIC` 记录每帧提交与 fence，以核查原厂与 PanVK 的负载内频率。Kubuntu 交叉编译验证通过，SPIR-V 与原基准逐字节一致。[复测参数](perf/vulkan-ab.md)
- 交叉核对 OnePlus OPD2407 内核源码后，确认 Kbase `gpu_frequency` 为 kHz，GED 当前频率采样为 MHz，GED 帧策略目标为 kHz。对齐脚本仅在 trace 无丢失时汇总 Kbase 已知状态，单独标记第一条通知前的时段。Vulkan A/B 现通过已验证的 root shell 传输探针，覆盖 USB `su`。Anland 呈现脚本保留 Layer 名中的 Android surface token，旧实机数据复算得到与原结果完全一致的 126 个呈现帧。[频率事件语义与分析](perf/opd2407-gpu-frequency.md) · [呈现复测](docs/mmga-v2-rootfs-release.md#measure-the-installed-desktop)
- 在线 Ubuntu 候选的两轮图形对照逐帧回读一致。Kraid 开启时墙钟为原厂的 0.997–1.011×，GPU 标记区间为 2.352–2.375×。已知 Kbase 时钟状态均为 265 MHz，部分窗口在首次通知前仍未知。新增关闭图形查询的对照模式，在 Android 和 Linux ARM64 构建通过，三个 SPIR-V 文件与有查询的原探针逐字节一致。[短测数据](perf/evidence/opd2407-v2-graphics-frequency-20261202) · [查询指令对照](perf/vulkan-ab.md)
- 在线修复后的 Ubuntu 候选在原版 Anland `SecondaryActivity` 取得 126 个 SurfaceFlinger 与 Perfetto 的精确呈现匹配。144 Hz 模式下，呈现间隔 p50/p95 为 20.734/34.712 ms，入队到呈现为 16.475/23.101 ms。该活动未输出可关联的 acquire 事件。候选呈现数据
- 桌面启动器候选归档为 2,100,700,073 字节。重打过程只替换桌面启动器和 systemd unit，逐项校验 194,055 个 tar 成员。`MMGA` 凭口令执行 sudo，原版 Anland 显示 Plasma。Android 真实重启后 Droidspaces 自动启动 `mmga-v2`，恢复 2800×2000@144 Hz，保留 Android 存储与共享挂载，并完成 Chrome ARM64 官方 APT 安装。[重打与校验](evidence/opd2407-ubuntu2604-v2-20261201/rootfs-repacked) · 候选归档实机导入与重启
- 同一候选在 OPD2407 上通过 FFmpeg 两种 SHM 模式共八组 8-bit 硬解、三个硬编 profile、mpv 30 帧回读和 Anland 300 帧实际 Wayland 播放。mpv video output 和 decoder 各 0 掉帧，Anland 内置扬声器与麦克风完成四标记 PCM 回读。Chrome 158 默认和显式 VA 轮均软件播放到片尾，掉帧分别 2 与 1。显式轮通过 PanVK WebGL 回读，GPU Seccomp 为 0，MediaCodec 未建立解码会话。媒体验收
- 同一候选的 Anland 呈现测试获得 127 个精确匹配。144 Hz 模式下呈现间隔 p50/p95 为 13.934/34.590 ms，SurfaceFlinger 队列到呈现为 16.355/31.430 ms。候选归档呈现证据
- 同一候选的 610 秒并发测试中，Zink glmark2 与 PanVK vkcube 分别提交 106,320 与 81,993 次 Wayland buffer，重叠 609.921 秒。Anland 保持前台，Android 和容器未重启，内核日志无新增 GPU fault 匹配。[并发测试和原始日志](evidence/opd2407-ubuntu2604-v2-20261201/display-soak)
- 一键联合验收通过，涵盖发行 ICD 校验、OpenCL 65,536 元素回读、AVC 硬编硬解 30 帧逐帧匹配、host 网络与 IPv6 配置、DNS、APT HTTPS、Android 存储双向回读和 Chrome 默认关联。联合验收原始输出
- 最终归档完成启用与关闭 timestamp query 的各六轮图形 A/B，共 1,080 个离屏测量帧通过逐帧回读。Kraid 开启时的提交到 fence 墙钟中位分别为原厂的 0.996× 与 0.999×，两组范围均跨 1。启用查询时，GPU 标记区间中位为原厂的 2.358×，同一 ICD 的 Kraid 开关比为 0.989×。关闭查询后墙钟关系基本不变。Kbase 设备级时钟通知与未知时段随逐轮证据保留。[最终图形 A/B](perf/evidence/opd2407-v2-final-graphics-ab-20261202)
- Chrome 显式轮在查询确认 7 个解码 profile 后仍走软件合成。对照仅增加桌面 DRM `card0` override，GPU 合成启用，Chrome 主窗口提交 DMA-BUF，MediaCodec AVC 输出 300 帧，页面零掉帧。GPU `Seccomp=0` 与 renderer `Seccomp=2`，严格浏览器硬解仍待通过。实机 DRM 对照
- Chrome 158 的两次显式轮在实际 AVC 会话之前触发相同的 GPU 多线程沙箱检查。源码复核确认早启可调整图形初始化顺序，VA DSO 可保留映射；交付 VA `-7` 仍需在播放时独立连接 MediaCodec，通用 GPU broker 无此权限。现有 Chrome APT 布局维持默认启动与验收范围。Chrome 158 启动与会话核查
- OPD2407 Ubuntu 的 Firefox ESR 153.7.0 EOS 候选通过 640×360 AVC 真机验收。安装的 VA `-7` 经控制 socket SHM 连接 `c2.mtk.avc.decoder`，同一个 `Seccomp=2` RDD 进程顺序交付全部 300 个 PTS，Wayland 播到 10 秒片尾，页面记录 9 帧掉帧。已归档可离线复验的日志；该轮使用独立候选，Chrome 保持默认关联。原始记录和离线复验
- 同一 Mesa ICD、原版 Anland 和 2800×2000 输出下，仅切换 Wayland WSI 的缓冲区路径。短测全屏 Zink ABBA 为 18 → 85 → 88 → 18 FPS，客户端 FrameTime 由约 56 ms 降到 11.46–11.82 ms。Vulkan 两轮各提交 180 次 attach，确认由 SHM 切换为 DMA-BUF。长测和 Android 实际呈现单独验证。原始协议日志与复测方法

## 发行候选与回归修复

- 配套 P010 候选通过全新导入及 Android 真实重启。默认 DMA-BUF 会话出现 KDE 黑屏。空闲复现时，KScreen 是 KWin 唯一活跃的效果。卸载它后，同一 KWin 进程在 3 秒内恢复桌面。PowerDevil 的 AC 空闲关屏时限为 600 秒。新归档只关闭 Plasma 三个电源档位的默认空闲关屏，由 Android 管理物理屏幕。重打后的 rootfs 已完成逐字节核对，两次压缩摘要一致。黑屏及单变量对照 · [源码取证](docs/opd2407-kwin-dpms-diagnosis.md) · 新归档重打
- 首个候选的 144 Hz 记录有 126 个精确匹配帧，呈现间隔 p50/p95 为 14.025/21.032 ms，入队到呈现为 15.566/19.178 ms。Zink 与 Vulkan 并发提交 609.858231 秒。联合 smoke、FFmpeg 的 8-bit 硬解硬编、mpv 300 帧和四标记双向 PCM 均通过。首个候选实机记录
- Chrome 158 官方 ARM64 APT 包安装及默认关联通过。首个候选的默认和显式 PanVK 轮均以软件解码播完 AVC 300 帧，零掉帧。独立 Firefox ESR 153.7.0 EOS 候选用 VA `-8` 和 `Seccomp=2` RDD 硬解同一规格 AVC 300 帧，页面掉 10 帧。严格 Chrome/Chromium 硬解仍待通过。浏览器原始输入与复算
- PowerDevil 修复在同一个 KWin 和 DMA-BUF 会话通过 863 秒复测，28 张截图均为 4,667/4,800 个可见采样格。含该修复的候选完成全新导入，两个 Android boot ID 均由 Droidspaces 自动启动 `mmga-v2`。已安装的 KernelSU 与 VA `-8` 配对以 inline 和 control SHM 各读回 30 张 128×128 HEVC Main 10 P010 帧，像素匹配。移除 Android opt-in 后，后续重启恢复默认 NV12。同会话采样 · 导入与重启 · P010 配对
- 候选全新导入及真实重启后，默认 DMA-BUF 会话再次通过 610 秒 Wayland 并发长测。Zink 与 Vulkan 分别提交 170,389 和 86,488 次缓冲区，重叠 609.86 秒，排查无新增 GPU 故障。无输入采样跨 622 秒，13 张截图均显示桌面，KWin 持续使用同一进程。并发提交、像素和会话记录
- 两次重启间的首次 Chrome 解包被中断。Dpkg 把 Chrome 记为 `iHR`，后续 APT 服务读取签名索引成功，但安装重试一直返回 100。修复后的安装服务从 Google APT 重新取得 ARM64 包并定向安装，OPD2407 上恢复为 `ii`，Dpkg 审计和日志目录均为空，默认浏览器关联通过。恢复下载使用 root 私有临时目录，APT 保留签名源及包摘要校验。重打只替换安装器，两次压缩逐字节一致。中断状态 · 实机恢复 · 归档复算
- 当前 VA `-8` 的 AV1 硬解范围以实机夹具为准。离线捕获确认重建 OBU 时遗漏 film grain，且若干包含 alternate-reference 帧的夹具无法正确重建。此类码流可在 FFmpeg 输入端选择 `-hwaccel none -c:v libdav1d`。实验性 VA 修复已通过部分 QEMU ARM64 模拟测试，仍需 Android MediaCodec 验收。AV1 颗粒复现 · 隐藏帧重建复现 · 离线候选

## v2.0.0 后续修复

- OPD2407 的 8 GiB 生产镜像冷启动时报 `.old_root` 无法创建，超级块只报 16 MiB 空闲。Droidspaces 7.2.0 为缺少容量字段的发布归档预设 8 GiB。后续构建默认使用 16 GiB 的稀疏 ext4 镜像，一键验收记录容器根文件系统的可用字节数。用 v2.0.0 发布归档离线创建的 8 GiB 与 16 GiB 镜像分别余 2.86 GiB 与 10.67 GiB，均通过只读文件系统检查。待 OPD2407 复验新预设的导入与重启。[源码和离线复验](evidence/kubuntu-v2-rootfs-capacity-20261202/README.md) · [导入步骤](docs/mmga-v2-rootfs-release.md#import-the-verified-archive)
