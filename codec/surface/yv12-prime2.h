/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MMGA_YV12_PRIME2_H
#define MMGA_YV12_PRIME2_H

#include <va/va.h>

#include "block-model-yv12.h"

/* Borrows source_fd and returns a distinct owned FD on success. */
int yv12_prime2_roundtrip(VADisplay display, const struct mmga_yv12_frame *frame, int source_fd);

#endif
