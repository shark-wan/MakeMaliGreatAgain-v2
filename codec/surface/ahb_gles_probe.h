/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MMGA_AHB_GLES_PROBE_H
#define MMGA_AHB_GLES_PROBE_H

#include <stdbool.h>
#include <android/hardware_buffer.h>

bool mmga_ahb_gles_sample(AHardwareBuffer *buffer, int frame);
int mmga_ahb_gles_render_fenced(AHardwareBuffer *source, AHardwareBuffer *target,
                              int width, int height, int release_fd);
void mmga_ahb_gles_finish(void);
void mmga_ahb_gles_cleanup(void);

#endif
