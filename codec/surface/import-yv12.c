/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _GNU_SOURCE
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <drm_fourcc.h>
#include <fcntl.h>
#include <inttypes.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <va/va_drm.h>

#include "ab24-egl-fence.h"
#include "ab24-handoff.h"
#include "block-model-yv12.h"
#include "yv12-prime2.h"

static void require(bool valid, const char *message)
{
    if (!valid) {
        fprintf(stderr, "YV12_IMPORT: %s\n", message);
        exit(1);
    }
}

static void validate_frame(const struct mmga_yv12_frame *frame, unsigned sequence,
                           int fd, uint32_t magic)
{
    uint32_t width = magic == MMGA_YV12_FIXTURE_CROP_MAGIC ?
                     MMGA_YV12_FIXTURE_RIGHT_CROP_WIDTH : MMGA_YV12_FIXTURE_WIDTH;
    require(frame->magic == magic && frame->sequence == sequence &&
            frame->width == width && frame->height == MMGA_YV12_FIXTURE_HEIGHT,
            "unexpected YV12 record");
    if (magic == MMGA_YV12_MAGIC)
        require(yv12_valid_frame(frame, fd), "invalid YV12 layout or DMA-BUF identity");
    for (size_t i = 0; i < 3; i++) {
        require(frame->offsets[i] <= INT32_MAX && frame->pitches[i] <= INT32_MAX &&
                frame->offsets[i] % 64 == 0 && frame->pitches[i] % 64 == 0,
                "plane pitch or offset cannot satisfy PanVK R8 alignment");
    }
}

static void check_r8_modifier(EGLDisplay display)
{
    PFNEGLQUERYDMABUFMODIFIERSEXTPROC query =
        (PFNEGLQUERYDMABUFMODIFIERSEXTPROC)eglGetProcAddress("eglQueryDmaBufModifiersEXT");
    EGLint count = 0;
    require(query && query(display, DRM_FORMAT_R8, 0, NULL, NULL, &count) &&
            count > 0 && count <= 4096, "cannot enumerate R8 modifiers");
    EGLuint64KHR modifiers[4096];
    EGLBoolean external_only[4096];
    EGLint returned = 0;
    require(query(display, DRM_FORMAT_R8, count, modifiers, external_only, &returned) &&
            returned > 0 && returned <= count, "cannot read R8 modifiers");
    for (EGLint i = 0; i < returned; i++)
        if (modifiers[i] == DRM_FORMAT_MOD_LINEAR && !external_only[i])
            return;
    require(false, "linear R8 regular textures are unavailable");
}

static GLuint compile(GLenum type, const char *source)
{
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, NULL);
    glCompileShader(shader);
    GLint compiled = 0;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &compiled);
    if (!compiled) {
        char log[512] = {0};
        glGetShaderInfoLog(shader, sizeof(log), NULL, log);
        fprintf(stderr, "%s\n", log);
    }
    require(compiled == GL_TRUE, "cannot compile YV12 probe shader");
    return shader;
}

static GLuint create_program(void)
{
    GLuint vertex = compile(GL_VERTEX_SHADER,
        "attribute vec2 pos; varying mediump vec2 uv;\n"
        "void main() { gl_Position=vec4(pos,0.0,1.0); uv=0.5*(pos+1.0); }\n");
    GLuint fragment = compile(GL_FRAGMENT_SHADER,
        "precision mediump float; varying mediump vec2 uv;\n"
        "uniform sampler2D ytex, vtex, utex;\n"
        "void main() { gl_FragColor=vec4(texture2D(ytex,uv).r,texture2D(utex,uv).r,"
        "texture2D(vtex,uv).r,1.0); }\n");
    GLuint program = glCreateProgram();
    glAttachShader(program, vertex);
    glAttachShader(program, fragment);
    glBindAttribLocation(program, 0, "pos");
    glLinkProgram(program);
    glDeleteShader(fragment);
    glDeleteShader(vertex);
    GLint linked = 0;
    glGetProgramiv(program, GL_LINK_STATUS, &linked);
    require(linked == GL_TRUE, "cannot link YV12 probe shaders");
    glUseProgram(program);
    const char *uniforms[] = {"ytex", "vtex", "utex"};
    for (size_t i = 0; i < 3; i++) {
        GLint location = glGetUniformLocation(program, uniforms[i]);
        require(location >= 0, "missing YV12 plane sampler");
        glUniform1i(location, i);
    }
    glViewport(0, 0, 2, 2);
    glDisable(GL_DITHER);
    return program;
}

static void check_samples(unsigned sequence, unsigned frames)
{
    GLubyte pixels[4][4];
    glReadPixels(0, 0, 2, 2, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
    require(glGetError() == GL_NO_ERROR, "cannot read YV12 samples");
    for (unsigned i = 0; i < 4; i++) {
        unsigned index = (i + sequence - 1) % 4;
        int y = 48 + 48 * index;
        if (frames > 5)
            y += sequence - 1;
        int u = 48 + 48 * (index % 2);
        int v = 208 - 48 * (index / 2);
        printf("YV12_IMPORT frame=%u quadrant=%u yuv=%u,%u,%u expected=%d,%d,%d\n",
               sequence, i, pixels[i][0], pixels[i][1], pixels[i][2], y, u, v);
        require(abs(pixels[i][0] - y) <= 2 && abs(pixels[i][1] - u) <= 2 &&
                abs(pixels[i][2] - v) <= 2, "unexpected Y, U or V sample");
    }
}

static void finish_frame(EGLDisplay display, unsigned sequence, unsigned frames,
                         const GLuint textures[3], const EGLImage images[3], int fd)
{
    check_samples(sequence, frames);
    glDeleteTextures(3, textures);
    for (size_t i = 0; i < 3; i++)
        require(eglDestroyImage(display, images[i]), "cannot destroy imported R8 image");
    close(fd);
}

static void render_frame(EGLDisplay display, int peer, const struct mmga_yv12_frame *frame,
                         const int fds[2], unsigned frames, bool retire_before_reply,
                         VADisplay va_display, bool probe_backpressure)
{
    int image_fd = fds[0];
    if (va_display) {
        image_fd = yv12_prime2_roundtrip(va_display, frame, fds[0]);
        close(fds[0]);
        require(image_fd >= 0, "cannot obtain the checked VA PRIME2 export");
    }
    unsigned fence_count = 0;
    int status = mmga_sync_file_status(fds[1], &fence_count);
    require(status >= 0, "expected a valid acquire sync_file");
    require(mmga_egl_wait_fence(display, fds[1]), "cannot enqueue acquire fence wait");
    printf("YV12_IMPORT acquire frame=%u status=%d fences=%u ahb=%" PRIu64 " dev=%" PRIu64 " ino=%" PRIu64 "\n",
           frame->sequence, status, fence_count, frame->hardware_buffer_id, frame->object_device,
           frame->object_inode);

    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC attach =
        (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    require(attach != NULL, "EGLImage texture attachment unavailable");
    GLuint textures[3];
    EGLImage images[3];
    glGenTextures(3, textures);
    for (size_t i = 0; i < 3; i++) {
        int subsampling = i ? 2 : 1;
        const EGLAttrib attributes[] = {
            EGL_WIDTH, frame->width / subsampling, EGL_HEIGHT, frame->height / subsampling,
            EGL_LINUX_DRM_FOURCC_EXT, DRM_FORMAT_R8, EGL_DMA_BUF_PLANE0_FD_EXT, image_fd,
            EGL_DMA_BUF_PLANE0_OFFSET_EXT, frame->offsets[i],
            EGL_DMA_BUF_PLANE0_PITCH_EXT, frame->pitches[i],
            EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, 0, EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, 0,
            EGL_NONE,
        };
        images[i] = eglCreateImage(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, attributes);
        if (images[i] == EGL_NO_IMAGE)
            fprintf(stderr, "YV12_IMPORT plane=%c egl_error=0x%x\n", "YVU"[i], eglGetError());
        require(images[i] != EGL_NO_IMAGE, "cannot import R8 view of the decoder DMA-BUF");
        glActiveTexture(GL_TEXTURE0 + i);
        glBindTexture(GL_TEXTURE_2D, textures[i]);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        attach(GL_TEXTURE_2D, images[i]);
        require(glGetError() == GL_NO_ERROR, "cannot bind imported R8 texture");
    }

    const GLfloat triangle[] = {-1, -1, 3, -1, -1, 3};
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, triangle);
    glEnableVertexAttribArray(0);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glDisableVertexAttribArray(0);
    GLenum draw_error = glGetError();
    int release = mmga_egl_export_fence(display);
    if (retire_before_reply) {
        finish_frame(display, frame->sequence, frames, textures, images, image_fd);
        printf("YV12_IMPORT views_retired frame=%u\n", frame->sequence);
    }
    if (probe_backpressure && frame->sequence == 1) {
        struct pollfd pending = {.fd = peer, .events = POLLIN};
        require(poll(&pending, 1, 150) == 0, "producer advanced before the release reply");
        puts("YV12_IMPORT backpressure frame=1 quiet_ms=150");
    }
    status = release >= 0 ? mmga_sync_file_status(release, &fence_count) : -1;
    bool sent = status >= 0 && fence_count > 0 &&
                mmga_ab24_send_release(peer, frame->sequence, release);
    if (release >= 0)
        close(release);
    if (!sent)
        glFinish();
    require(sent && draw_error == GL_NO_ERROR, "cannot draw or return a release sync_file");
    printf("YV12_IMPORT release frame=%u status=%d fences=%u\n", frame->sequence, status, fence_count);
    if (!retire_before_reply)
        finish_frame(display, frame->sequence, frames, textures, images, image_fd);
}

int main(int argc, char **argv)
{
    if (argc < 3)
        goto usage;
    char *end;
    long frame_count = strtol(argv[2], &end, 10);
    if (*end || frame_count < 1 || frame_count > 30)
        goto usage;
    unsigned frames = frame_count;
    bool retire_before_reply = false;
    bool prime2 = false;
    bool probe_backpressure = false;
    bool fixture_crop = false;
    for (int i = 3; i < argc; i++) {
        if (!retire_before_reply && strcmp(argv[i], "--retire-before-reply") == 0)
            retire_before_reply = true;
        else if (!prime2 && strcmp(argv[i], "--prime2") == 0)
            prime2 = true;
        else if (!probe_backpressure && strcmp(argv[i], "--probe-backpressure") == 0)
            probe_backpressure = true;
        else if (!fixture_crop && strcmp(argv[i], "--fixture-right-crop") == 0)
            fixture_crop = true;
        else
            goto usage;
    }
    if ((probe_backpressure && (!prime2 || frames < 2)) || (fixture_crop && !prime2))
        goto usage;
    uint32_t magic = MMGA_YV12_MAGIC;
    if (prime2)
        magic = fixture_crop ? MMGA_YV12_FIXTURE_CROP_MAGIC : MMGA_YV12_FULL_CROP_MAGIC;
    setvbuf(stdout, NULL, _IOLBF, 0);
    umask(077);
    int peer = mmga_ab24_accept(argv[1]);
    require(peer >= 0, "cannot accept YV12 producer");
    struct mmga_yv12_frame frame;
    int fds[2];
    require(mmga_handoff_receive_fds(peer, &frame, sizeof(frame), fds, 2),
            "missing initial YV12 record");
    validate_frame(&frame, 1, fds[0], magic);
    require(mmga_sync_file_status(fds[1], NULL) >= 0, "initial acquire fence is invalid");

    EGLDisplay display = eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    require(display != EGL_NO_DISPLAY && eglInitialize(display, NULL, NULL) &&
            eglBindAPI(EGL_OPENGL_ES_API), "cannot initialize surfaceless Mesa EGL");
    require(mmga_egl_fence_wait_supported(display), "native fence wait is unavailable");
    check_r8_modifier(display);
    const EGLint config_attributes[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE,
    };
    const EGLint pbuffer_attributes[] = {EGL_WIDTH, 2, EGL_HEIGHT, 2, EGL_NONE};
    const EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLConfig config;
    EGLint count;
    require(eglChooseConfig(display, config_attributes, &config, 1, &count) && count == 1,
            "cannot select an RGBA pbuffer config");
    EGLSurface surface = eglCreatePbufferSurface(display, config, pbuffer_attributes);
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
    require(surface != EGL_NO_SURFACE && context != EGL_NO_CONTEXT &&
            eglMakeCurrent(display, surface, surface, context), "cannot make EGL context current");
    const char *renderer = (const char *)glGetString(GL_RENDERER);
    require(renderer && strstr(renderer, "zink") && strstr(renderer, "Mali-G615 MC6") &&
            strstr(renderer, "MESA_PANVK"), "expected Zink on OPD2407 PanVK");
    printf("YV12_IMPORT renderer=%s\n", renderer);
    GLuint program = create_program();

    int va_fd = -1;
    VADisplay va_display = NULL;
    if (prime2) {
        va_fd = open("/dev/mali0", O_RDWR | O_CLOEXEC);
        require(va_fd >= 0, "cannot open Mali device for libva");
        va_display = vaGetDisplayDRM(va_fd);
        int major, minor;
        require(va_display && vaInitialize(va_display, &major, &minor) == VA_STATUS_SUCCESS,
                "cannot initialize libva");
        const char *vendor = vaQueryVendorString(va_display);
        require(vendor && strstr(vendor, "termux-va bridge") && strstr(vendor, "softpipe"),
                "expected the isolated Termux:VA softpipe importer");
        printf("YV12_PRIME2 libva=%d.%d vendor=%s\n", major, minor, vendor);
    }
    for (unsigned sequence = 1; sequence <= frames; sequence++) {
        if (sequence > 1) {
            require(mmga_handoff_receive_fds(peer, &frame, sizeof(frame), fds, 2),
                    "missing subsequent YV12 record");
            validate_frame(&frame, sequence, fds[0], magic);
        }
        render_frame(display, peer, &frame, fds, frames, retire_before_reply,
                     va_display, probe_backpressure);
    }
    if (va_display) {
        require(vaTerminate(va_display) == VA_STATUS_SUCCESS, "cannot terminate libva");
        close(va_fd);
    }
    glDeleteProgram(program);
    close(peer);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(display, context);
    eglDestroySurface(display, surface);
    eglTerminate(display);
    printf("YV12_IMPORT_RESULT=PASS frames=%u samples=%u\n", frames, frames * 4);
    return 0;

usage:
    fprintf(stderr, "usage: %s SOCKET FRAMES [--retire-before-reply] "
                    "[--prime2 [--probe-backpressure] [--fixture-right-crop]]\n", argv[0]);
    return 64;
}
