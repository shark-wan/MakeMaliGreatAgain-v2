# PanVK CSF provoking-vertex helper 地址

当前固定 Mesa `5a07217f034b3e50d8c7c7794f97a2df1742613b` 的
`get_fb_descs()` 在 provoking-vertex 模式尚未确定时生成调用辅助命令流的
CSF 指令。辅助地址来自 `fns_bo->addr.dev`，存入 `uint32_t fn_addr`
时会丢失高 32 位，即使随后调用的是 `cs_move64_to()`。Android kbase 的
高位 SAME_VA 需要保留。可将局部地址变量改为 `uint64_t`，现有指令序列
和同步策略保持原状。

[DroidDeck 的原始修复](https://github.com/emir34-34/DroidDeck/commit/8f18a5ad)
在 Mali-G720 上将同一代码与 CS frontend translation fault、随后多个队列
超时关联。[独立移植](https://github.com/The412Banner/droiddeck-nonadreno-drivers/blob/421d99e4ef2b2cf0e2e51728bdc28225fc38c51a/patches/panvk_csf_provoking_vertex_u64.py)
也只扩宽同一个变量。OPD2407 的既有记录
显示 KWin context 的多个 CSF group 故障及后续 KCPU fence timeout。
本机首先保留下来的状态为 `CS_BUS_FAULT`，缺少能将该次故障与
`fn_addr` 对上的首个 CS frontend fault 或命令流证据。

[Droidspaces-Mali](https://github.com/ravindu644/Droidspaces-Mali/tree/4b8f978c38bd7c0c34a16d588aca362c2c1086d0)
另有 MT6835/r38p1 的 PID namespace 修复和 Anland legacy KWin 的补画、
空闲帧率修复。前者直接引用线程组 leader 及其生命周期引用，适合与
OPD2407 的 r44p1 源码逐处比对。后两者分别面向 catch-up buffer 闪烁
与空闲时的重复渲染，可以在恢复正常上屏后单独验证。
