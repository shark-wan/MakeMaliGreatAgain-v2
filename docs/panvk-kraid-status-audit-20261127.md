# PanVK/kbase 与 Kraid 编译器状态审计（2026-11-27）

## 结论

当前工程已经在专用 host-PID Debian 13 rootfs 路径上运行并验证了 PanVK on kbase；但当前构建不是 Mesa 27 Kraid 编译器分支，也没有启用 Kraid 编译器。

## 证据

- `scripts/build-panvk.sh` 固定 `panvk-kbase-android` 提交
  `cf70e02b918e1864cbcd746a7fefa57b96c673ce`，并固定 Mesa
  `5a07217f034b3e50d8c7c7794f97a2df1742613b`、profile
  `g615-v11-csf`，配置 `-Dvulkan-drivers=panfrost`
  和 `-Dpanfrost-kmds=kbase`。
- `CanKaoProjects/zenithblue-oss/panvk-kbase-android/sources.lock` 将该源码标为
  `mesaVersion=26.3.0-devel`、`mesaBranch=main`、`pinnedOn=2026-09-18`，不是 Mesa 27 pin。
- 实际构建目录 `build/panvk/source.7Qqq6gXI/mesa/VERSION` 为
  `26.3.0-devel`；Meson 配置 `panfrost-rust=false`，构建文件中没有 Kraid
  编译目标。源码树虽然包含 `src/panfrost/compiler/kraid/`，但这不代表该组件已编译或运行。
- `docs/anland-rootfs-hostpid-smoke-20261126.md` 记录的真实 rootfs smoke 结果为
  `driverID=DRIVER_ID_MESA_PANVK`、`Mali-G615 MC6`、`PanVK-kbase dev
  (Mesa 26.3.0-devel (git-5a07217f03))`。这证明 host-PID 路径的 Vulkan ICD 和
  kbase 初始化成功，但不等于 Wayland/Anland/KWin 最终验收完成。
- 最新提交 `314e66d` 只新增 kbase sync-file waiter 释放补丁并把它加入构建脚本，
  没有改变 Mesa source pin，也没有启用 Kraid。

## 运行边界

普通 Droidspaces 嵌套 PID namespace 仍有 `KBASE_IOCTL_SET_FLAGS`/`ENOMEM` 失败，
README 记录的默认 Vulkan 仍可能回退到 `llvmpipe`。因此“PanVK on kbase 已在
host-PID 验证路径成立”，但不能表述为“所有普通容器入口和最终 KDE/Anland 输出
已经稳定运行”。
