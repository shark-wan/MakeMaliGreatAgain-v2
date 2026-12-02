#define _GNU_SOURCE
#include <inttypes.h>
#include <linux/input-event-codes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

#include "presentation-time.h"
#include "viewporter.h"
#include "xdg-shell.h"

struct probe {
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct wl_surface *surface;
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct wl_touch *touch;
    struct wl_buffer *color[2];
    struct xdg_wm_base *shell;
    struct wp_presentation *presentation;
    struct wp_viewporter *viewporter;
    struct wp_viewport *viewport;
    struct wp_presentation_feedback *feedback;
    int width, height;
    uint32_t sequence;
    bool monotonic, configured, pointer_inside, failed, ready;
};

static uint64_t monotonic_ns(void)
{
    struct timespec stamp;
    if (clock_gettime(CLOCK_MONOTONIC, &stamp) < 0)
        return 0;
    return (uint64_t)stamp.tv_sec * 1000000000 + stamp.tv_nsec;
}

static void feedback_sync(void *data, struct wp_presentation_feedback *feedback,
                          struct wl_output *output)
{
    (void)data;
    (void)feedback;
    (void)output;
}

static void feedback_presented(void *data, struct wp_presentation_feedback *feedback,
                               uint32_t sec_hi, uint32_t sec_lo, uint32_t nsec,
                               uint32_t refresh, uint32_t seq_hi, uint32_t seq_lo,
                               uint32_t flags)
{
    struct probe *p = data;
    (void)seq_hi;
    (void)seq_lo;
    const uint64_t sec = ((uint64_t)sec_hi << 32) | sec_lo;
    printf("ack\t%" PRIu32 "\t%" PRIu64 "\t%" PRIu32 "\t%" PRIu32 "\n",
           p->sequence, sec * 1000000000 + nsec, refresh, flags);
    wp_presentation_feedback_destroy(feedback);
    p->feedback = NULL;
    if (!p->ready) {
        p->ready = true;
        puts("ready");
    }
}

static void feedback_discarded(void *data, struct wp_presentation_feedback *feedback)
{
    struct probe *p = data;
    fprintf(stderr, "compositor discarded update %" PRIu32 "\n", p->sequence);
    wp_presentation_feedback_destroy(feedback);
    p->feedback = NULL;
    p->failed = true;
}

static const struct wp_presentation_feedback_listener feedback_events = {
    .sync_output = feedback_sync,
    .presented = feedback_presented,
    .discarded = feedback_discarded,
};

static void update(struct probe *p, const char *kind, uint32_t input_ms, uint64_t received_ns)
{
    if (p->feedback || p->failed || !p->configured) {
        p->failed = true;
        return;
    }
    wl_surface_attach(p->surface, p->color[p->sequence & 1], 0, 0);
    wl_surface_damage(p->surface, 0, 0, p->width, p->height);
    p->feedback = wp_presentation_feedback(p->presentation, p->surface);
    wp_presentation_feedback_add_listener(p->feedback, &feedback_events, p);
    uint64_t commit_ns = monotonic_ns();
    wl_surface_commit(p->surface);
    printf("commit\t%" PRIu32 "\t%s\t%" PRIu32 "\t%" PRIu64 "\t%" PRIu64 "\n",
           p->sequence, kind, input_ms, received_ns, commit_ns);
}

static void input_down(struct probe *p, const char *kind, uint32_t input_ms)
{
    if (p->ready) {
        uint64_t received_ns = monotonic_ns();
        p->sequence++;
        update(p, kind, input_ms, received_ns);
    }
}

static void touch_down(void *data, struct wl_touch *touch, uint32_t serial, uint32_t time,
                       struct wl_surface *surface, int32_t id, wl_fixed_t x, wl_fixed_t y)
{
    (void)touch;
    (void)serial;
    (void)id;
    (void)x;
    (void)y;
    struct probe *p = data;
    if (surface == p->surface)
        input_down(p, "touch", time);
}

static void touch_up(void *data, struct wl_touch *touch, uint32_t serial, uint32_t time, int32_t id)
{ (void)data; (void)touch; (void)serial; (void)time; (void)id; }

static void touch_motion(void *data, struct wl_touch *touch, uint32_t time, int32_t id,
                         wl_fixed_t x, wl_fixed_t y)
{ (void)data; (void)touch; (void)time; (void)id; (void)x; (void)y; }

static void touch_frame(void *data, struct wl_touch *touch)
{ (void)data; (void)touch; }

static const struct wl_touch_listener touch_events = {
    .down = touch_down,
    .up = touch_up,
    .motion = touch_motion,
    .frame = touch_frame,
    .cancel = touch_frame,
};

static void pointer_enter(void *data, struct wl_pointer *pointer, uint32_t serial,
                          struct wl_surface *surface, wl_fixed_t x, wl_fixed_t y)
{
    (void)x;
    (void)y;
    struct probe *p = data;
    p->pointer_inside = (surface == p->surface);
    wl_pointer_set_cursor(pointer, serial, NULL, 0, 0);
}

static void pointer_leave(void *data, struct wl_pointer *pointer, uint32_t serial,
                          struct wl_surface *surface)
{
    (void)pointer;
    (void)serial;
    (void)surface;
    ((struct probe *)data)->pointer_inside = false;
}

static void pointer_motion(void *data, struct wl_pointer *pointer, uint32_t time,
                           wl_fixed_t x, wl_fixed_t y)
{ (void)data; (void)pointer; (void)time; (void)x; (void)y; }

static void pointer_button(void *data, struct wl_pointer *pointer, uint32_t serial,
                           uint32_t time, uint32_t button, uint32_t state)
{
    (void)pointer;
    (void)serial;
    struct probe *p = data;
    if (p->pointer_inside && button == BTN_LEFT && state == WL_POINTER_BUTTON_STATE_PRESSED)
        input_down(p, "pointer", time);
}

static void pointer_axis(void *data, struct wl_pointer *pointer, uint32_t time,
                         uint32_t axis, wl_fixed_t value)
{ (void)data; (void)pointer; (void)time; (void)axis; (void)value; }

static const struct wl_pointer_listener pointer_events = {
    .enter = pointer_enter,
    .leave = pointer_leave,
    .motion = pointer_motion,
    .button = pointer_button,
    .axis = pointer_axis,
};

static void seat_capabilities(void *data, struct wl_seat *seat, uint32_t capabilities)
{
    struct probe *p = data;
    if (capabilities & WL_SEAT_CAPABILITY_TOUCH) {
        if (!p->touch) {
            p->touch = wl_seat_get_touch(seat);
            wl_touch_add_listener(p->touch, &touch_events, p);
        }
    } else if (p->touch) {
        wl_touch_destroy(p->touch);
        p->touch = NULL;
    }
    if (capabilities & WL_SEAT_CAPABILITY_POINTER) {
        if (!p->pointer) {
            p->pointer = wl_seat_get_pointer(seat);
            wl_pointer_add_listener(p->pointer, &pointer_events, p);
        }
    } else if (p->pointer) {
        wl_pointer_destroy(p->pointer);
        p->pointer = NULL;
        p->pointer_inside = false;
    }
}

static const struct wl_seat_listener seat_events = { .capabilities = seat_capabilities };

static void shell_ping(void *data, struct xdg_wm_base *shell, uint32_t serial)
{
    (void)data;
    xdg_wm_base_pong(shell, serial);
}

static const struct xdg_wm_base_listener shell_events = { .ping = shell_ping };

static void clock_id(void *data, struct wp_presentation *presentation, uint32_t clock)
{
    (void)presentation;
    ((struct probe *)data)->monotonic = clock == CLOCK_MONOTONIC;
}

static const struct wp_presentation_listener presentation_events = { .clock_id = clock_id };

static void registry_global(void *data, struct wl_registry *registry, uint32_t id,
                            const char *name, uint32_t version)
{
    struct probe *p = data;
    (void)version;
    if (strcmp(name, wl_compositor_interface.name) == 0)
        p->compositor = wl_registry_bind(registry, id, &wl_compositor_interface, 1);
    else if (strcmp(name, wl_shm_interface.name) == 0)
        p->shm = wl_registry_bind(registry, id, &wl_shm_interface, 1);
    else if (strcmp(name, wl_seat_interface.name) == 0 && !p->seat) {
        p->seat = wl_registry_bind(registry, id, &wl_seat_interface, 1);
        wl_seat_add_listener(p->seat, &seat_events, p);
    } else if (strcmp(name, xdg_wm_base_interface.name) == 0) {
        p->shell = wl_registry_bind(registry, id, &xdg_wm_base_interface, 1);
        xdg_wm_base_add_listener(p->shell, &shell_events, p);
    } else if (strcmp(name, wp_viewporter_interface.name) == 0)
        p->viewporter = wl_registry_bind(registry, id, &wp_viewporter_interface, 1);
    else if (strcmp(name, wp_presentation_interface.name) == 0) {
        p->presentation = wl_registry_bind(registry, id, &wp_presentation_interface, 1);
        wp_presentation_add_listener(p->presentation, &presentation_events, p);
    }
}

static void registry_remove(void *data, struct wl_registry *registry, uint32_t id)
{ (void)data; (void)registry; (void)id; }

static const struct wl_registry_listener registry_events = {
    .global = registry_global,
    .global_remove = registry_remove,
};

static void surface_configure(void *data, struct xdg_surface *xdg, uint32_t serial)
{
    struct probe *p = data;
    xdg_surface_ack_configure(xdg, serial);
    if (!p->configured && p->width > 0 && p->height > 0) {
        p->configured = true;
        wp_viewport_set_destination(p->viewport, p->width, p->height);
        update(p, "initial", 0, 0);
    }
}

static const struct xdg_surface_listener surface_events = { .configure = surface_configure };

static void toplevel_configure(void *data, struct xdg_toplevel *toplevel, int32_t width,
                               int32_t height, struct wl_array *states)
{
    (void)toplevel;
    struct probe *p = data;
    uint32_t *state;
    wl_array_for_each(state, states) {
        if (*state == XDG_TOPLEVEL_STATE_FULLSCREEN && width > 0 && height > 0) {
            if (p->configured && (width != p->width || height != p->height))
                p->failed = true;
            p->width = width;
            p->height = height;
            break;
        }
    }
}

static void toplevel_close(void *data, struct xdg_toplevel *toplevel)
{
    (void)toplevel;
    ((struct probe *)data)->failed = true;
}

static const struct xdg_toplevel_listener toplevel_events = {
    .configure = toplevel_configure,
    .close = toplevel_close,
};

static bool create_colors(struct probe *p)
{
    const uint32_t colors[] = {0xff204060, 0xff70c040};
    int fd = memfd_create("mmga-colors", MFD_CLOEXEC);
    if (fd < 0)
        return false;
    if (write(fd, colors, sizeof(colors)) != sizeof(colors)) {
        close(fd);
        return false;
    }
    struct wl_shm_pool *pool = wl_shm_create_pool(p->shm, fd, sizeof(colors));
    close(fd);
    for (size_t i = 0; i < 2; i++) {
        p->color[i] = wl_shm_pool_create_buffer(pool, i * sizeof(uint32_t), 1, 1,
                                               sizeof(uint32_t), WL_SHM_FORMAT_XRGB8888);
    }
    wl_shm_pool_destroy(pool);
    return true;
}

int main(void)
{
    struct probe p = {0};
    setvbuf(stdout, NULL, _IOLBF, 0);
    struct wl_display *display = wl_display_connect(NULL);
    if (!display) {
        fputs("unable to connect to Wayland\n", stderr);
        return 1;
    }
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_events, &p);
    if (wl_display_roundtrip(display) < 0 || wl_display_roundtrip(display) < 0 ||
        !p.compositor || !p.shell || !p.shm || !p.seat || !p.viewporter || !p.monotonic ||
        !create_colors(&p)) {
        fputs("required Wayland globals or monotonic presentation clock unavailable\n", stderr);
        wl_display_disconnect(display);
        return 1;
    }
    p.surface = wl_compositor_create_surface(p.compositor);
    p.viewport = wp_viewporter_get_viewport(p.viewporter, p.surface);
    struct xdg_surface *xdg = xdg_wm_base_get_xdg_surface(p.shell, p.surface);
    xdg_surface_add_listener(xdg, &surface_events, &p);
    struct xdg_toplevel *toplevel = xdg_surface_get_toplevel(xdg);
    xdg_toplevel_add_listener(toplevel, &toplevel_events, &p);
    xdg_toplevel_set_title(toplevel, "MMGA Input Probe");
    xdg_toplevel_set_app_id(toplevel, "org.mmga.inputprobe");
    xdg_toplevel_set_fullscreen(toplevel, NULL);
    wl_surface_commit(p.surface);
    while (!p.failed && wl_display_dispatch(display) >= 0) {
    }
    wl_display_disconnect(display);
    return 1;
}
