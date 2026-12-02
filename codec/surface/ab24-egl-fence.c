/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "ab24-egl-fence.h"

#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <string.h>
#include <unistd.h>

static bool has_extension(EGLDisplay display, const char *name)
{
    const char *extensions = eglQueryString(display, EGL_EXTENSIONS);
    if (!extensions)
        return false;
    size_t length = strlen(name);
    for (const char *hit = extensions; (hit = strstr(hit, name)); hit += length)
        if ((hit == extensions || hit[-1] == ' ') &&
            (hit[length] == '\0' || hit[length] == ' '))
            return true;
    return false;
}

bool mmga_egl_fence_wait_supported(EGLDisplay display)
{
    return has_extension(display, "EGL_ANDROID_native_fence_sync") &&
           has_extension(display, "EGL_KHR_wait_sync");
}

bool mmga_egl_wait_fence(EGLDisplay display, int fd)
{
    PFNEGLCREATESYNCKHRPROC create = (PFNEGLCREATESYNCKHRPROC)eglGetProcAddress("eglCreateSyncKHR");
    PFNEGLDESTROYSYNCKHRPROC destroy = (PFNEGLDESTROYSYNCKHRPROC)eglGetProcAddress("eglDestroySyncKHR");
    PFNEGLWAITSYNCKHRPROC wait = (PFNEGLWAITSYNCKHRPROC)eglGetProcAddress("eglWaitSyncKHR");
    if (!mmga_egl_fence_wait_supported(display) || !create || !destroy || !wait) {
        close(fd);
        return false;
    }
    const EGLint attributes[] = {EGL_SYNC_NATIVE_FENCE_FD_ANDROID, fd, EGL_NONE};
    /* EGL owns fd once passed to eglCreateSyncKHR. */
    EGLSyncKHR sync = create(display, EGL_SYNC_NATIVE_FENCE_ANDROID, attributes);
    if (sync == EGL_NO_SYNC_KHR)
        return false;
    bool queued = wait(display, sync, 0) == EGL_TRUE;
    return destroy(display, sync) == EGL_TRUE && queued;
}

int mmga_egl_export_fence(EGLDisplay display)
{
    PFNEGLCREATESYNCKHRPROC create = (PFNEGLCREATESYNCKHRPROC)eglGetProcAddress("eglCreateSyncKHR");
    PFNEGLDESTROYSYNCKHRPROC destroy = (PFNEGLDESTROYSYNCKHRPROC)eglGetProcAddress("eglDestroySyncKHR");
    PFNEGLDUPNATIVEFENCEFDANDROIDPROC duplicate =
        (PFNEGLDUPNATIVEFENCEFDANDROIDPROC)eglGetProcAddress("eglDupNativeFenceFDANDROID");
    if (!has_extension(display, "EGL_ANDROID_native_fence_sync") || !create || !destroy || !duplicate)
        return -1;
    EGLSyncKHR sync = create(display, EGL_SYNC_NATIVE_FENCE_ANDROID, NULL);
    if (sync == EGL_NO_SYNC_KHR)
        return -1;
    glFlush();
    int fd = duplicate(display, sync);
    destroy(display, sync);
    return fd;
}
