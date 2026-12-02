/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <assert.h>
#include <limits.h>

#include "../probe/hevc_p010_layout.h"

int main(void)
{
    struct p010_layout layout;
    const size_t tight = 49152;
    assert(p010_buffer_layout(tight, 128, 128, 256, 128, 0, 0, &layout));
    assert(layout.pitch == 256 && layout.y_offset == 0 && layout.uv_offset == 32768 && layout.row_bytes == 256);
    assert(!p010_buffer_layout(tight - 1, 128, 128, 256, 128, 0, 0, &layout));

    const size_t padded = 107400;
    assert(p010_buffer_layout(padded, 194, 130, 512, 144, 2, 2, &layout));
    assert(layout.pitch == 512 && layout.y_offset == 1028 && layout.uv_offset == 74244 && layout.row_bytes == 388);
    assert(!p010_buffer_layout(padded - 1, 194, 130, 512, 144, 2, 2, &layout));
    assert(!p010_buffer_layout(padded, 193, 130, 512, 144, 2, 2, &layout));
    assert(!p010_buffer_layout(padded, 194, 129, 512, 144, 2, 2, &layout));
    assert(!p010_buffer_layout(padded, 194, 130, 512, 144, 1, 2, &layout));
    assert(!p010_buffer_layout(padded, 194, 130, 512, 144, 2, 1, &layout));
    assert(!p010_buffer_layout(padded, 194, 130, 512, 144, 64, 2, &layout));
    assert(!p010_buffer_layout(padded, 194, 130, 512, 144, 2, 16, &layout));
    assert(!p010_buffer_layout(padded, 194, 130, 386, 144, 0, 0, &layout));
    assert(!p010_buffer_layout(padded, 194, 130, 512, 129, 0, 0, &layout));
    assert(!p010_buffer_layout(padded, 194, 130, INT_MAX - 1, INT_MAX, 0, 0, &layout));
    return 0;
}
