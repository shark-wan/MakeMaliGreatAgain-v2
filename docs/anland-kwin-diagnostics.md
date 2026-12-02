# Anland KWin Error Diagnostics

`patches/anland/0002-kwin-transition-diagnostics.patch` targets the KWin 6.3.6
Anland backend shipped by Anland 5.24. The patch chain is verified by
`scripts/build-anland-debs.sh --verify-source` after the pinned Anland KWin
overlay patch.

Fallback logs name the KWin callsite and are emitted only when the backend
enters fallback. Session invalidation logs include the source and generation
change, and are deduplicated by generation. Buffer import logs identify the
failing import stage once per failed-import period; a complete successful import
clears that error state. Repeated missing-target and transport-reopen errors
are similarly limited to one log per error period. Import diagnostics retain
the original format, dimensions, buffer index and GL error details, with the
source appended. HDR scene texture, framebuffer and PQ encoder failures use a
separate HDR render-target error state and preserve their original GL context.

Commit drops with reason `2` are named `ANLAND_SCENE_DROP_INVALIDATED`.
Superseded commits are not logged, since they can occur during normal frame
submission. Scene-event handling remains unchanged.

The patch changes diagnostics only. It does not alter presentation, fences,
synchronization, session ownership, or buffer management. `--verify-source`
validates cached source hashes, extracts the pinned Debian source archives into
its temporary output directory, then dry-runs and applies the complete KWin and
Xwayland patch chain without bootstrapping a rootfs or accessing a device.
