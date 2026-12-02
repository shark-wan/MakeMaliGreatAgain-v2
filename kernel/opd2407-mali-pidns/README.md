# OPD2407 Mali 在 Droidspaces PID namespace 的 context 初始化

当前 OPD2407 的原厂 `mali_kbase_mt6897_r44` 把 Android 的全局 TGID 传给按当前 PID namespace 查找的 `find_get_pid()`。在 Droidspaces 内运行 KDE 时，原厂驱动的 context 初始化可能返回 `-ESRCH`，PanVK 收到 `KBASE_IOCTL_SET_FLAGS: ENOMEM`。Droidspaces 7.2.0 的 Anland broker 又要求 producer 处在与 broker 不同的 PID namespace。参见 [context 分析](../../docs/kbase-set-flags-pidns-analysis-20261126.md) 和 [broker 路径](../../docs/droidspaces-panel-kde-reference-audit-20261130.md)。

## 调用范围

在 `mali_kbase_mt6897_r44:kbase_context_common_init+0x74` 的 ARM64 `BL` 放置探针。调用参数须等于当前任务的全局 TGID，当前任务须处于嵌套 PID namespace，且本地 TGID 须为正数并与原参数不同。此时将 `x0` 改为本地 TGID。ARM64 kprobe 模拟原始 `BL`，按原路径执行 `find_get_pid()`、`pid_task(..., PIDTYPE_PID)` 及 `put_pid()`。全局 TGID 仍保存在 context，线程组退出时依旧由原驱动的查找和引用处理决定结果。执行点仅发生在创建 context 时。

原厂 .text 里的四处 `R_AARCH64_CALL26 find_get_pid` 中，只有一处使用当前任务的全局 TGID。

| 原厂 .text 偏移 | 调用点 | 用途 |
| --- | --- | --- |
| `0x4280` | `mtk_debug_csf_dump_groups_and_queues` | 指定任务 |
| `0xcd18` | `mtk_qinspect_recovery` | 指定任务 |
| `0x39ecc` | `kbase_context_common_init` | 当前任务 |
| `0x7599c` | `kcpu_queue_timeout_worker` | 保存的 context TGID |

上游 droidspaces-lkm 的 `mali_nsfix` 在全局 `find_get_pid()` 入口按模块名前缀替换结果，会改变另外三处调用的任务选择。开发树的原版 `nshf_activate=0` 在检查时也会短暂启用同一 handler。参考 [droidspaces-lkm](https://github.com/misaka5202/droidspaces-lkm/blob/89cbefcc214e6386fa6ea6fc67dadb22e2b1a064/extra/mali_nsfix/mali_nsfix.c)。

本模块先注册 disabled 探针。原厂导出符号 `kbase_sync_single_for_cpu` 的 CRC 和地址用于绑定已加载的模块、验证 `.text` 中的精确调用地址，加载器同时持有原厂模块的依赖引用。模块校验调用附近的指令，以及 `BL` 直达 `find_get_pid()` 或经过已识别的 ARM64 PLT 序列。所有检查通过后，显式的 `activate=1` 才会启用。模块退出时先注销探针，由加载器释放其原厂模块依赖。

长期源码路线是 [r44p1 补丁](../../patches/kbase/0002-r44p1-use-current-task-tgid.patch)。它以 `get_pid(task_tgid(current))` 获取同一线程组的引用，无运行时探针。原厂驱动重建和替换仍取决于精确内核源码和验收过的启动镜像。历史的运行中卸载与驱动替换有内核故障记录。参见 启动链与回退记录 和 Mali 故障记录。

## 离线构建

在 Kubuntu 使用已完成 Kbuild 的 ARM64 内核输出、Clang r487747c、GNU binutils、kmod、bpftool 和 Python 3。此处使用 OnePlusOSS 内核源码 `c90a943feed12176302cd479087bf7aa955486e4` 与内核输出 `6.1.134-android14-11-o-g64347b9905bc` 的副本。构建目标为设备内核 `6.1.134-android14-11-o-gd252f36df142-dsext`。

```bash
scripts/build-opd2407-mali-pidns.sh \
  "$kernel_src" "$prepared_kernel_out" "$clang_bin" \
  "$device_btf" "$dsext_elf" "$stock_mali_ko" "$new_output_dir"
```

- `device_btf` 为该内核的 `/sys/kernel/btf/vmlinux`。原始文件 SHA-256 为 `3a53a0d82c5e032f41195066ff355303d32a8209ddeb9e0a50475e2bb833080e`。
- `dsext_elf` 由 A 槽已备份的 dsext 启动镜像 kernel payload（SHA-256 `28caa66bb7cb7edc9b1a584bd6a6fac44a6ec8b45dcdf37fdf8df94ca0272cf5`）经 `vmlinux-to-elf` 提交 `300aa607c34a44701604e99827b9bd4aa3a65144` 恢复。恢复产物 SHA-256 为 `c3aab600aee95f9bec27a1fdcbee1f9488bcfc459c982be2a2aaa4a7f44b877f`。参见 启动镜像记录。
- `stock_mali_ko` 为原厂 `mali_kbase_mt6897_r44.ko`，SHA-256 `de21419f26644dd96a182881d4c1bcc1a98cc568b19c654526deea6a35fa347f`。实机加载模块的 `srcversion` 为 `3E59E72FC8E9374F3A341D3`，build ID 为 `e68d60569bc64bfb45be28b652d73de45ca7c274`。设备 sysfs 中 build ID note 的 SHA-256 是 `a232cebb8af61c8260106908fdc1776d896ea43a084232468c48e07de397d832`。

构建脚本移除与编译树基准 type ID 绑定的可选 split BTF。校验脚本比较 15 种相关 BTF 布局，并与恢复内核的导出表、原厂 Mali 的导出表核对全部 17 项 import CRC。功能 vermagic 后缀为 `SMP preempt mod_unload modversions aarch64`。本次构建的 SHA-256 为 `4cde3494f2d3cab75677ddcf396c1f1f0114f2891b99764940a887aa6b76ebca`。输出目录及工具链的调试路径可能引起不同文件哈希，各次构建以自身的 `verified.sha256` 为准。

## 设备验收

先复核到手设备的 release、BTF、原厂 KO 文件哈希、已加载模块的 build ID 与 srcversion。相同的 kernel release 可能来自不同构建。设备证据对应 boot ID `50e7abcc-e17f-4939-b7fc-5cd3cc7bde55`。设备候选与当前启动链的兼容性校验均为离线结果。

试载时先使用默认 disabled 模式，并核对内核日志出现 `context caller verified (disabled)`、`active=N`、`translated=0`。卸下候选后，再用独立、临时的启用试验跑同一个 PID namespace 中的负对照和正向 PanVK context 测试。按 `translated` 计数确认命中，核对 Android 原生 GPU 和内核日志，最后卸下候选。该模块只适用上述设备和构建组合。
