# AB24 AFBC fence investigation

The device matrix
shows stale AFBC samples with Linux EGL server wait, while an explicit
Linux CPU sync_file wait passed. The same bidirectional EGL test passed
its first linear AB24 run. These are short targeted probes.

In the source for the installed candidate, DRI's server wait calls
Zink's `zink_fence_server_sync`, which queues a Vulkan semaphore wait at
`VK_PIPELINE_STAGE_ALL_COMMANDS_BIT`. On the PanVK kbase path, an
imported sync_file has a poll-backed waiter, not same-queue CSF seqnos.
The queue falls back to a CPU wait for imports it cannot express via
same-queue seqnos. Calling EGL server wait therefore does not, by itself,
establish that the cross-driver wait runs on GPU hardware.

In that path, PanVK captures `latest_flush` when assembling the submit,
before resolving the CPU semaphore wait. The CSF wrapper uses it for
its pre-CALL clean/invalidate. The diagnostic patch tests a cache-flush
hypothesis: after a CPU wait it passes ID zero to the ring wrapper, the
existing conservative path used by the wrapper when taking CSF seqno waits.
The switch is off by default and this patch is not in the normal PanVK
patch stack. This experiment distinguishes a flush-ID effect from the
possibility that Linux didn't wait on the producer fence at all.

The Kubuntu candidate was built from an isolated copy of the packaged
driver's `source.DyzsEk0f` snapshot, recompiled just the v11
`csf_panvk_vX_gpu_queue.c.o` using its Meson compile database, and linked
with the same DSO link command minus the build RUNPATH. The original
DSO's build ID is `86e08078c2390908290aaffcaf540f03c1ff25e3`; the
diagnostic DSO's SHA-256 is
`957bc74994790d05e5e307aeabc328270ae5d836fed51c85cdbe58144f9400fd`.

The original A/B compared the same DSO with `MMGA_AB24_GPU_SYNC=1`,
`MMGA_AB24_MODIFIER=afbc` and `PANVK_KBASE_FORCE_WAIT_CACHE_FLUSH`
set first to `0` and then `1`. Pass the DSO path and hash via
`MMGA_AB24_PANVK_DSO` and `MMGA_AB24_PANVK_SHA256`. No installed Mesa
file changed. The device result
was inconclusive: one run passed with the switch off and one with it on,
then a second switch-on run triggered a GPU shareability fault. The
guard aborted and this candidate must not be used as an AFBC fix.
