# MPV VA-API copy 验收

实测日期：2026-11-25 UTC。环境为 Debian 13.8 ARM64、MPV 0.40.0、
libva 2.22.0、`termuxva` bridge 用户态驱动。使用只读
`/usr/lib/aarch64-linux-gnu/libtva_drm_shim_wayland.so` 暴露
`/dev/dri/card0` 的受控 render-node 视图，设备 daemon socket 为
`/tmp/mmga-vaapi-20261125/run/termux-va.sock`。

## 结果

- 96x96、5 帧 codec fixture：`Using hardware decoding (vaapi-copy)`，
  socket 请求 `shm=1`，禁止软件回退后退出 0。
- 软件生成 1280x720、30 帧 AVC：`Using hardware decoding (vaapi-copy)`，
  `--hwdec-software-fallback=no`，退出 0。
- `vo=image` 写出 30 张 1280x720 PNG；30 张 SHA-256 均不同。
- 日志明确 `tva-client: ... 1280x720 shm=1`。因此这是可用的 VA-API
  copy 解码和帧回读路径，**不是** PRIME2/零拷贝路径；后端仍为 CPU surface。

## 复验

```sh
clients/mpv/scripts/run-mpv-vaapi-copy.sh
```

脚本只在 `.tmp/` 生成短 H.264 fixture、日志和 PNG，不启动或修改
termux-va daemon。日志同时保留在 `clients/evidence/`。
