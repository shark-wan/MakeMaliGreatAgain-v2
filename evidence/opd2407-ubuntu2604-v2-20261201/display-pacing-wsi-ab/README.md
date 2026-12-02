# OPD2407 paired Android presentation

The current Ubuntu Mesa 27 session ran the same full-screen Zink workload
at 2800×2000 with the original Anland 5.24 in front and a 144 Hz
SurfaceFlinger pacesetter. The ABBA order changes only the client WSI path.
Each trace matched at least 125 presents from Anland's BLAST SurfaceView
to SurfaceFlinger frame events by their exact present timestamp.

| Run | Client WSI | Client FPS | Matched presents | Present interval p50 / p95 | Queue to present p50 / p95 |
| --- | --- | ---: | ---: | ---: | ---: |
| 01 | SHM | 18 | 126 | 13.931 / 48.460 ms | 17.580 / 28.843 ms |
| 02 | DMA-BUF | 87 | 125 | 13.782 / 20.838 ms | 16.329 / 21.093 ms |
| 03 | DMA-BUF | 83 | 126 | 13.831 / 20.775 ms | 16.325 / 20.154 ms |
| 04 | SHM | 19 | 126 | 27.705 / 48.531 ms | 16.336 / 24.617 ms |

The order and the two samples per path are retained. Client FPS describes
glmark2 swaps. Presentation intervals describe Android display events in
the sampled ring. The captured layer exposed present-time matches and
queue times. Acquire-to-present could not be measured. The GPU guard
reported no matching fault in any run.

```bash
scripts/capture-mmga-v2-anland-pacing.sh --wayland-buffer shm mmga-v2 "$trace_processor" build/pacing-shm
scripts/capture-mmga-v2-anland-pacing.sh --wayland-buffer dmabuf mmga-v2 "$trace_processor" build/pacing-dmabuf
```

[SHM matched frames](01-shm/matched.tsv) ·
[DMA-BUF matched frames](02-dmabuf/matched.tsv) ·
Concurrent DMA-BUF test
