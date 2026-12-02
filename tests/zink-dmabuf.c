/* SPDX-License-Identifier: MIT */
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <drm_fourcc.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/dma-buf.h>
#include <linux/dma-heap.h>
#include <linux/sync_file.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

static void require(bool ok, const char *message)
{
    if (!ok) {
        fprintf(stderr, "%s (EGL %#x, GL %#x)\n", message, eglGetError(), glGetError());
        exit(EXIT_FAILURE);
    }
}

static void check_system(bool ok, const char *message)
{
    if (!ok) {
        perror(message);
        exit(EXIT_FAILURE);
    }
}

static bool has_extension(const char *extensions, const char *name)
{
    size_t length = strlen(name);
    const char *match = extensions;
    while ((match = strstr(match, name))) {
        if ((match == extensions || match[-1] == ' ') &&
            (match[length] == '\0' || match[length] == ' '))
            return true;
        match += length;
    }
    return false;
}

static void check_pixel(const uint8_t *pixel, const uint8_t *expected, const char *label)
{
    bool matches = memcmp(pixel, expected, 4) == 0;
    printf("%s %s RGBA=%u,%u,%u,%u\n", label, matches ? "PASS" : "FAIL",
           pixel[0], pixel[1], pixel[2], pixel[3]);
    require(matches, "Unexpected pixel color");
}

static bool parse_dimension(const char *text, EGLAttrib *result)
{
    char *end;
    errno = 0;
    long value = strtol(text, &end, 10);
    if (errno || end == text || *end || value <= 0 || value > INT_MAX)
        return false;

    *result = value;
    return true;
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc != 1 && argc != 2 && argc != 5) {
        fprintf(stderr, "Usage: %s [DMA_HEAP [WIDTH HEIGHT PITCH_BYTES]]\n", argv[0]);
        return EXIT_FAILURE;
    }
    const char *heap_path = argc >= 2 ? argv[1] : "/dev/dma_heap/system";
    enum { PBUFFER_SIZE = 64, BYTES_PER_PIXEL = 4 };
    EGLAttrib width = 64, height = 64, pitch = 64 * BYTES_PER_PIXEL;
    if (argc == 5 &&
        (!parse_dimension(argv[2], &width) || !parse_dimension(argv[3], &height) ||
         !parse_dimension(argv[4], &pitch) || pitch % BYTES_PER_PIXEL != 0 ||
         width > pitch / BYTES_PER_PIXEL || (size_t)height > SIZE_MAX / (size_t)pitch)) {
        fprintf(stderr, "Invalid ABGR8888 DMA-BUF geometry\n");
        return EXIT_FAILURE;
    }
    const size_t bytes = (size_t)pitch * (size_t)height;
    const uint8_t red[] = {255, 0, 0, 255};
    const uint8_t green[] = {0, 255, 0, 255};
    uint8_t pixel[4];

    EGLDisplay display = eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA,
                                               EGL_DEFAULT_DISPLAY, NULL);
    require(display != EGL_NO_DISPLAY && eglInitialize(display, NULL, NULL),
            "Initialize surfaceless EGL");
    require(eglBindAPI(EGL_OPENGL_ES_API), "Bind GLES API");
    const EGLint config_attributes[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE,
    };
    EGLConfig config;
    EGLint count;
    require(eglChooseConfig(display, config_attributes, &config, 1, &count) && count == 1,
            "Choose an RGBA GLES pbuffer config");
    const EGLint surface_attributes[] = {
        EGL_WIDTH, PBUFFER_SIZE, EGL_HEIGHT, PBUFFER_SIZE, EGL_NONE,
    };
    const EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLSurface surface = eglCreatePbufferSurface(display, config, surface_attributes);
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
    require(surface != EGL_NO_SURFACE && context != EGL_NO_CONTEXT &&
            eglMakeCurrent(display, surface, surface, context), "Make GLES context current");

    const char *renderer = (const char *)glGetString(GL_RENDERER);
    require(renderer && strstr(renderer, "zink") && strstr(renderer, "Mali-G615 MC6") &&
            strstr(renderer, "MESA_PANVK"), "Select Zink on Mali-G615 PanVK");
    printf("Renderer: %s\n", renderer);
    glClearColor(1, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
    require(glGetError() == GL_NO_ERROR, "Read pbuffer pixel");
    check_pixel(pixel, red, "EGL-PBUFFER");

    const char *extensions = eglQueryString(display, EGL_EXTENSIONS);
    require(extensions && has_extension(extensions, "EGL_EXT_image_dma_buf_import"),
            "Require EGL_EXT_image_dma_buf_import");
    require(has_extension(extensions, "EGL_ANDROID_native_fence_sync"),
            "Require EGL_ANDROID_native_fence_sync");
    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC attach_image =
        (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    PFNEGLDUPNATIVEFENCEFDANDROIDPROC dup_fence =
        (PFNEGLDUPNATIVEFENCEFDANDROIDPROC)eglGetProcAddress("eglDupNativeFenceFDANDROID");
    require(attach_image && dup_fence, "Resolve DMA-BUF and native fence entrypoints");

    int heap = open(heap_path, O_RDWR | O_CLOEXEC);
    check_system(heap >= 0, heap_path);
    struct dma_heap_allocation_data allocation = {.len = bytes, .fd_flags = O_RDWR | O_CLOEXEC};
    check_system(ioctl(heap, DMA_HEAP_IOCTL_ALLOC, &allocation) == 0, "DMA_HEAP_IOCTL_ALLOC");
    close(heap);
    int dma_fd = (int)allocation.fd;
    const EGLAttrib image_attributes[] = {
        EGL_WIDTH, width, EGL_HEIGHT, height, EGL_LINUX_DRM_FOURCC_EXT, DRM_FORMAT_ABGR8888,
        EGL_DMA_BUF_PLANE0_FD_EXT, dma_fd, EGL_DMA_BUF_PLANE0_OFFSET_EXT, 0,
        EGL_DMA_BUF_PLANE0_PITCH_EXT, pitch, EGL_NONE,
    };
    EGLImage image = eglCreateImage(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT,
                                    NULL, image_attributes);
    require(image != EGL_NO_IMAGE, "Import DMA-BUF as EGLImage");

    GLuint texture, framebuffer;
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    attach_image(GL_TEXTURE_2D, image);
    glGenFramebuffers(1, &framebuffer);
    glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
    require(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE &&
            glGetError() == GL_NO_ERROR, "Attach imported DMA-BUF framebuffer");
    glClearColor(0, 1, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    require(glGetError() == GL_NO_ERROR, "Clear imported DMA-BUF");

    EGLSync fence = eglCreateSync(display, EGL_SYNC_NATIVE_FENCE_ANDROID, NULL);
    require(fence != EGL_NO_SYNC, "Create native GPU fence");
    glFlush();
    int fence_fd = dup_fence(display, fence);
    require(fence_fd >= 0, "Export native GPU fence");
    struct pollfd wait = {.fd = fence_fd, .events = POLLIN};
    require(poll(&wait, 1, 5000) == 1 && (wait.revents & POLLIN) &&
            !(wait.revents & (POLLERR | POLLHUP | POLLNVAL)), "Wait for native GPU fence");
    struct sync_file_info info = {0};
    check_system(ioctl(fence_fd, SYNC_IOC_FILE_INFO, &info) == 0, "SYNC_IOC_FILE_INFO");
    require(info.status == 1 && info.num_fences > 0, "Verify signaled sync_file");
    printf("EGL-NATIVE-FENCE PASS: %u fence(s), %.32s\n", info.num_fences, info.name);
    close(fence_fd);
    eglDestroySync(display, fence);

    /* Read the original fd after the fence to verify writes reach the shared memory. */
    const uint8_t *mapped = mmap(NULL, bytes, PROT_READ, MAP_SHARED, dma_fd, 0);
    check_system(mapped != MAP_FAILED, "Map original DMA-BUF");
    struct dma_buf_sync sync = {.flags = DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ};
    check_system(ioctl(dma_fd, DMA_BUF_IOCTL_SYNC, &sync) == 0, "Begin CPU DMA-BUF access");
    check_pixel(mapped, green, "EGL-DMABUF");
    const size_t last_pixel = (size_t)(height - 1) * (size_t)pitch +
                              (size_t)(width - 1) * BYTES_PER_PIXEL;
    check_pixel(mapped + last_pixel, green, "EGL-DMABUF last pixel");
    sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ;
    check_system(ioctl(dma_fd, DMA_BUF_IOCTL_SYNC, &sync) == 0, "End CPU DMA-BUF access");
    munmap((void *)mapped, bytes);

    glDeleteFramebuffers(1, &framebuffer);
    glDeleteTextures(1, &texture);
    eglDestroyImage(display, image);
    close(dma_fd);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(display, context);
    eglDestroySurface(display, surface);
    eglTerminate(display);
    return EXIT_SUCCESS;
}
