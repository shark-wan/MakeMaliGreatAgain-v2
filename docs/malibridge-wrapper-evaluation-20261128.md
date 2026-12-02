# MaliBridge and Bionic Vulkan wrapper audit (2026-11-28)

## Scope

This audit reviewed the local reference checkouts available in the project. It is a source-architecture assessment only: neither alternative was built for OPD2407, staged into Droidspaces, or benchmarked against the current PanVK/Zink build.

| Checkout | Fixed revision | Observed source |
|---|---|---|
| ASEbrahim/MaliBridge | 34542a9c4d9ee1fc83f30737d21587354cb68a2b | GPL-3.0-or-later client/server Vulkan bridge integrated into DroidDeck Mali; the Android-side server loads the selected system Vulkan implementation. |
| leegao/bionic-vulkan-wrapper | 3abf48704a4d9303967a0811c0dc8ff8567d613b | The checked-out branch is a Mesa source tree; its README identifies Mesa as the project. This snapshot did not contain a standalone Bionic-to-Vulkan forwarding implementation. |

## MaliBridge transport and WSI

The client encodes vkCmd operations locally into a command-buffer stream and sends it when vkEndCommandBuffer completes, rather than making one socket round trip per vkCmd. The client uses a Unix-domain socket per thread, mirrored by server threads, and batches asynchronous requests. The batching implementation documents a roughly 100 microsecond flush deadline for queued asynchronous operations. The server invokes the selected Vulkan implementation from the Android-side process.

MaliBridge also has code paths for Wayland DMA-BUF presentation and shared-memory fallback, plus synchronization mirroring and DMA-BUF fence handling. This is useful reference material for request batching, buffer lifecycle, and WSI design, but it is not a drop-in Mesa ICD or an Anland backend. The checked-in README targets DroidDeck Mali, whose lifecycle and Android-side server are not present in a standard Droidspaces container.

The transport is a plausible performance-fallback experiment because GPU work executes through the native Android Vulkan implementation. However, the extra client serialization, socket transport, server dispatch, synchronization mirroring, and queued-request delay can affect CPU-side latency and frame pacing even if GPU execution time approaches the proprietary driver. It must therefore be tested with the same GPU workloads and end-to-end present metrics; the source alone does not establish low-latency performance on OPD2407.

No MaliBridge source was copied into the project. Its client code is GPL-3.0-or-later, so any future reuse must preserve the license and be reviewed as a separate component rather than silently merged into the Mesa/PanVK stack.

## Bionic-named checkout

The local bionic-vulkan-wrapper checkout is a shallow, clean Mesa tree at the recorded revision, with branch name wrapper. Its README describes the Mesa 3D Graphics Library and the source repository as Mesa upstream. The checkout search did not reveal a Bionic Vulkan forwarding layer. Do not treat the repository name by itself as evidence of an available runtime wrapper; if a different branch or project was intended, resolve and review that exact source before building.

## Decision

Keep direct PanVK-on-kbase + Zink as the primary route. The existing offscreen compute A/B reports PanVK GPU timestamps 10.5–21.1 times the Android driver for one specific integer-recurrence microbenchmark, so the performance requirement is not met. That workload does not prove the same ratio for graphics or full frames, and the result does not identify a root cause.

The next fair fallback comparison should use a separate MaliBridge-backed native-driver client/server prototype only after:
1. recording an OPD2407-compatible Android server startup and socket/FD security contract;
2. proving the same Mali-G615 device, shader inputs, output hashes, fences, and DMA-BUF lifecycle;
3. comparing CPU submit, GPU timestamps, frame pacing, accepted present, and displayed pixels against the current PanVK build; and
4. including protocol/license and rollback boundaries in the package design.

Until that A/B exists, neither this audit nor upstream device/game reports justify replacing the current primary path.
