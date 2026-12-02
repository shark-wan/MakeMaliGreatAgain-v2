# Droidspaces-Mali libhybris 与 Anland 5.24 可复用边界

本次固定 [ravindu644/Droidspaces-Mali](https://github.com/ravindu644/Droidspaces-Mali/tree/4b8f978c38bd7c0c34a16d588aca362c2c1086d0)
`4b8f978c38bd7c0c34a16d588aca362c2c1086d0`。上游实机是
Galaxy A16 / MT6835 / Mali-G57 MC2。项目让 KWin 走 libhybris EGL，应用走
同进程 libhybris Vulkan + Zink，经线性 DMA-BUF 交给 Anland。它作为
原厂 GPU Vulkan 的候选路径可避免 MaliBridge 的客户端/服务端命令转发。
OPD2407 / Mali-G615 / r44p1 上仍需验证 bionic 兼容、内存需要的
usage 和实际显示延迟。

## 与 PanVK 主线直接相关

- [Anland legacy 的 KWin 6.3 空闲修复](https://github.com/ravindu644/Droidspaces-Mali/blob/4b8f978c38bd7c0c34a16d588aca362c2c1086d0/patches/anland/0003-kde-stop-rendering-an-idle-desktop-at-the-full-refre.patch)
  将空损伤 present、buffer-ready 唤醒和旋转 slot 补画一起处理。上游记录
  idle 从约 60 FPS 降到五秒一帧，动画保持按 vblank 提交。该修改可独立于
  libhybris 验证。比较 OPD2407 现有 KWin 的静态桌面、移动光标、窗口淡出
  和全屏更新时，需同时采集各 slot paint/commit、presentation feedback
  和触摸唤醒，防止只降低 idle 数字却遮住旋转缓冲旧帧。
- [Mesa 25.0.7 的 Zink sync-file export 修复](https://github.com/ravindu644/Droidspaces-Mali/blob/4b8f978c38bd7c0c34a16d588aca362c2c1086d0/patches/mesa/0001-zink-don-t-leak-the-dma-buf-fd-when-exporting-its-sy.patch)
  修的是导出 ioctl 失败时的 DMA-BUF fd，以及 semaphore import 失败时的
  sync-file fd。当前 Kopper 构建的 `zink_screen_export_dmabuf_semaphore()`
  已具备这两处 close。此前 OPD2407 KWin 的大量 sync_file 需要定位
  其他创建或保留点。

## 原厂 Vulkan 候选的代价

上游 [DMA-heap Vulkan export emulation](https://github.com/ravindu644/Droidspaces-Mali/blob/4b8f978c38bd7c0c34a16d588aca362c2c1086d0/patches/libhybris/0021-hybris-vulkan-emulate-dma-buf-export-through-dma-hea.patch)
导入 `/dev/dma_heap/system` 分配的 fd，再通过 wrapper 跟踪并复制
fd 引用。这里复制的是文件描述符。上游对图像加速采用线性分配，
未覆盖 OPD2407 的 AFBC 和 MediaCodec 私有 NV12 modifier。它还含有
Zink feature 降级和图形兼容补丁，离屏吞吐接近原厂不能直接外推到
桌面帧延迟。实验应固定实际设备、FNV/图像正确性、Vulkan 扩展及
内存契约，再用当前 Kopper 同源 workload 做对照。

[MT6835/r38p1 PID 引用修复](https://github.com/ravindu644/Droidspaces-Mali/blob/4b8f978c38bd7c0c34a16d588aca362c2c1086d0/patches/kernel/0001-mali_kbase-r38p1-create-contexts-from-inside-a-pid-n.patch)
提供了另一设备的对应证据。本仓已按 r44p1 上下文维护独立补丁；
仍需用当前 boot 的 bionic 与 glibc 调用验证，仅凭上游模块热换记录
不能确定 G615 的 ABI 或对应 live 模块可装载。
