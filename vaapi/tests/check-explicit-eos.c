// SPDX-License-Identifier: MIT
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <va/va.h>

/* Preload in the single-decoder FFmpeg CLI control run. */
static const char eos_name[] = "mmgaVaDecodeEndOfStreamV1";
typedef VAStatus (*EndOfStream)(VADisplay, VAContextID);
typedef VAPrivFunc (*GetFunction)(VADisplay, const char *);
typedef VAStatus (*BeginPicture)(VADisplay, VAContextID, VASurfaceID);
typedef VAStatus (*DestroyContext)(VADisplay, VAContextID);

static _Thread_local VASurfaceID last_surface = VA_INVALID_ID;

static void expect(const char *check, VAStatus actual, VAStatus expected)
{
    fprintf(stderr, "mmga eos-contract %s actual=%d expected=%d\n",
            check, actual, expected);
    if (actual != expected)
        exit(EXIT_FAILURE);
}

static EndOfStream driver_eos(VADisplay display)
{
    GetFunction get = (GetFunction)dlsym(RTLD_NEXT, "vaGetLibFunc");
    return (EndOfStream)(void (*)(void))get(display, eos_name);
}

static VAStatus check_eos(VADisplay display, VAContextID context)
{
    EndOfStream eos = driver_eos(display);
    if (last_surface == VA_INVALID_ID)
        exit(EXIT_FAILURE);
    expect("null_display", eos(NULL, context), VA_STATUS_ERROR_INVALID_DISPLAY);
    expect("invalid_handle", eos(display, VA_INVALID_ID), VA_STATUS_ERROR_INVALID_CONTEXT);
    expect("surface_handle", eos(display, last_surface), VA_STATUS_ERROR_INVALID_CONTEXT);
    expect("terminal", eos(display, context), VA_STATUS_SUCCESS);
    expect("repeat", eos(display, context), VA_STATUS_SUCCESS);

    BeginPicture begin = (BeginPicture)dlsym(RTLD_NEXT, "vaBeginPicture");
    expect("submit_after_terminal", begin(display, context, last_surface),
           VA_STATUS_ERROR_OPERATION_FAILED);
    return VA_STATUS_SUCCESS;
}

VAPrivFunc vaGetLibFunc(VADisplay display, const char *name)
{
    GetFunction get = (GetFunction)dlsym(RTLD_NEXT, "vaGetLibFunc");
    VAPrivFunc function = get(display, name);
    if (function && !strcmp(name, eos_name))
        return (VAPrivFunc)(void (*)(void))check_eos;
    return function;
}

VAStatus vaBeginPicture(VADisplay display, VAContextID context, VASurfaceID surface)
{
    BeginPicture begin = (BeginPicture)dlsym(RTLD_NEXT, "vaBeginPicture");
    VAStatus status = begin(display, context, surface);
    if (status == VA_STATUS_SUCCESS) {
        if (last_surface == VA_INVALID_ID) {
            EndOfStream eos = driver_eos(display);
            if (!eos)
                exit(EXIT_FAILURE);
            expect("open_picture", eos(display, context), VA_STATUS_ERROR_OPERATION_FAILED);
        }
        last_surface = surface;
    }
    return status;
}

VAStatus vaDestroyContext(VADisplay display, VAContextID context)
{
    DestroyContext destroy = (DestroyContext)dlsym(RTLD_NEXT, "vaDestroyContext");
    VAStatus status = destroy(display, context);
    if (status == VA_STATUS_SUCCESS) {
        EndOfStream eos = driver_eos(display);
        if (!eos)
            exit(EXIT_FAILURE);
        expect("destroyed_context", eos(display, context), VA_STATUS_ERROR_INVALID_CONTEXT);
    }
    return status;
}
