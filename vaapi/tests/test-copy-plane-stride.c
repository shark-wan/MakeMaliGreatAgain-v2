// SPDX-License-Identifier: GPL-3.0-or-later
#include <assert.h>

#include "tva_copy_plane.h"

static void
check_plane(size_t row_bytes, size_t src_stride, size_t dst_stride)
{
    enum { rows = 4, src_offset = 1, dst_offset = 2, padding = 0xbd };
    uint8_t src[src_offset + (rows - 1) * src_stride + row_bytes];
    uint8_t dst[dst_offset + (rows - 1) * dst_stride + row_bytes + 1];
    memset(src, 0xee, sizeof(src));
    memset(dst, padding, sizeof(dst));

    for (size_t row = 0; row < rows; ++row)
        for (size_t col = 0; col < row_bytes; ++col)
            src[src_offset + row * src_stride + col] = (uint8_t)(row * 32 + col);

    tva_copy_plane_rows(dst + dst_offset, dst_stride, src + src_offset,
                        src_stride, row_bytes, rows);

    assert(dst[0] == padding && dst[1] == padding);
    assert(dst[sizeof(dst) - 1] == padding);
    for (size_t row = 0; row < rows; ++row) {
        size_t dst_row = dst_offset + row * dst_stride;
        for (size_t col = 0; col < row_bytes; ++col)
            assert(dst[dst_row + col] == (uint8_t)(row * 32 + col));
        if (row + 1 < rows)
            for (size_t col = row_bytes; col < dst_stride; ++col)
                assert(dst[dst_row + col] == padding);
    }
}

int main(void)
{
    check_plane(10, 10, 10);
    check_plane(10, 16, 16);
    check_plane(10, 16, 20);
    check_plane(10, 16, 10);
    check_plane(10, 10, 16);
    return 0;
}
