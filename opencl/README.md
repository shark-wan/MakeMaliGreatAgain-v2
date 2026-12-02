# OpenCL 必需线：首次 Mali kernel 实测与验收边界

截至 2026-11-28，固定源码的 ARM64 clvk 已打包到 Debian 13 候选 rootfs。归档解包后的默认 OpenCL ICD 路径已在 OPD2407 上实际创建 Mali-G615 OpenCL device 并完成 65,536 项 vector-add。没有替换现用 Debian rootfs，也没有启动完整 Anland 桌面。OpenCL 3.0 功能集、conformance、原生性能对照和常规 Droidspaces PID namespace 仍未验收。

## 当前状态与仍待验收项

| 检查项 | 当前结果 | 影响/边界 |
|---|---|---|
| ARM64 clvk 构建与打包 | AArch64 ELF；两个 Kubuntu 打包产物逐字节一致 | 打包使用已验证的 Debian ARM64 DSO，不是 Kubuntu 全量交叉编译产物。 |
| 归档内默认 Debian ICD loader → clvk → PanVK | PASS；归档解包后的真机证据 | 默认 vendor 搜索实际加载两个包内驱动，没有用临时 vendor 清单替代。 |
| Mali OpenCL device 和 OpenCL C kernel | PASS；clvk 报告 OpenCL 3.0、Mali-G615 MC6；65,536 项及输出哈希通过 | 不代表可选 API/extension 完整、conformance 或高负载稳定性。 |
| PID namespace | host-PID PASS；普通嵌套 Droidspaces PIDns 仍 BLOCKED | device workload 必须经已验证的 host-PID 入口，或待内核/namespace 修复。 |
| 选定 CTS | 15/15 PASS；扩展用例 | 含 image、printf、atomic、subgroup 和 timer；不等于完整 conformance。 |
| Android 原生性能对照 | 已实测，未达标；固定工作组 | vector-add 回读一致；固定组大小后 event 中位数仍是原厂的约 6.4–8.2 倍。不能外推其他 OpenCL workload。 |

历史的 10:30 UTC ICD smoke 使用一次性 /tmp vendor 清单；09:10 UTC 首次实测 是 clvk 直连，只证明 kernel 执行，不证明 ICD dispatch。这两次与归档解包后的实测都使用 UID/GID 62000、补充 GPU 组 786。

## 2026-11-29 profiling 候选与复现

在 profiling queue 中，候选跳过未请求返回 event 的命令的 Vulkan 查询。
八次 enqueue 只请求末次 event 时，整批墙钟 p50 降低 1.4–25.8%。
`test_profiling` 和 `test_events` 共 63 个 CTS 用例通过。候选和基线
使用独立的 ICD 路径。候选 `-3` 包另通过 15 项扩展 CTS，已装入独立 KDE 容器并通过默认 ICD smoke。
实机 A/B 与回归

在单独的固定 clvk 源码目录应用补丁并调用正常构建入口：

```bash
git -C "$MMGA_OPENCL_SOURCE_DIR" apply "$PWD/opencl/patches/clvk-skip-unrequested-timestamp-queries.patch"
opencl/scripts/build-clvk.sh
```

设备探针新增 `--profile-batch`。运行脚本用 `MMGA_PROFILE_TIMING=profile-batch`，
摘要脚本用 `--profile-batch`，输出同一批次的墙钟和末次 event 时间。
两种 clvk 的 A/B 使用 `MMGA_PROFILE_TIMING=profile-clvk-ab`，保留
`wall-clvk-ab` 的 DSO 参数和哈希，Android ELF 位置传 `-`。
历史的 6.4–8.2 倍是单次 vector-add 的 event 耗时比，1.86–2.34 倍是关闭
profiling 的整批墙钟比。历史墙钟对照

## 历史负基线（2026-11-25，已由后续 smoke 部分取代）

evidence/negative-baseline.log 保留当时 RESULT=BLOCKED failures=4 runtime=NOT_RUN opencl=NOT_CLAIMED 的只读依赖检查。它是历史状态，不应覆盖 2026-11-28 的实际 Mali kernel 运行结果。scripts/check-deps.sh 仍适合检查普通容器当前的系统安装状态，但其普通 PID namespace 结果不能替代 host-PID GPU smoke。

## 复现

在项目根目录运行；当前负基线预期以非零状态退出，并在日志末尾输出 `RESULT=BLOCKED`：

```bash
set -o pipefail
opencl/scripts/check-deps.sh 2>&1 | tee opencl/evidence/negative-baseline.log
```

脚本是只读的依赖/静态检查。它不打开 `/dev/mali0`，不发送 `KBASE_IOCTL_SET_FLAGS`，不创建 Vulkan/OpenCL device，也不编译或运行 GPU workload。它用 `ldconfig` 和受限目录搜索核对运行库，用 OpenCL vendor 清单核对 ICD，用 `clinfo --raw` 的 `#PLATFORMS` 行核对 platform 可见性，并核对仓库中既有 kbase 边界证据。

设备或发行版若有不同的 package layout，脚本会记录为 `FAIL`/`INFO` 差异，不推断成已经安装。尤其不能仅凭 OpenCL 头文件、`libOpenCL.so.1`、`clinfo` 退出码或某个软件 Vulkan ICD 判定依赖闭环。

## kbase/PID namespace 边界

既有真机 A/B 证据（见仓库根 `README.md` 和 `RUNTIME-hostpid.md`）确认：普通嵌套 Droidspaces PID namespace 中，Mali kbase 的 `KBASE_IOCTL_SET_FLAGS` 用户态报 `ENOMEM`（`Cannot allocate memory`），宿主 dmesg 报 `Failed to get pid pointer` 和 `Common context initialization failed error = -3`；同一 UID 留在 Android 初始 PID namespace 时，PanVK device 路径可通过。根因是 kbase context 的 `kbase_create_context()` 在调用者当前 namespace 解析宿主 `tgid`，失败后由 `-ESRCH` 映射为 `-ENOMEM`。

本次 OpenCL host-PID smoke 使用已验证的 Android 初始 PID namespace 执行路径；它没有修复或重试普通嵌套 PID namespace 的失败边界。脚本只报告当前 `/proc/self/ns/pid` 与 `/proc/1/ns/pid` 的关系；两者相同也不能静态断言它就是 Android 初始 namespace。候选 rootfs 实测同样使用 host-PID，其他 workload 仍须通过此入口或新的内核/namespace 修复路径，并继续核对 kernel 结果、fence/sync 与端到端性能。

## 已固定的源码输入（2026-11-28）

[`sources.lock`](sources.lock) 锁定了 clvk `d73cb4bd452f1f1f0aefb953a813349d3c5f18e5` 及其递归 SPIR-V/OpenCL 头文件依赖、clspv `74e0267332413fc55235658bc51b4b8218e9fdee` 和 clspv `deps.json` 指定的 LLVM monorepo `944a108b0ade4cb4e1e520a460c94d6178d84e8d`。独立 clspv main 在本次解析时为 `386295400d012b8cc4697d4e83190e67ab87d168`，但构建继续使用 clvk 明确固定的 clspv 子模块，避免把不同时间点的编译器与运行时混搭。源码和关键 LLVM/Vulkan-Headers 输入均已固定；ARM64 clvk 构建和一次性 Mali kernel sample 已通过。候选 Debian rootfs 的安装版 ICD 已验证，完整特性与性能测试尚未运行。

## 已实现的构建与设备 smoke 脚本（2026-11-28）

- [scripts/build-clvk.sh](scripts/build-clvk.sh) 对照 sources.lock 检查 clvk、所有递归 submodule 和 LLVM monorepo 的 Git commit，使用 Release 构建并把产物装入隔离 staging。它以 CLVK_CLSPV_ONLINE_COMPILER=ON 将 clspv 编译器 API 链入 clvk，避免每次 clBuildProgram 都启动外部 clspv 进程；这是待基准验证的低 IPC 路径，不预设它一定更快。
- [tests/vector-add.c](tests/vector-add.c) 编译 OpenCL C 1.2 kernel，在 GPU 上执行 65,536 个向量加法并逐元素校验结果、输出二进制。
- [scripts/run-opencl-hostpid-smoke.sh](scripts/run-opencl-hostpid-smoke.sh) 通过已验证的 host-PID 执行器，以 UID/GID 62000、补充组 786 执行单个受 timeout 限制的 Mali workload；运行前拒绝已有 CSF/fence fault marker，运行中只读采集 dmesg，并独立校验输出 SHA-256。检测到 GPU/kernel fault 后立即失败，不继续发起 workload。

脚本和 kernel 的静态检查、ARM64 clvk 构建及一次 host-PID vector-add smoke 已通过。隔离构建命令为：

    opencl/scripts/prepare-vulkan-headers.sh
    JOBS=4 opencl/scripts/build-clvk.sh

实机 smoke 需显式提供已经验证的 Mesa stage 与 Wayland 前缀，并让容器中的 ADB 使用可达的 server socket：

    PANVK_STAGE=/root/MakeMaliGreatAgain/build/panvk/source.DyzsEk0f/stage WAYLAND_LIB=/root/MakeMaliGreatAgain/build/panvk/source.DyzsEk0f/wayland-prefix/lib ADB_SERVER_SOCKET=tcp:127.0.0.1:15037 opencl/scripts/run-opencl-hostpid-smoke.sh

## 验收已启动的 Droidspaces 容器

通过 Kubuntu 的 USB ADB root shell 测试已启动且启用 GPU Access 的容器。提供
已构建的 ARM64 CTS 目录、编译器用例的资源文件和 vector-add 可执行文件。

```bash
ANDROID_SERIAL="$SERIAL" opencl/scripts/run-cts-rootfs.sh --container \
    "$CONTAINER" "$CTS_BIN_DIR" "$VECTOR_ADD"
```

runner 读取容器内 `mmga` 的 UID/GID，通过 Android host PID namespace 运行，
先校验 Mali-G615 上的 65,536 项 vector-add 回读，再运行 20 项预选 CTS。
其中六项 image 用例要求共 792 个子测试通过。CTS 用例可用最后一个 TSV
参数指定，每项默认超时 240 秒，可用 `OPENCL_TIMEOUT_SECONDS` 调整。
输出的证据目录包含每项 CTS 的日志、JSON 判定、内核日志和输入哈希。

## 打包、组装与归档校验（2026-11-28）

在 Kubuntu 用真机 CTS 已通过的 ARM64 DSO 与匹配的 clvk 源码目录打包：

    clvk_sha=afdea2e2571e10cffdebfd98c2183986b8efa832b6dd52894bb491be523f1a03
    deb="$OUT_DIR/mmga-clvk_3.0+gitd73cb4bd452f-1_arm64.deb"
    EXPECTED_CLVK_SHA256="$clvk_sha" opencl/scripts/package-clvk.sh "$CLVK_DSO" "$CLVK_SOURCE" "$deb"

canonical 包通过 `/etc/OpenCL/vendors/mmga-clvk.icd` 注册 `/usr/lib/aarch64-linux-gnu/mmga/libclvk.so`，不替换 Debian 的 `libOpenCL.so.1`。目标 Debian base 须预装 `dpkg-deb -f "$deb" Depends` 所列运行时依赖。早期 Debian 构建和交叉构建可能有相同包版本，务必用包和 DSO 的 SHA-256 区分。旧 `/opt` 布局继续可校验，不再用于新打包。

发布新的二进制内容时用 `CLVK_DEB_REVISION` 指定尚未使用的 Debian revision，不要覆盖已有交付版本。复现上表已测的 `-1` 归档时仍使用原包和记录的 DSO 哈希。

从容器的仓库根执行：

    out="$PWD/build/rootfs/anland-clvk-repro"
    ROOTFS_OPENCL_DEB="$PWD/build/opencl/toolchain-20261128/canonical/mmga-clvk_3.0+gitd73cb4bd452f-1_arm64.deb" \
    MESA_PREFIX="$PWD/build/panvk/source.DyzsEk0f" ROOTFS_OUT="$out" scripts/build-rootfs.sh
    REQUIRE_OPENCL=1 EXPECTED_PANVK_SHA256=adde1608f54b9d75ced3d1029c3803072de2322a85e8dd69aa44c15d88ff1ef8 \
    EXPECTED_CLVK_SHA256=afdea2e2571e10cffdebfd98c2183986b8efa832b6dd52894bb491be523f1a03 \
    scripts/verify-rootfs.sh "$out/mmga-rootfs-debian13-arm64.tar.zst"

归档创建时间及工作路径写入外部 manifest，不承诺不同时间重跑后的整体归档字节相同。静态校验不会提交 GPU workload。交叉版的包与归档哈希见 CTS 实测记录，旧版归档的 vector-add 见 原测试记录。

## 并行实施约束（2026-11-28）

主 README 将 OpenCL 列为必需交付。此前 PanVK 在 Android 初始 PID 命名空间的 Vulkan compute/sync smoke 只验证 Vulkan，不代表 OpenCL；2026-11-28 又单独通过 host-PID 执行 clvk OpenCL device 创建、vector-add kernel 编译/执行、输出校验及运行期 kernel-log 检查。该 OpenCL smoke 仍只覆盖一个基础 kernel 与当次设备状态。

本次 clvk/LLVM 构建在容器内沿用已经运行的 Ninja 增量构建，以避免丢弃近乎完成的两小时构建缓存；后续全新 LLVM/Mesa 等长编译优先在 Kubuntu 主机交叉构建 ARM64。clvk、Vulkan-Headers 与递归依赖提交均已固定，并在隔离 staging 中构建。未完成源码锁定前不从 moving branch 直接发布；设备 workload 仍要求短时 dmesg 采集、UID/GID 与 GPU 组约束、显式 timeout 和故障后停止策略。OpenCL API/feature 支持及其性能须按设备实测，不能从上游 conformance 声明外推。

## 后续验收门槛

- 核对 clvk 内置的 clspv online compiler API、固定 LLVM/libclc 输入与 `spirv-val` 覆盖；若需要独立 clspv CLI，再单独构建并固定其工具包。
- 已通过 host-PID 入口让 clvk 发现 Mali-G615 + PanVK Vulkan device，并完成一个 OpenCL C vector-add kernel 的结果/哈希校验；仍需重复性、并发和压力验证。
- Kubuntu 交叉版在 canonical Debian 13 rootfs 中通过了 四个选定 CTS 用例：printf、2D image、atomic add 和 subgroup work-item functions。未测特性不声明支持。
- 与 Vulkan compute 及 Android 原厂路径分开记录 CPU submit/fence wait 与 GPU timestamp；不把 OpenCL API 可用误写成性能达到原生。
- 缺失依赖、device 初始化失败和特性不支持都应保留为显式阻塞或边界，不用 fallback 结果替代 Mali 验证。
