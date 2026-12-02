/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MMGA_AB24_EGL_FENCE_H
#define MMGA_AB24_EGL_FENCE_H

#include <EGL/egl.h>
#include <stdbool.h>

bool mmga_egl_fence_wait_supported(EGLDisplay display);
/* Takes ownership of fd, even on failure. Enqueues a wait on the current context. */
bool mmga_egl_wait_fence(EGLDisplay display, int fd);
/* Flushes the current context and returns an owned sync_file, or -1. */
int mmga_egl_export_fence(EGLDisplay display);

#endif
