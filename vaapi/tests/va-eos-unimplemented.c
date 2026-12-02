// SPDX-License-Identifier: MIT
#include <stdio.h>
#include <va/va.h>

/* Diagnostic driver replacement for the versioned VA entry point. */
VAStatus mmgaVaDecodeEndOfStreamV1(VADisplay display, VAContextID context)
{
    (void)display;
    fprintf(stderr, "eos fixture: context=%u status=VA_STATUS_ERROR_UNIMPLEMENTED\n", context);
    return VA_STATUS_ERROR_UNIMPLEMENTED;
}
