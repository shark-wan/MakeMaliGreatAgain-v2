/*
 * wayland-egl-trace - record EGL surface creation and swaps for one client.
 *
 * This interposer intentionally wraps only EGL entry points. Wayland protocol
 * request helpers such as wl_surface_attach() are generated as static inline
 * functions and are not dynamic symbols; use WAYLAND_DEBUG=client for protocol
 * messages instead. The trace never calls eglGetError(), so it does not consume
 * an EGL error that the application may need to observe.
 */
#define _GNU_SOURCE

#include <dlfcn.h>
#include <EGL/egl.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

typedef EGLSurface (*egl_create_window_surface_fn)(EGLDisplay, EGLConfig,
                                                   EGLNativeWindowType,
                                                   const EGLint *);
typedef EGLBoolean (*egl_make_current_fn)(EGLDisplay, EGLSurface, EGLSurface,
                                          EGLContext);
typedef EGLBoolean (*egl_swap_buffers_fn)(EGLDisplay, EGLSurface);
typedef EGLBoolean (*egl_swap_buffers_with_damage_fn)(EGLDisplay, EGLSurface,
                                                       const EGLint *, EGLint);
typedef EGLBoolean (*egl_destroy_surface_fn)(EGLDisplay, EGLSurface);

static int trace_fd = -1;
static atomic_ulong trace_sequence;
static egl_create_window_surface_fn next_egl_create_window_surface;
static egl_make_current_fn next_egl_make_current;
static egl_swap_buffers_fn next_egl_swap_buffers;
static egl_swap_buffers_with_damage_fn next_egl_swap_buffers_with_damage;
static egl_destroy_surface_fn next_egl_destroy_surface;

static void trace_line(const char *format, ...)
{
    char line[512];
    struct timespec now;
    unsigned long sequence;
    va_list arguments;

    if (trace_fd < 0) {
        return;
    }

    clock_gettime(CLOCK_MONOTONIC, &now);
    sequence = atomic_fetch_add_explicit(&trace_sequence, 1, memory_order_relaxed);
    int length = snprintf(line, sizeof(line), "%ld.%09ld pid=%ld [%lu] ",
                          (long)now.tv_sec, now.tv_nsec, (long)getpid(), sequence);
    if (length < 0 || (size_t)length >= sizeof(line)) {
        return;
    }

    va_start(arguments, format);
    int appended = vsnprintf(line + length, sizeof(line) - (size_t)length,
                             format, arguments);
    va_end(arguments);
    if (appended < 0) {
        return;
    }

    if ((size_t)appended >= sizeof(line) - (size_t)length - 1) {
        length = (int)sizeof(line) - 2;
    } else {
        length += appended;
    }
    line[length++] = '\n';
    (void)write(trace_fd, line, (size_t)length);
}

__attribute__((constructor))
static void initialize_trace(void)
{
    const char *path = getenv("MMGA_TRACE_FILE");
    if (path && *path) {
        trace_fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0666);
    }

    next_egl_create_window_surface =
        (egl_create_window_surface_fn)dlsym(RTLD_NEXT, "eglCreateWindowSurface");
    next_egl_make_current =
        (egl_make_current_fn)dlsym(RTLD_NEXT, "eglMakeCurrent");
    next_egl_swap_buffers =
        (egl_swap_buffers_fn)dlsym(RTLD_NEXT, "eglSwapBuffers");
    next_egl_swap_buffers_with_damage =
        (egl_swap_buffers_with_damage_fn)dlsym(RTLD_NEXT,
                                               "eglSwapBuffersWithDamageKHR");
    next_egl_destroy_surface =
        (egl_destroy_surface_fn)dlsym(RTLD_NEXT, "eglDestroySurface");
}

__attribute__((destructor))
static void close_trace(void)
{
    if (trace_fd >= 0) {
        close(trace_fd);
        trace_fd = -1;
    }
}

EGLSurface eglCreateWindowSurface(EGLDisplay display, EGLConfig config,
                                  EGLNativeWindowType native_window,
                                  const EGLint *attributes)
{
    if (!next_egl_create_window_surface) {
        trace_line("eglCreateWindowSurface unavailable");
        return EGL_NO_SURFACE;
    }

    EGLSurface surface = next_egl_create_window_surface(display, config,
                                                        native_window, attributes);
    trace_line("eglCreateWindowSurface display=%p native_window=%p -> surface=%p",
               display, native_window, surface);
    return surface;
}

EGLBoolean eglMakeCurrent(EGLDisplay display, EGLSurface draw, EGLSurface read,
                          EGLContext context)
{
    if (!next_egl_make_current) {
        trace_line("eglMakeCurrent unavailable");
        return EGL_FALSE;
    }

    EGLBoolean result = next_egl_make_current(display, draw, read, context);
    trace_line("eglMakeCurrent display=%p draw=%p read=%p context=%p -> %u",
               display, draw, read, context, result);
    return result;
}

EGLBoolean eglSwapBuffers(EGLDisplay display, EGLSurface surface)
{
    if (!next_egl_swap_buffers) {
        trace_line("eglSwapBuffers unavailable");
        return EGL_FALSE;
    }

    EGLBoolean result = next_egl_swap_buffers(display, surface);
    trace_line("eglSwapBuffers display=%p surface=%p -> %u",
               display, surface, result);
    return result;
}

EGLBoolean eglSwapBuffersWithDamageKHR(EGLDisplay display, EGLSurface surface,
                                       const EGLint *rectangles,
                                       EGLint rectangle_count)
{
    if (!next_egl_swap_buffers_with_damage) {
        trace_line("eglSwapBuffersWithDamageKHR unavailable");
        return EGL_FALSE;
    }

    EGLBoolean result = next_egl_swap_buffers_with_damage(
        display, surface, rectangles, rectangle_count);
    trace_line("eglSwapBuffersWithDamageKHR display=%p surface=%p rectangles=%d -> %u",
               display, surface, rectangle_count, result);
    return result;
}

EGLBoolean eglDestroySurface(EGLDisplay display, EGLSurface surface)
{
    if (!next_egl_destroy_surface) {
        trace_line("eglDestroySurface unavailable");
        return EGL_FALSE;
    }

    EGLBoolean result = next_egl_destroy_surface(display, surface);
    trace_line("eglDestroySurface display=%p surface=%p -> %u",
               display, surface, result);
    return result;
}
