// SPDX-License-Identifier: MIT
//
// Standalone evidence probe for KWin's Anland no-render-node contract.
// It uses a caller-supplied card0 path (normally a private temporary node)
// and never modesets or changes the node's mode/owner.

#define _GNU_SOURCE
#include <drm_fourcc.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <fcntl.h>
#include <gbm.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>
#include <xf86drm.h>

#ifndef EGL_PLATFORM_SURFACELESS_MESA
#define EGL_PLATFORM_SURFACELESS_MESA 0x31DD
#endif
#ifndef EGL_DRM_DEVICE_FILE_EXT
#define EGL_DRM_DEVICE_FILE_EXT 0x3233
#endif
#ifndef EGL_DRM_RENDER_NODE_FILE_EXT
#define EGL_DRM_RENDER_NODE_FILE_EXT 0x3377
#endif

static bool has_extension(const char *extensions, const char *name)
{
    if (!extensions) {
        return false;
    }
    const size_t length = strlen(name);
    for (const char *p = extensions; (p = strstr(p, name)); p += length) {
        const bool left = p == extensions || p[-1] == ' ';
        const bool right = p[length] == '\0' || p[length] == ' ';
        if (left && right) {
            return true;
        }
    }
    return false;
}

static int fail(const char *what)
{
    fprintf(stderr, "FAIL: %s\n", what);
    return EXIT_FAILURE;
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: %s CARD0\n", argv[0]);
        return 2;
    }

    struct stat st;
    if (stat(argv[1], &st) != 0 || !S_ISCHR(st.st_mode) || major(st.st_rdev) != 226) {
        return fail("card0 is not a DRM character device");
    }

    int fd = open(argv[1], O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        perror("open card0");
        return EXIT_FAILURE;
    }

    drmVersionPtr version = drmGetVersion(fd);
    if (!version) {
        close(fd);
        return fail("drmGetVersion");
    }
    printf("DRM driver: %s\n", version->name);
    drmFreeVersion(version);

    uint64_t prime = 0;
    uint64_t timeline = 0;
    const int primeResult = drmGetCap(fd, DRM_CAP_PRIME, &prime);
    const int timelineResult = drmGetCap(fd, DRM_CAP_SYNCOBJ_TIMELINE, &timeline);
    printf("DRM_CAP_PRIME: result=%d value=%" PRIu64 "\n", primeResult, prime);
    printf("DRM_CAP_SYNCOBJ_TIMELINE: result=%d value=%" PRIu64 "\n", timelineResult, timeline);
    if (primeResult != 0 || !(prime & DRM_PRIME_CAP_IMPORT) || !(prime & DRM_PRIME_CAP_EXPORT)) {
        close(fd);
        return fail("PRIME import/export are not both available");
    }

    struct gbm_device *gbm = gbm_create_device(fd);
    if (!gbm) {
        close(fd);
        return fail("gbm_create_device(card0)");
    }
    printf("GBM backend: %s\n", gbm_device_get_backend_name(gbm));

    struct gbm_bo *bo = gbm_bo_create(gbm, 64, 64, GBM_FORMAT_XRGB8888,
                                      GBM_BO_USE_RENDERING | GBM_BO_USE_LINEAR);
    if (!bo) {
        gbm_device_destroy(gbm);
        close(fd);
        return fail("gbm_bo_create");
    }
    int dmaFd = gbm_bo_get_fd(bo);
    if (dmaFd < 0) {
        gbm_bo_destroy(bo);
        gbm_device_destroy(gbm);
        close(fd);
        return fail("gbm_bo_get_fd");
    }
    printf("GBM DMA-BUF: size=%jd stride=%u format=%u modifier=%#" PRIx64 "\n",
           (intmax_t)lseek(dmaFd, 0, SEEK_END), gbm_bo_get_stride(bo),
           gbm_bo_get_format(bo), gbm_bo_get_modifier(bo));

    const char *clientExtensions = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
    if (!has_extension(clientExtensions, "EGL_MESA_platform_surfaceless")) {
        close(dmaFd);
        gbm_bo_destroy(bo);
        gbm_device_destroy(gbm);
        close(fd);
        return fail("EGL_MESA_platform_surfaceless client extension");
    }

    PFNEGLGETPLATFORMDISPLAYEXTPROC getPlatformDisplay =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    PFNEGLQUERYDISPLAYATTRIBEXTPROC queryDisplayAttrib =
        (PFNEGLQUERYDISPLAYATTRIBEXTPROC)eglGetProcAddress("eglQueryDisplayAttribEXT");
    PFNEGLQUERYDEVICESTRINGEXTPROC queryDeviceString =
        (PFNEGLQUERYDEVICESTRINGEXTPROC)eglGetProcAddress("eglQueryDeviceStringEXT");
    if (!getPlatformDisplay || !queryDisplayAttrib || !queryDeviceString) {
        close(dmaFd);
        gbm_bo_destroy(bo);
        gbm_device_destroy(gbm);
        close(fd);
        return fail("required EGL device-query entrypoints");
    }

    EGLDisplay display = getPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    EGLint major = 0;
    EGLint minor = 0;
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, &major, &minor)) {
        close(dmaFd);
        gbm_bo_destroy(bo);
        gbm_device_destroy(gbm);
        close(fd);
        return fail("surfaceless eglInitialize");
    }
    printf("EGL surfaceless: %d.%d\n", major, minor);

    const char *displayExtensions = eglQueryString(display, EGL_EXTENSIONS);
    if (!has_extension(displayExtensions, "EGL_KHR_surfaceless_context") ||
        !has_extension(displayExtensions, "EGL_KHR_no_config_context")) {
        return fail("surfaceless/no-config context extensions");
    }

    EGLAttrib eglDeviceValue = 0;
    const char *eglDrmDevice = NULL;
    const char *eglRenderNode = NULL;
    if (has_extension(clientExtensions, "EGL_EXT_device_query") &&
        queryDisplayAttrib(display, EGL_DEVICE_EXT, &eglDeviceValue)) {
        EGLDeviceEXT eglDevice = (EGLDeviceEXT)eglDeviceValue;
        const char *deviceExtensions = queryDeviceString(eglDevice, EGL_EXTENSIONS);
        if (has_extension(deviceExtensions, "EGL_EXT_device_drm")) {
            eglDrmDevice = queryDeviceString(eglDevice, EGL_DRM_DEVICE_FILE_EXT);
        }
        if (has_extension(deviceExtensions, "EGL_EXT_device_drm_render_node")) {
            eglRenderNode = queryDeviceString(eglDevice, EGL_DRM_RENDER_NODE_FILE_EXT);
        }
    }
    printf("EGL EGL_DRM_DEVICE_FILE_EXT: %s\n", eglDrmDevice ? eglDrmDevice : "(none)");
    printf("EGL EGL_DRM_RENDER_NODE_FILE_EXT: %s\n", eglRenderNode ? eglRenderNode : "(none)");

    if (!eglBindAPI(EGL_OPENGL_ES_API)) {
        return fail("eglBindAPI");
    }
    // Match KWin 6.3.6's Anland path: surfaceless + no-config context.
    EGLContext context = eglCreateContext(display, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT,
                                          (const EGLint[]){EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE});
    if (context == EGL_NO_CONTEXT) {
        return fail("surfaceless EGL context");
    }
    if (!eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context)) {
        return fail("make surfaceless context current");
    }
    typedef const unsigned char *(*GetString)(unsigned int);
    GetString glGetStringFn = (GetString)eglGetProcAddress("glGetString");
    const unsigned char *renderer = glGetStringFn ? glGetStringFn(0x1F01) : NULL;
    printf("EGL renderer: %s\n", renderer ? (const char *)renderer : "(unavailable)");
    printf("NOTE: renderer is diagnostic; the required contract is successful surfaceless context creation.\n");

    PFNEGLCREATEIMAGEKHRPROC createImage =
        (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    PFNEGLDESTROYIMAGEKHRPROC destroyImage =
        (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    PFNEGLQUERYDMABUFFORMATSEXTPROC queryFormats =
        (PFNEGLQUERYDMABUFFORMATSEXTPROC)eglGetProcAddress("eglQueryDmaBufFormatsEXT");
    if (!createImage || !destroyImage || !queryFormats) {
        return fail("EGL DMA-BUF entrypoints");
    }
    const EGLint imageAttributes[] = {
        EGL_WIDTH, 64,
        EGL_HEIGHT, 64,
        EGL_LINUX_DRM_FOURCC_EXT, DRM_FORMAT_XRGB8888,
        EGL_DMA_BUF_PLANE0_FD_EXT, dmaFd,
        EGL_DMA_BUF_PLANE0_OFFSET_EXT, (EGLint)gbm_bo_get_offset(bo, 0),
        EGL_DMA_BUF_PLANE0_PITCH_EXT, (EGLint)gbm_bo_get_stride(bo),
        EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, (EGLint)(gbm_bo_get_modifier(bo) & 0xffffffffu),
        EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, (EGLint)(gbm_bo_get_modifier(bo) >> 32),
        EGL_NONE,
    };
    EGLImage image = createImage(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, imageAttributes);
    if (image == EGL_NO_IMAGE) {
        return fail("import card0 GBM DMA-BUF as EGLImage");
    }
    printf("PASS: card0 GBM DMA-BUF imported by surfaceless Zink\n");

    destroyImage(display, image);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(display, context);
    eglTerminate(display);
    close(dmaFd);
    gbm_bo_destroy(bo);
    gbm_device_destroy(gbm);
    close(fd);
    return EXIT_SUCCESS;
}
