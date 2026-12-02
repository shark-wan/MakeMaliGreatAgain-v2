/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _GNU_SOURCE

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <drm_fourcc.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <linux/magic.h>
#include <linux/sync_file.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <unistd.h>

#include "ab24-handoff.h"
#include "ab24-egl-fence.h"

static void require(bool condition, const char *reason)
{
    if (!condition) {
        fprintf(stderr, "AB24_IMPORT: %s\n", reason);
        exit(EXIT_FAILURE);
    }
}

static uint64_t parse_number(const char *text, uint64_t limit)
{
    char *end = NULL;
    require(text[0] >= '0' && text[0] <= '9', "invalid unsigned input");
    errno = 0;
    uint64_t value = strtoull(text, &end, 0);
    require(!errno && *end == '\0' && value <= limit, "invalid unsigned input");
    return value;
}

static bool has_extension(const char *extensions, const char *name)
{
    if (!extensions)
        return false;
    size_t length = strlen(name);
    for (const char *hit = extensions; (hit = strstr(hit, name)); hit += length) {
        if ((hit == extensions || hit[-1] == ' ') && (hit[length] == '\0' || hit[length] == ' '))
            return true;
    }
    return false;
}

static void check_buffer(int fd, uint64_t size)
{
    struct statfs fs;
    struct stat st;
    require(fstatfs(fd, &fs) == 0 && fs.f_type == DMA_BUF_MAGIC,
            "image FD is not a DMA-BUF");
    require(fstat(fd, &st) == 0 && st.st_size > 0 && (uint64_t)st.st_size == size,
            "live DMA-BUF extent differs from its descriptor");
}

static int sync_file_status(int fd)
{
    struct sync_file_info info = {0};
    require(ioctl(fd, SYNC_IOC_FILE_INFO, &info) == 0 && info.num_fences > 0 &&
            (info.status == 0 || info.status == 1),
            "expected a valid producer sync_file");
    return info.status;
}

static void wait_sync_file(int fd)
{
    if (sync_file_status(fd) == 0) {
        struct pollfd entry = {.fd = fd, .events = POLLIN};
        require(poll(&entry, 1, 5000) == 1 && (entry.revents & POLLIN) &&
                !(entry.revents & (POLLERR | POLLHUP | POLLNVAL)), "producer fence did not signal");
        require(sync_file_status(fd) == 1, "producer fence was not signaled successfully");
    }
    close(fd);
}

static void check_modifier(EGLDisplay display, uint64_t modifier)
{
    PFNEGLQUERYDMABUFMODIFIERSEXTPROC query =
        (PFNEGLQUERYDMABUFMODIFIERSEXTPROC)eglGetProcAddress("eglQueryDmaBufModifiersEXT");
    EGLint count = 0;
    require(query && query(display, DRM_FORMAT_ABGR8888, 0, NULL, NULL, &count) &&
            count > 0 && count <= 4096, "unable to enumerate AB24 modifiers");
    EGLint capacity = count;
    EGLuint64KHR *modifiers = calloc((size_t)capacity, sizeof(*modifiers));
    EGLBoolean *external_only = calloc((size_t)capacity, sizeof(*external_only));
    require(modifiers && external_only, "could not allocate modifier results");
    require(query(display, DRM_FORMAT_ABGR8888, capacity, modifiers, external_only, &count) &&
            count > 0 && count <= capacity,
            "unable to read AB24 modifiers");
    bool found = false;
    for (EGLint i = 0; i < count; i++)
        if (modifiers[i] == modifier && !external_only[i])
            found = true;
    free(external_only);
    free(modifiers);
    require(found, "exact AB24 modifier is not supported for a regular EGL texture");
}

static GLuint shader(GLenum kind, const char *source)
{
    GLuint result = glCreateShader(kind);
    glShaderSource(result, 1, &source, NULL);
    glCompileShader(result);
    GLint ok = GL_FALSE;
    glGetShaderiv(result, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[512] = {0};
        glGetShaderInfoLog(result, sizeof(log), NULL, log);
        fprintf(stderr, "%s\n", log);
    }
    require(ok, "compile the pixel probe shader");
    return result;
}

static void setup_chart(EGLImage image, GLuint *texture, GLuint *program)
{
    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC attach_image =
        (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    require(attach_image != NULL, "resolve EGLImage texture target");
    glGenTextures(1, texture);
    glBindTexture(GL_TEXTURE_2D, *texture);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    attach_image(GL_TEXTURE_2D, image);
    require(glGetError() == GL_NO_ERROR, "bind the imported AB24 image");

    GLuint vertex = shader(GL_VERTEX_SHADER,
        "attribute vec2 pos; varying mediump vec2 uv;\n"
        "void main() { gl_Position=vec4(pos,0.0,1.0); uv=0.5*(pos+1.0); }\n");
    GLuint fragment = shader(GL_FRAGMENT_SHADER,
        "precision mediump float; varying mediump vec2 uv; uniform sampler2D image;\n"
        "void main() { gl_FragColor=texture2D(image,uv); }\n");
    *program = glCreateProgram();
    glAttachShader(*program, vertex);
    glAttachShader(*program, fragment);
    glBindAttribLocation(*program, 0, "pos");
    glLinkProgram(*program);
    glDeleteShader(fragment);
    glDeleteShader(vertex);
    GLint linked = GL_FALSE;
    glGetProgramiv(*program, GL_LINK_STATUS, &linked);
    require(linked, "link the pixel probe shaders");
    glUseProgram(*program);
    glViewport(0, 0, 2, 2);
}

static void draw_chart(void)
{
    const GLfloat triangle[] = {-1, -1, 3, -1, -1, 3};
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, triangle);
    glEnableVertexAttribArray(0);
    glClearColor(1, 0, 1, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glDisableVertexAttribArray(0);
    require(glGetError() == GL_NO_ERROR, "draw the imported AB24 image");
}

static void check_chart(unsigned frame)
{
    GLubyte pixels[4][4];
    glReadPixels(0, 0, 2, 2, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
    require(glGetError() == GL_NO_ERROR, "sample the imported AB24 image");
    for (unsigned i = 0; i < 4; i++) {
        int expected = 32 + (int)((i + frame - 1) % 4) * 64;
        printf("AB24_IMPORT frame=%u quadrant=%u rgb=%u,%u,%u nominal_y=%d\n",
               frame, i, pixels[i][0], pixels[i][1], pixels[i][2], expected);
        require(abs(pixels[i][0] - expected) <= 22 && abs(pixels[i][1] - expected) <= 22 &&
                abs(pixels[i][2] - expected) <= 22 && abs(pixels[i][0] - pixels[i][1]) <= 6 &&
                abs(pixels[i][0] - pixels[i][2]) <= 6, "unexpected RGB chart sample");
    }
}

static void receive_frame(int peer, struct mmga_ab24_frame *input, int fds[2])
{
    require(mmga_ab24_receive(peer, input, fds), "expected one record and exactly two FDs");
    require(input->magic == MMGA_AB24_MAGIC && input->reserved == 0, "unknown handoff record");
}

static void check_reuse(const struct mmga_ab24_frame *initial, int initial_fd,
                        const struct mmga_ab24_frame *next, int next_fd, unsigned frame)
{
    require(next->frame == frame && next->width == initial->width && next->height == initial->height &&
            next->pitch == initial->pitch && next->size == initial->size &&
            next->modifier == initial->modifier, "the handoff target or frame sequence changed");
    check_buffer(next_fd, next->size);
    struct stat retained, offered;
    require(fstat(initial_fd, &retained) == 0 && fstat(next_fd, &offered) == 0 &&
            retained.st_dev == offered.st_dev && retained.st_ino == offered.st_ino,
            "the handoff DMA-BUF object changed");
}

static void run_frame(EGLDisplay display, bool gpu_sync, bool cpu_acquire, int peer,
                      int fence_fd, unsigned frame)
{
    if (gpu_sync) {
        int status = sync_file_status(fence_fd);
        if (cpu_acquire) {
            wait_sync_file(fence_fd);
        } else {
            bool queued = mmga_egl_wait_fence(display, fence_fd);
            if (!queued)
                fprintf(stderr, "AB24_IMPORT: eglWaitSyncKHR error=0x%x\n", eglGetError());
            require(queued, "queue the producer fence on the Linux GPU");
        }
        printf("AB24_IMPORT acquire frame=%u mode=%s status=%d\n",
               frame, cpu_acquire ? "cpu" : "gpu", status);
        draw_chart();
        int release = mmga_egl_export_fence(display);
        require(release >= 0, "export the Linux EGL release fence");
        int release_status = sync_file_status(release);
        require(mmga_ab24_send_release(peer, frame, release), "return the Linux release fence");
        close(release);
        printf("AB24_IMPORT release frame=%u status=%d\n", frame, release_status);
        check_chart(frame);
        return;
    }
    if (fence_fd >= 0)
        wait_sync_file(fence_fd);
    draw_chart();
    check_chart(frame);
    if (peer >= 0)
        require(mmga_ab24_ack(peer), "acknowledge the completed readback");
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    struct mmga_ab24_frame input = {0};
    unsigned frames = 1;
    int peer = -1;
    int fds[2];
    bool gpu_sync = false;
    bool cpu_acquire = false;
    if ((argc == 3 || argc == 4) && strcmp(argv[1], "--listen") == 0) {
        const char *mode = getenv("MMGA_AB24_GPU_SYNC");
        require(!mode || !strcmp(mode, "0") || !strcmp(mode, "1"),
                "MMGA_AB24_GPU_SYNC must be 0 or 1");
        gpu_sync = mode && !strcmp(mode, "1");
        const char *control = getenv("MMGA_AB24_CPU_ACQUIRE");
        require(!control || !strcmp(control, "0") || !strcmp(control, "1"),
                "MMGA_AB24_CPU_ACQUIRE must be 0 or 1");
        cpu_acquire = control && !strcmp(control, "1");
        if (argc == 4) {
            require(!strcmp(argv[3], "1") || !strcmp(argv[3], "5"), "listen frame count must be 1 or 5");
            frames = (unsigned)parse_number(argv[3], 5);
        }
        umask(077);
        peer = mmga_ab24_accept(argv[2]);
        if (peer < 0)
            perror("AB24_IMPORT: accept handoff");
        require(peer >= 0, "accept the producer socket");
        receive_frame(peer, &input, fds);
        require(input.frame == 1, "first handoff frame must be 1");
    } else if (argc == 9) {
        fds[0] = (int)parse_number(argv[1], INT_MAX);
        fds[1] = (int)parse_number(argv[2], INT_MAX);
        input.width = parse_number(argv[3], INT_MAX / 4);
        input.height = parse_number(argv[4], INT_MAX);
        input.pitch = parse_number(argv[5], INT_MAX);
        input.size = parse_number(argv[6], INT_MAX);
        input.modifier = parse_number(argv[7], UINT64_MAX);
        input.frame = parse_number(argv[8], 5);
    } else {
        fprintf(stderr, "usage: %s --listen SOCKET [1|5] | DMA_FD SYNC_FD WIDTH HEIGHT PITCH SIZE MODIFIER FRAME\n", argv[0]);
        return 64;
    }
    require(input.width <= INT_MAX / 4 && input.height <= INT_MAX && input.pitch <= INT_MAX &&
            input.size <= INT_MAX && input.frame <= 5, "AB24 descriptor exceeds limits");
    int dma_fd = fds[0];
    int fence_fd = fds[1];
    int width = (int)input.width;
    int height = (int)input.height;
    int pitch = (int)input.pitch;
    uint64_t size = input.size;
    uint64_t modifier = input.modifier;
    unsigned frame = input.frame;
    require(dma_fd != fence_fd && width > 0 && height > 0 && pitch >= width * 4 &&
            pitch % 4 == 0 && size > 0 && frame > 0, "invalid AB24 descriptor");
    require(modifier == MMGA_AB24_LINEAR || modifier == MMGA_AB24_AFBC, "modifier is not allowed");
    if (modifier == DRM_FORMAT_MOD_LINEAR)
        require((uint64_t)pitch * (uint64_t)(height - 1) + (uint64_t)width * 4 <= size,
                "linear plane rows exceed the DMA-BUF");
    check_buffer(dma_fd, size);
    if (gpu_sync)
        sync_file_status(fence_fd);
    else {
        wait_sync_file(fence_fd);
        fence_fd = -1;
    }

    EGLDisplay display = eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    require(display != EGL_NO_DISPLAY && eglInitialize(display, NULL, NULL) && eglBindAPI(EGL_OPENGL_ES_API),
            "initialize surfaceless Mesa EGL");
    const char *extensions = eglQueryString(display, EGL_EXTENSIONS);
    require(has_extension(extensions, "EGL_EXT_image_dma_buf_import") &&
            has_extension(extensions, "EGL_EXT_image_dma_buf_import_modifiers"), "missing DMA-BUF extensions");
    require(!gpu_sync || cpu_acquire || mmga_egl_fence_wait_supported(display),
            "Zink EGL lacks EGL_ANDROID_native_fence_sync or EGL_KHR_wait_sync");
    const EGLint config_attributes[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE,
    };
    const EGLint pbuffer_attributes[] = {EGL_WIDTH, 2, EGL_HEIGHT, 2, EGL_NONE};
    const EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLConfig config;
    EGLint count;
    require(eglChooseConfig(display, config_attributes, &config, 1, &count) && count == 1,
            "choose the RGBA pbuffer config");
    EGLSurface surface = eglCreatePbufferSurface(display, config, pbuffer_attributes);
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
    require(surface != EGL_NO_SURFACE && context != EGL_NO_CONTEXT &&
            eglMakeCurrent(display, surface, surface, context), "make the pbuffer context current");
    const char *renderer = (const char *)glGetString(GL_RENDERER);
    require(renderer && strstr(renderer, "zink") && strstr(renderer, "Mali-G615 MC6") &&
            strstr(renderer, "MESA_PANVK"), "expected Zink on Mali-G615 PanVK");
    printf("AB24_IMPORT renderer=%s modifier=0x%016" PRIx64 "\n", renderer, modifier);
    check_modifier(display, modifier);
    const EGLAttrib attributes[] = {
        EGL_WIDTH, width, EGL_HEIGHT, height, EGL_LINUX_DRM_FOURCC_EXT, DRM_FORMAT_ABGR8888,
        EGL_DMA_BUF_PLANE0_FD_EXT, dma_fd, EGL_DMA_BUF_PLANE0_OFFSET_EXT, 0,
        EGL_DMA_BUF_PLANE0_PITCH_EXT, pitch,
        EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, (uint32_t)modifier,
        EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, (uint32_t)(modifier >> 32), EGL_NONE,
    };
    EGLImage image = eglCreateImage(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, attributes);
    if (image == EGL_NO_IMAGE)
        fprintf(stderr, "eglCreateImage error=0x%x\n", eglGetError());
    require(image != EGL_NO_IMAGE, "import AB24 DMA-BUF with its exact modifier");
    GLuint texture, program;
    setup_chart(image, &texture, &program);
    run_frame(display, gpu_sync, cpu_acquire, peer, fence_fd, frame);
    if (peer >= 0) {
        for (frame = 2; frame <= frames; frame++) {
            struct mmga_ab24_frame next;
            receive_frame(peer, &next, fds);
            check_reuse(&input, dma_fd, &next, fds[0], frame);
            close(fds[0]);
            run_frame(display, gpu_sync, cpu_acquire, peer, fds[1], frame);
        }
        close(peer);
        printf("AB24_IMPORT reuse=%u imports=1\n", frames);
    }
    glDeleteProgram(program);
    glDeleteTextures(1, &texture);
    eglDestroyImage(display, image);
    close(dma_fd);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(display, context);
    eglDestroySurface(display, surface);
    eglTerminate(display);
    puts("AB24_IMPORT_RESULT=PASS");
    return 0;
}
