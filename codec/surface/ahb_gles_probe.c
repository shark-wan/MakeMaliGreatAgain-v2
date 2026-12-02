/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <android/hardware_buffer.h>

#include "ahb_gles_probe.h"
#include "ab24-egl-fence.h"

static EGLDisplay display = EGL_NO_DISPLAY;
static EGLSurface surface = EGL_NO_SURFACE;
static EGLContext context = EGL_NO_CONTEXT;
static GLuint program;
static PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC get_client_buffer;
static PFNEGLCREATEIMAGEKHRPROC create_image;
static PFNEGLDESTROYIMAGEKHRPROC destroy_image;
static PFNGLEGLIMAGETARGETTEXTURE2DOESPROC bind_image;

static bool has_extension(const char *extensions, const char *name)
{
    if (!extensions)
        return false;
    size_t length = strlen(name);
    for (const char *hit = extensions; (hit = strstr(hit, name)); hit += length) {
        if ((hit == extensions || hit[-1] == ' ') &&
            (hit[length] == '\0' || hit[length] == ' '))
            return true;
    }
    return false;
}

static GLuint compile_shader(GLenum type, const char *source)
{
    GLuint shader = glCreateShader(type);
    if (!shader)
        return 0;
    glShaderSource(shader, 1, &source, NULL);
    glCompileShader(shader);
    GLint compiled = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &compiled);
    if (!compiled) {
        char log[512] = {0};
        glGetShaderInfoLog(shader, sizeof(log), NULL, log);
        fprintf(stderr, "AHB shader compile: %s\n", log);
        glDeleteShader(shader);
        return 0;
    }
    return shader;
}

static bool setup_program(void)
{
    static const char vertex_source[] =
        "attribute vec2 pos; varying mediump vec2 uv;\n"
        "void main() { gl_Position=vec4(pos,0.0,1.0); uv=0.5*(pos+1.0); }\n";
    static const char fragment_source[] =
        "#extension GL_OES_EGL_image_external : require\n"
        "precision mediump float; varying mediump vec2 uv;\n"
        "uniform samplerExternalOES image;\n"
        "void main() { gl_FragColor=texture2D(image, uv); }\n";
    GLuint vertex = compile_shader(GL_VERTEX_SHADER, vertex_source);
    GLuint fragment = compile_shader(GL_FRAGMENT_SHADER, fragment_source);
    GLint linked = GL_FALSE;
    if (vertex && fragment) {
        program = glCreateProgram();
        glAttachShader(program, vertex);
        glAttachShader(program, fragment);
        glBindAttribLocation(program, 0, "pos");
        glLinkProgram(program);
        glGetProgramiv(program, GL_LINK_STATUS, &linked);
        if (!linked) {
            char log[512] = {0};
            glGetProgramInfoLog(program, sizeof(log), NULL, log);
            fprintf(stderr, "AHB shader link: %s\n", log);
        }
    }
    if (vertex)
        glDeleteShader(vertex);
    if (fragment)
        glDeleteShader(fragment);
    if (!linked)
        return false;
    glUseProgram(program);
    glViewport(0, 0, 2, 2);
    return true;
}

static bool setup_egl(void)
{
    const EGLint config_attributes[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE,
    };
    const EGLint surface_attributes[] = {EGL_WIDTH, 2, EGL_HEIGHT, 2, EGL_NONE};
    const EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLConfig config;
    EGLint count = 0;
    display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, NULL, NULL) ||
        !eglBindAPI(EGL_OPENGL_ES_API) ||
        !eglChooseConfig(display, config_attributes, &config, 1, &count) || count != 1)
        return false;
    const char *extensions = eglQueryString(display, EGL_EXTENSIONS);
    if (!has_extension(extensions, "EGL_ANDROID_get_native_client_buffer") ||
        !has_extension(extensions, "EGL_ANDROID_image_native_buffer"))
        return false;

    get_client_buffer = (PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC)
        eglGetProcAddress("eglGetNativeClientBufferANDROID");
    create_image = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    destroy_image = (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    bind_image = (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)
        eglGetProcAddress("glEGLImageTargetTexture2DOES");
    if (!get_client_buffer || !create_image || !destroy_image || !bind_image)
        return false;
    surface = eglCreatePbufferSurface(display, config, surface_attributes);
    context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
    if (surface == EGL_NO_SURFACE || context == EGL_NO_CONTEXT ||
        !eglMakeCurrent(display, surface, surface, context))
        return false;

    const char *renderer = (const char *)glGetString(GL_RENDERER);
    printf("AHB_GLES renderer=%s\n", renderer ? renderer : "unknown");
    return renderer && strstr(renderer, "Mali-G615") &&
           has_extension((const char *)glGetString(GL_EXTENSIONS),
                         "GL_OES_EGL_image_external") && setup_program();
}

static EGLImageKHR import_ahb(AHardwareBuffer *buffer)
{
    const EGLint attributes[] = {EGL_IMAGE_PRESERVED_KHR, EGL_TRUE, EGL_NONE};
    EGLClientBuffer client_buffer = get_client_buffer(buffer);
    return client_buffer ? create_image(display, EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID,
                                        client_buffer, attributes) : EGL_NO_IMAGE_KHR;
}

static void draw_chart(void)
{
    static const GLfloat triangle[] = {-1, -1, 3, -1, -1, 3};
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, triangle);
    glEnableVertexAttribArray(0);
    glClearColor(1, 0, 1, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glDrawArrays(GL_TRIANGLES, 0, 3);
}

static void bind_texture(GLenum target, GLuint texture, EGLImageKHR image)
{
    glBindTexture(target, texture);
    glTexParameteri(target, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(target, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(target, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(target, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    bind_image(target, image);
}

bool mmga_ahb_gles_sample(AHardwareBuffer *buffer, int frame)
{
    if (display == EGL_NO_DISPLAY && !setup_egl()) {
        fprintf(stderr, "AHB_GLES setup failed EGL=0x%x GL=0x%x\n",
                eglGetError(), glGetError());
        return false;
    }
    EGLImageKHR image = import_ahb(buffer);
    if (image == EGL_NO_IMAGE_KHR) {
        fprintf(stderr, "AHB_GLES import failed frame=%d EGL=0x%x\n", frame, eglGetError());
        return false;
    }

    GLuint texture = 0;
    glGenTextures(1, &texture);
    bind_texture(GL_TEXTURE_EXTERNAL_OES, texture, image);
    draw_chart();

    /* The four diagnostic pixels also synchronize the draw before AImage reuse. */
    GLubyte pixels[4][4] = {{0}};
    glReadPixels(0, 0, 2, 2, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
    GLenum error = glGetError();
    if (error != GL_NO_ERROR)
        glFinish();
    glDeleteTextures(1, &texture);
    EGLBoolean destroyed = destroy_image(display, image);
    if (error != GL_NO_ERROR || !destroyed) {
        fprintf(stderr, "AHB_GLES draw failed frame=%d GL=0x%x EGL=0x%x\n",
                frame, error, eglGetError());
        return false;
    }

    bool valid = true;
    for (int quadrant = 0; quadrant < 4; quadrant++) {
        int expected = 32 + ((quadrant + frame - 1) % 4) * 64;
        const GLubyte *pixel = pixels[quadrant];
        bool matched = abs(pixel[0] - expected) <= 22 &&
                       abs(pixel[1] - expected) <= 22 &&
                       abs(pixel[2] - expected) <= 22 &&
                       abs(pixel[0] - pixel[1]) <= 6 && abs(pixel[0] - pixel[2]) <= 6;
        printf("AHB_GLES frame=%d quadrant=%d rgb=%u,%u,%u nominal_y=%d match=%s\n",
               frame, quadrant, pixel[0], pixel[1], pixel[2], expected, matched ? "yes" : "no");
        valid = valid && matched;
    }
    return valid;
}

int mmga_ahb_gles_render_fenced(AHardwareBuffer *source, AHardwareBuffer *target,
                               int width, int height, int release_fd)
{
    if (display == EGL_NO_DISPLAY && !setup_egl()) {
        fprintf(stderr, "AB24_HANDOFF EGL setup failed: 0x%x\n", eglGetError());
        if (release_fd >= 0)
            close(release_fd);
        return -1;
    }
    if (release_fd >= 0 && !mmga_egl_wait_fence(display, release_fd)) {
        fprintf(stderr, "AB24_HANDOFF could not queue the Linux release fence: 0x%x\n", eglGetError());
        return -1;
    }

    int fd = -1;
    EGLImageKHR input = import_ahb(source);
    EGLImageKHR output = import_ahb(target);
    GLuint textures[2] = {0};
    GLuint fbo = 0;
    if (input == EGL_NO_IMAGE_KHR || output == EGL_NO_IMAGE_KHR) {
        fprintf(stderr, "AB24_HANDOFF EGLImage import failed: 0x%x\n", eglGetError());
        goto cleanup;
    }
    glGenTextures(2, textures);
    bind_texture(GL_TEXTURE_EXTERNAL_OES, textures[0], input);
    bind_texture(GL_TEXTURE_2D, textures[1], output);
    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, textures[1], 0);
    GLenum framebuffer_status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (framebuffer_status != GL_FRAMEBUFFER_COMPLETE || glGetError() != GL_NO_ERROR) {
        fprintf(stderr, "AB24_HANDOFF framebuffer incomplete: 0x%x\n", framebuffer_status);
        goto cleanup;
    }
    glViewport(0, 0, width, height);
    draw_chart();
    if (glGetError() == GL_NO_ERROR)
        fd = mmga_egl_export_fence(display);
    if (fd < 0) {
        fprintf(stderr, "AB24_HANDOFF native fence creation failed: 0x%x\n", eglGetError());
        glFinish();
    }

cleanup:
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glViewport(0, 0, 2, 2);
    glDeleteFramebuffers(1, &fbo);
    glDeleteTextures(2, textures);
    if (input != EGL_NO_IMAGE_KHR)
        destroy_image(display, input);
    if (output != EGL_NO_IMAGE_KHR)
        destroy_image(display, output);
    return fd;
}

void mmga_ahb_gles_finish(void)
{
    glFinish();
}

void mmga_ahb_gles_cleanup(void)
{
    if (display == EGL_NO_DISPLAY)
        return;
    if (program)
        glDeleteProgram(program);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    if (context != EGL_NO_CONTEXT)
        eglDestroyContext(display, context);
    if (surface != EGL_NO_SURFACE)
        eglDestroySurface(display, surface);
    eglTerminate(display);
}
