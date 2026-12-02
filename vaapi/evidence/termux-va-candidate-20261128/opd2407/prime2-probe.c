#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <va/va.h>
#include <va/va_drm.h>
#include <va/va_drmcommon.h>

int main(void)
{
    int fd = open("/dev/mali0", O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        perror("open /dev/mali0");
        return EXIT_FAILURE;
    }

    VADisplay display = vaGetDisplayDRM(fd);
    int major, minor;
    if (!display || vaInitialize(display, &major, &minor) != VA_STATUS_SUCCESS) {
        fprintf(stderr, "VA display initialization failed\n");
        close(fd);
        return EXIT_FAILURE;
    }

    VASurfaceAttrib pixel_format = {
        .type = VASurfaceAttribPixelFormat,
        .flags = VA_SURFACE_ATTRIB_SETTABLE,
        .value = { .type = VAGenericValueTypeInteger, .value.i = VA_FOURCC_NV12 },
    };
    VASurfaceID surface;
    VAStatus status = vaCreateSurfaces(display, VA_RT_FORMAT_YUV420, 96, 96,
                                      &surface, 1, &pixel_format, 1);
    printf("vaCreateSurfaces NV12 96x96: %d (%s)\n", status, vaErrorStr(status));
    int result = EXIT_FAILURE;
    if (status != VA_STATUS_SUCCESS)
        goto terminate;

    const unsigned layer_modes[] = {
        VA_EXPORT_SURFACE_SEPARATE_LAYERS, VA_EXPORT_SURFACE_COMPOSED_LAYERS,
    };
    result = EXIT_SUCCESS;
    for (unsigned i = 0; i < sizeof(layer_modes) / sizeof(layer_modes[0]); ++i) {
        VADRMPRIMESurfaceDescriptor descriptor = {0};
        status = vaExportSurfaceHandle(display, surface,
                                      VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2,
                                      VA_EXPORT_SURFACE_READ_ONLY | layer_modes[i],
                                      &descriptor);
        printf("vaExportSurfaceHandle PRIME2 layers=%#x: %d (%s) objects=%u\n",
               layer_modes[i], status, vaErrorStr(status), descriptor.num_objects);
        if (status == VA_STATUS_SUCCESS) {
            for (unsigned object = 0; object < descriptor.num_objects; ++object)
                close(descriptor.objects[object].fd);
        } else if (status != VA_STATUS_ERROR_INVALID_SURFACE || descriptor.num_objects != 0) {
            result = EXIT_FAILURE;
        }
    }
    vaDestroySurfaces(display, &surface, 1);

terminate:
    vaTerminate(display);
    close(fd);
    return result;
}
