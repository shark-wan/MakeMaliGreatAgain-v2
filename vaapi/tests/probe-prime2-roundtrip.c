#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <drm_fourcc.h>
#include <linux/dma-buf.h>
#include <va/va.h>
#include <va/va_drm.h>
#include <va/va_drmcommon.h>

enum { width = 640, height = 360, iterations = 20 };

static const struct format_case {
    const char *name;
    unsigned rt;
    uint32_t va;
    uint32_t drm;
    uint8_t pixel[4];
} formats[] = {
    { "NV12", VA_RT_FORMAT_YUV420, VA_FOURCC_NV12, DRM_FORMAT_NV12, { 63, 102, 240 } },
    { "ARGB", VA_RT_FORMAT_RGB32, VA_FOURCC_ARGB, DRM_FORMAT_BGRA8888, { 255, 221, 83, 37 } },
    { "BGRA", VA_RT_FORMAT_RGB32, VA_FOURCC_BGRA, DRM_FORMAT_ARGB8888, { 37, 83, 221, 255 } },
};

static void require(int condition, const char *reason)
{
    if (!condition) {
        fprintf(stderr, "%s\n", reason);
        exit(EXIT_FAILURE);
    }
}

static void check_va(VAStatus status, const char *operation)
{
    if (status != VA_STATUS_SUCCESS) {
        fprintf(stderr, "%s: %s\n", operation, vaErrorStr(status));
        exit(EXIT_FAILURE);
    }
}

static unsigned fd_count(void)
{
    DIR *dir = opendir("/proc/self/fd");
    require(dir != NULL, "cannot count process file descriptors");
    unsigned count = 0;
    const struct dirent *entry;
    while ((entry = readdir(dir)))
        if (entry->d_name[0] != '.')
            count++;
    closedir(dir);
    return count;
}

static void dma_sync(int fd, uint64_t flags)
{
    struct dma_buf_sync sync = { .flags = flags };
    require(ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync) == 0, "DMA_BUF_IOCTL_SYNC failed");
}

static VADRMPRIMESurfaceDescriptor export_surface(VADisplay display, VASurfaceID surface,
                                                  const struct format_case *format,
                                                  unsigned layer_mode)
{
    VADRMPRIMESurfaceDescriptor desc = {0};
    check_va(vaExportSurfaceHandle(display, surface, VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2,
                                   VA_EXPORT_SURFACE_READ_ONLY | layer_mode, &desc),
             "vaExportSurfaceHandle");
    const int nv12 = format->va == VA_FOURCC_NV12;
    const int separate = layer_mode == VA_EXPORT_SURFACE_SEPARATE_LAYERS;
    require(desc.fourcc == format->va && desc.width == width && desc.height == height &&
            desc.num_objects == 1 && desc.num_layers == (nv12 && separate ? 2u : 1u),
            "unexpected PRIME2 descriptor");
    struct stat info;
    require(fstat(desc.objects[0].fd, &info) == 0 && info.st_size == desc.objects[0].size &&
            desc.objects[0].drm_format_modifier == DRM_FORMAT_MOD_LINEAR,
            "unexpected PRIME2 object");
    require(desc.layers[0].num_planes == (nv12 && !separate ? 2u : 1u) &&
            desc.layers[0].drm_format == (nv12 && separate ? DRM_FORMAT_R8 : format->drm) &&
            desc.layers[0].object_index[0] == 0 && desc.layers[0].offset[0] == 0 &&
            desc.layers[0].pitch[0] == (nv12 ? width : width * 4),
            "unexpected first layer");
    if (nv12) {
        const unsigned uv_layer = separate ? 1 : 0;
        const unsigned uv_plane = separate ? 0 : 1;
        require((!separate || (desc.layers[1].num_planes == 1 &&
                               desc.layers[1].drm_format == DRM_FORMAT_GR88)) &&
                desc.layers[uv_layer].object_index[uv_plane] == 0 &&
                desc.layers[uv_layer].pitch[uv_plane] == width &&
                desc.layers[uv_layer].offset[uv_plane] == 237568,
                "unexpected NV12 chroma layer");
    }
    return desc;
}

static void check_pixels(VADisplay display, VASurfaceID surface,
                         const struct format_case *format,
                         const VADRMPRIMESurfaceDescriptor *desc)
{
    const int nv12 = format->va == VA_FOURCC_NV12;
    const int fd = desc->objects[0].fd;
    const size_t size = desc->objects[0].size;
    uint8_t *map = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    require(map != MAP_FAILED, "cannot map exported DMA-BUF");
    const unsigned y = 23, x = 38, pitch = desc->layers[0].pitch[0];
    dma_sync(fd, DMA_BUF_SYNC_START | DMA_BUF_SYNC_WRITE);
    if (nv12) {
        map[y * pitch + x] = format->pixel[0];
        memcpy(map + desc->layers[0].offset[1] + (y / 2) * pitch + x, &format->pixel[1], 2);
    } else {
        memcpy(map + y * pitch + x * 4, format->pixel, 4);
    }
    dma_sync(fd, DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE);
    munmap(map, size);

    VAImageFormat image_format = {
        .fourcc = format->va, .byte_order = VA_LSB_FIRST,
        .bits_per_pixel = nv12 ? 12 : 32, .depth = nv12 ? 0 : 32,
    };
    VAImage image;
    check_va(vaCreateImage(display, &image_format, width, height, &image), "vaCreateImage");
    check_va(vaGetImage(display, surface, 0, 0, width, height, image.image_id), "vaGetImage");
    void *data;
    check_va(vaMapBuffer(display, image.buf, &data), "vaMapBuffer");
    const uint8_t *pixels = data;
    if (nv12) {
        require(pixels[image.offsets[0] + y * image.pitches[0] + x] == format->pixel[0] &&
                !memcmp(pixels + image.offsets[1] + (y / 2) * image.pitches[1] + x,
                        &format->pixel[1], 2),
                "NV12 imported surface disagrees with exported pixels");
    } else {
        require(!memcmp(pixels + image.offsets[0] + y * image.pitches[0] + x * 4,
                        format->pixel, 4),
                "RGB32 imported surface disagrees with exported bytes");
    }
    check_va(vaUnmapBuffer(display, image.buf), "vaUnmapBuffer");
    check_va(vaDestroyImage(display, image.image_id), "vaDestroyImage");
}

static void roundtrip(VADisplay display, const struct format_case *format)
{
    VASurfaceAttrib pixel = {
        .type = VASurfaceAttribPixelFormat, .flags = VA_SURFACE_ATTRIB_SETTABLE,
        .value = { .type = VAGenericValueTypeInteger, .value.i = format->va },
    };
    VASurfaceID surface;
    const int default_format = format->va == VA_FOURCC_ARGB;
    check_va(vaCreateSurfaces(display, format->rt, width, height, &surface, 1,
                             default_format ? NULL : &pixel, default_format ? 0 : 1),
             "vaCreateSurfaces");
    VADRMPRIMESurfaceDescriptor separate =
        export_surface(display, surface, format, VA_EXPORT_SURFACE_SEPARATE_LAYERS);
    close(separate.objects[0].fd);
    VADRMPRIMESurfaceDescriptor composed =
        export_surface(display, surface, format, VA_EXPORT_SURFACE_COMPOSED_LAYERS);
    VASurfaceAttrib external[] = {
        { .type = VASurfaceAttribMemoryType, .flags = VA_SURFACE_ATTRIB_SETTABLE,
          .value = { .type = VAGenericValueTypeInteger,
                     .value.i = VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2 } },
        { .type = VASurfaceAttribExternalBufferDescriptor, .flags = VA_SURFACE_ATTRIB_SETTABLE,
          .value = { .type = VAGenericValueTypePointer, .value.p = &composed } },
    };
    VASurfaceID imported;
    check_va(vaCreateSurfaces(display, format->rt, width, height, &imported, 1, external, 2),
             "vaCreateSurfaces PRIME2 import");
    check_pixels(display, imported, format, &composed);
    check_va(vaDestroySurfaces(display, &imported, 1), "vaDestroySurfaces imported");
    close(composed.objects[0].fd);
    check_va(vaDestroySurfaces(display, &surface, 1), "vaDestroySurfaces producer");
}

int main(void)
{
    const int fd = open("/dev/mali0", O_RDWR | O_CLOEXEC);
    require(fd >= 0, "cannot open /dev/mali0");
    VADisplay display = vaGetDisplayDRM(fd);
    require(display != NULL, "cannot open VA display");
    int major, minor;
    check_va(vaInitialize(display, &major, &minor), "vaInitialize");
    printf("libva=%d.%d vendor=%s\n", major, minor, vaQueryVendorString(display));
    for (unsigned i = 0; i < sizeof(formats) / sizeof(formats[0]); ++i) {
        roundtrip(display, &formats[i]);
        const unsigned baseline = fd_count();
        for (unsigned run = 0; run < iterations; ++run)
            roundtrip(display, &formats[i]);
        require(fd_count() == baseline, "PRIME2 round trips leaked file descriptors");
        printf("%s PRIME2 separate + composed + pixel readback: %u/%u, fd count=%u\n",
               formats[i].name, iterations + 1, iterations + 1, baseline);
    }
    check_va(vaTerminate(display), "vaTerminate");
    close(fd);
    return EXIT_SUCCESS;
}
