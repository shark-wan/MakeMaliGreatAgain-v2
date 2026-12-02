#define _GNU_SOURCE
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>

#include "xdg-shell-client-protocol.h"

struct client {
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct xdg_wm_base *wm;
    struct wl_surface *surface;
    struct wl_buffer *buffer;
};

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version)
{
    struct client *client = data;
    (void)version;
    if (strcmp(interface, wl_compositor_interface.name) == 0)
        client->compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 1);
    else if (strcmp(interface, wl_shm_interface.name) == 0)
        client->shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
    else if (strcmp(interface, xdg_wm_base_interface.name) == 0)
        client->wm = wl_registry_bind(registry, name, &xdg_wm_base_interface, 1);
}

static void global_remove(void *data, struct wl_registry *registry, uint32_t name)
{
    (void)data;
    (void)registry;
    (void)name;
}

static void ping(void *data, struct xdg_wm_base *wm, uint32_t serial)
{
    (void)data;
    xdg_wm_base_pong(wm, serial);
}

static void configure(void *data, struct xdg_surface *surface, uint32_t serial)
{
    struct client *client = data;
    xdg_surface_ack_configure(surface, serial);
    wl_surface_attach(client->surface, client->buffer, 0, 0);
    wl_surface_damage(client->surface, 0, 0, INT32_MAX, INT32_MAX);
    wl_surface_commit(client->surface);
}

static void toplevel_configure(void *data, struct xdg_toplevel *toplevel,
                               int32_t width, int32_t height, struct wl_array *states)
{
    (void)data;
    (void)toplevel;
    (void)width;
    (void)height;
    (void)states;
}

static void toplevel_close(void *data, struct xdg_toplevel *toplevel)
{
    (void)data;
    (void)toplevel;
    exit(0);
}

int main(int argc, char **argv)
{
    if (argc != 2 || (strcmp(argv[1], "argb") && strcmp(argv[1], "xrgb"))) {
        fprintf(stderr, "Usage: %s argb|xrgb\n", argv[0]);
        return 2;
    }
    const int argb = strcmp(argv[1], "argb") == 0;
    // Both buffers are opaque. Distinct colors identify stale frames in a screenshot.
    const uint32_t format = argb ? WL_SHM_FORMAT_ARGB8888 : WL_SHM_FORMAT_XRGB8888;
    const uint32_t pixel = argb ? 0xff0bf047 : 0xffef430a;
    enum { width = 320, height = 320, stride = width * 4, bytes = stride * height };
    struct client client = {0};
    struct wl_display *display = wl_display_connect(NULL);
    if (!display) {
        perror("wl_display_connect");
        return 1;
    }

    const struct wl_registry_listener registry_listener = { global, global_remove };
    const struct xdg_wm_base_listener wm_listener = { ping };
    const struct xdg_surface_listener surface_listener = { configure };
    const struct xdg_toplevel_listener toplevel_listener = {
        .configure = toplevel_configure,
        .close = toplevel_close,
    };
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_listener, &client);
    if (wl_display_roundtrip(display) < 0 || !client.compositor || !client.shm || !client.wm) {
        fprintf(stderr, "required Wayland globals missing\n");
        return 1;
    }
    xdg_wm_base_add_listener(client.wm, &wm_listener, &client);

    int fd = memfd_create("mmga-shm-format", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, bytes) < 0) {
        perror("allocate SHM buffer");
        return 1;
    }
    uint32_t *pixels = mmap(NULL, bytes, PROT_WRITE, MAP_SHARED, fd, 0);
    if (pixels == MAP_FAILED) {
        perror("mmap SHM buffer");
        return 1;
    }
    for (size_t i = 0; i < width * height; i++)
        pixels[i] = pixel;
    munmap(pixels, bytes);
    struct wl_shm_pool *pool = wl_shm_create_pool(client.shm, fd, bytes);
    client.buffer = wl_shm_pool_create_buffer(pool, 0, width, height, stride, format);
    wl_shm_pool_destroy(pool);
    close(fd);

    client.surface = wl_compositor_create_surface(client.compositor);
    struct xdg_surface *shell_surface = xdg_wm_base_get_xdg_surface(client.wm, client.surface);
    xdg_surface_add_listener(shell_surface, &surface_listener, &client);
    struct xdg_toplevel *toplevel = xdg_surface_get_toplevel(shell_surface);
    xdg_toplevel_add_listener(toplevel, &toplevel_listener, &client);
    xdg_toplevel_set_title(toplevel, argb ? "MMGA ARGB8888" : "MMGA XRGB8888");
    wl_surface_commit(client.surface);
    while (wl_display_dispatch(display) >= 0) {}
    wl_display_disconnect(display);
    return 1;
}
