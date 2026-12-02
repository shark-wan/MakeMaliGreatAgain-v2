/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MMGA_HEVC_P010_LAYOUT_H
#define MMGA_HEVC_P010_LAYOUT_H

#include <stdbool.h>
#include <stddef.h>

struct p010_layout {
    size_t pitch;
    size_t y_offset;
    size_t uv_offset;
    size_t row_bytes;
};

static inline bool p010_buffer_layout(size_t bytes, int width, int height, int pitch, int slice,
                                      int left, int top, struct p010_layout *layout)
{
    if (width <= 0 || height <= 0 || pitch <= 0 || slice < height ||
        left < 0 || top < 0 || ((width | height | pitch | left | top) & 1) ||
        width > pitch / 2 || left > pitch / 2 - width || top > slice - height ||
        (size_t)slice > bytes / (size_t)pitch)
        return false;

    size_t row_bytes = 2 * (size_t)width;
    size_t y_bytes = (size_t)slice * (size_t)pitch;
    size_t uv_first = (size_t)top / 2;
    size_t uv_last = uv_first + (size_t)height / 2 - 1;
    size_t left_bytes = 2 * (size_t)left;
    size_t uv_bytes = bytes - y_bytes;
    size_t row_end = left_bytes + row_bytes;
    if (uv_bytes < row_end || uv_last > (uv_bytes - row_end) / (size_t)pitch)
        return false;

    *layout = (struct p010_layout) {
        .pitch = (size_t)pitch,
        .y_offset = (size_t)top * (size_t)pitch + left_bytes,
        .uv_offset = y_bytes + uv_first * (size_t)pitch + left_bytes,
        .row_bytes = row_bytes,
    };
    return true;
}

#endif
