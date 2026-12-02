#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <drm_fourcc.h>

static EGLDisplay get_display(bool surfaceless)
{
    PFNEGLGETPLATFORMDISPLAYEXTPROC get_platform_display =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    if (!get_platform_display)
        return EGL_NO_DISPLAY;
    if (surfaceless)
        return get_platform_display(EGL_PLATFORM_SURFACELESS_MESA, NULL, NULL);

    PFNEGLQUERYDEVICESEXTPROC query_devices =
        (PFNEGLQUERYDEVICESEXTPROC)eglGetProcAddress("eglQueryDevicesEXT");
    PFNEGLQUERYDEVICESTRINGEXTPROC query_device_string =
        (PFNEGLQUERYDEVICESTRINGEXTPROC)eglGetProcAddress("eglQueryDeviceStringEXT");
    EGLDeviceEXT devices[32];
    EGLint count = 0;
    if (!query_devices || !query_device_string || !query_devices(32, devices, &count))
        return EGL_NO_DISPLAY;

    for (EGLint i = 0; i < count; i++) {
        const char *render_node =
            query_device_string(devices[i], EGL_DRM_RENDER_NODE_FILE_EXT);
        eglGetError();
        if (!render_node)
            return get_platform_display(EGL_PLATFORM_DEVICE_EXT, devices[i], NULL);
    }
    return EGL_NO_DISPLAY;
}

static bool import_plane(EGLDisplay display, int fd, const char *name, EGLint fourcc,
                         EGLint width, EGLint height, EGLint offset,
                         const unsigned char expected[2][2])
{
    PFNEGLCREATEIMAGEKHRPROC create_image =
        (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    PFNEGLDESTROYIMAGEKHRPROC destroy_image =
        (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC bind_image =
        (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    if (!create_image || !destroy_image || !bind_image) {
        fprintf(stderr, "%s missing EGLImage entry points\n", name);
        return false;
    }
    const EGLint attribs[] = {
        EGL_WIDTH, width,
        EGL_HEIGHT, height,
        EGL_LINUX_DRM_FOURCC_EXT, fourcc,
        EGL_DMA_BUF_PLANE0_FD_EXT, fd,
        EGL_DMA_BUF_PLANE0_PITCH_EXT, 640,
        EGL_DMA_BUF_PLANE0_OFFSET_EXT, offset,
        EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, DRM_FORMAT_MOD_LINEAR,
        EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, DRM_FORMAT_MOD_LINEAR >> 32,
        EGL_NONE,
    };
    EGLImageKHR image =
        create_image(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, attribs);
    if (image == EGL_NO_IMAGE_KHR) {
        fprintf(stderr, "%s eglCreateImageKHR failed egl_error=0x%x\n", name, eglGetError());
        return false;
    }

    GLuint texture;
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    bind_image(GL_TEXTURE_2D, image);
    GLenum error = glGetError();
    if (error != GL_NO_ERROR) {
        fprintf(stderr, "%s glEGLImageTargetTexture2DOES failed gl_error=0x%x\n", name, error);
        glDeleteTextures(1, &texture);
        destroy_image(display, image);
        return false;
    }
    printf("%s import=ok texture=ok width=%d height=%d pitch=640 offset=%d\n",
           name, width, height, offset);

    GLuint fbo;
    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (status != GL_FRAMEBUFFER_COMPLETE)
        fprintf(stderr, "%s framebuffer incomplete status=0x%x\n", name, status);

    const GLint positions[2][2] = {{0, 0}, {width - 1, height - 1}};
    bool ok = status == GL_FRAMEBUFFER_COMPLETE;
    for (unsigned i = 0; status == GL_FRAMEBUFFER_COMPLETE && i < 2; i++) {
        unsigned char pixel[4];
        glReadPixels(positions[i][0], positions[i][1], 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
        error = glGetError();
        if (error != GL_NO_ERROR) {
            fprintf(stderr, "%s glReadPixels failed gl_error=0x%x\n", name, error);
            ok = false;
            break;
        }
        printf("%s sample=%d,%d rg=[%u,%u] expected=[%u,%u]\n", name,
               positions[i][0], positions[i][1], pixel[0], pixel[1], expected[i][0], expected[i][1]);
        ok = ok && pixel[0] == expected[i][0] && pixel[1] == expected[i][1];
    }
    glDeleteFramebuffers(1, &fbo);
    glDeleteTextures(1, &texture);
    destroy_image(display, image);
    return ok;
}

int main(int argc, char **argv)
{
    if ((argc != 3 && argc != 4) ||
        (strcmp(argv[1], "surfaceless") != 0 && strcmp(argv[1], "device") != 0) ||
        (argc == 4 && strcmp(argv[3], "firefox-context") != 0)) {
        fprintf(stderr, "Usage: %s {surfaceless|device} dmabuf-fd [firefox-context]\n", argv[0]);
        return EXIT_FAILURE;
    }
    EGLDisplay display = get_display(strcmp(argv[1], "surfaceless") == 0);
    EGLint major, minor;
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, &major, &minor)) {
        fprintf(stderr, "%s eglInitialize failed egl_error=0x%x\n", argv[1], eglGetError());
        return EXIT_FAILURE;
    }

    if (!eglBindAPI(EGL_OPENGL_ES_API)) {
        fprintf(stderr, "eglBindAPI failed egl_error=0x%x\n", eglGetError());
        return EXIT_FAILURE;
    }

    bool firefox_context = argc == 4;
    EGLConfig config = EGL_NO_CONFIG_KHR;
    if (!firefox_context) {
        EGLint count;
        const EGLint config_attribs[] = {
            EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_NONE,
        };
        if (!eglChooseConfig(display, config_attribs, &config, 1, &count) || count != 1) {
            fprintf(stderr, "eglChooseConfig failed egl_error=0x%x\n", eglGetError());
            return EXIT_FAILURE;
        }
    }
    const EGLint context_attribs[] = {
        EGL_CONTEXT_CLIENT_VERSION, firefox_context ? 2 : 3, EGL_NONE,
    };
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attribs);
    if (context == EGL_NO_CONTEXT ||
        !eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context)) {
        fprintf(stderr, "EGL context failed egl_error=0x%x\n", eglGetError());
        return EXIT_FAILURE;
    }
    const char *egl_extensions = eglQueryString(display, EGL_EXTENSIONS);
    const char *gl_extensions = (const char *)glGetString(GL_EXTENSIONS);
    printf("platform=%s egl=%d.%d vendor=%s renderer=%s dma_buf_import=%d modifiers=%d gl_image=%d\n",
           argv[1], major, minor, eglQueryString(display, EGL_VENDOR),
           (const char *)glGetString(GL_RENDERER),
           !!strstr(egl_extensions, "EGL_EXT_image_dma_buf_import "),
           !!strstr(egl_extensions, "EGL_EXT_image_dma_buf_import_modifiers"),
           !!strstr(gl_extensions, "GL_OES_EGL_image "));
    if (firefox_context)
        printf("context=no-config ES2-requested GL_VERSION=%s\n",
               (const char *)glGetString(GL_VERSION));
    fflush(stdout);

    int fd = atoi(argv[2]);
    const unsigned char expected_luma[2][2] = {{0x52, 0}, {0x91, 0}};
    const unsigned char expected_chroma[2][2] = {{0x65, 0xbb}, {0x2d, 0x79}};
    bool luma = import_plane(display, fd, "R8", DRM_FORMAT_R8, 640, 368, 0, expected_luma);
    bool chroma = import_plane(display, fd, "GR88", DRM_FORMAT_GR88, 320, 184, 237568, expected_chroma);
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(display, context);
    eglTerminate(display);
    return luma && chroma ? EXIT_SUCCESS : EXIT_FAILURE;
}
