// SPDX-License-Identifier: MIT
#define _GNU_SOURCE
#include <dlfcn.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>

#include <va/va.h>

/* Test preload for the single decoder context used by probe-prime2-decode. */
static VAStatus (*begin_picture)(VADisplay, VAContextID, VASurfaceID);
static VAStatus (*end_picture)(VADisplay, VAContextID);
static _Thread_local VASurfaceID target = VA_INVALID_SURFACE;

__attribute__((constructor)) static void
resolve_va(void)
{
    begin_picture = dlsym(RTLD_NEXT, "vaBeginPicture");
    end_picture = dlsym(RTLD_NEXT, "vaEndPicture");
}

static uint64_t
monotonic_ns(void)
{
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0)
        return 0;
    return (uint64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

VAStatus
vaBeginPicture(VADisplay display, VAContextID context, VASurfaceID surface)
{
    if (!begin_picture)
        return VA_STATUS_ERROR_OPERATION_FAILED;
    VAStatus status = begin_picture(display, context, surface);
    target = status == VA_STATUS_SUCCESS ? surface : VA_INVALID_SURFACE;
    return status;
}

VAStatus
vaEndPicture(VADisplay display, VAContextID context)
{
    if (!end_picture)
        return VA_STATUS_ERROR_OPERATION_FAILED;
    const uint64_t start_ns = monotonic_ns();
    VAStatus status = end_picture(display, context);
    const uint64_t done_ns = monotonic_ns();
    fprintf(stderr, "prime2-submit context=%#x surface=%#x status=%d"
            " start_ns=%" PRIu64 " done_ns=%" PRIu64 "\n",
            context, target, status, start_ns, done_ns);
    target = VA_INVALID_SURFACE;
    return status;
}
