/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _POSIX_C_SOURCE 200809L
#include "yv12-prime2.h"

#include <drm_fourcc.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <unistd.h>
#include <va/va_drmcommon.h>

static bool valid_export(const VADRMPRIMESurfaceDescriptor *output,
                         const struct mmga_yv12_frame *frame, int source_fd)
{
    if (output->fourcc != VA_FOURCC_YV12 || output->width != frame->width ||
        output->height != frame->height || output->num_objects != 1 || output->num_layers != 3 ||
        output->objects[0].fd == source_fd || output->objects[0].size != frame->object_size ||
        output->objects[0].drm_format_modifier != DRM_FORMAT_MOD_LINEAR ||
        !yv12_same_object(frame, output->objects[0].fd))
        return false;

    for (unsigned i = 0; i < 3; i++) {
        if (output->layers[i].drm_format != DRM_FORMAT_R8 || output->layers[i].num_planes != 1 ||
            output->layers[i].object_index[0] != 0 ||
            output->layers[i].offset[0] != frame->offsets[i] ||
            output->layers[i].pitch[0] != frame->pitches[i])
            return false;
    }
    return true;
}

int yv12_prime2_roundtrip(VADisplay display, const struct mmga_yv12_frame *frame, int source_fd)
{
    if ((frame->magic != MMGA_YV12_FULL_CROP_MAGIC && frame->magic != MMGA_YV12_FIXTURE_CROP_MAGIC) ||
        frame->object_size > UINT32_MAX ||
        !yv12_valid_frame(frame, source_fd)) {
        fprintf(stderr, "YV12_PRIME2 frame=%u unverified crop, layout or source DMA-BUF\n",
                frame->sequence);
        return -1;
    }

    VADRMPRIMESurfaceDescriptor input = {
        .fourcc = VA_FOURCC_YV12, .width = frame->width, .height = frame->height,
        .num_objects = 1, .num_layers = 3,
        .objects = {{.fd = source_fd, .size = frame->object_size,
                     .drm_format_modifier = DRM_FORMAT_MOD_LINEAR}},
    };
    for (unsigned i = 0; i < 3; i++) {
        input.layers[i].drm_format = DRM_FORMAT_R8;
        input.layers[i].num_planes = 1;
        input.layers[i].offset[0] = frame->offsets[i];
        input.layers[i].pitch[0] = frame->pitches[i];
    }

    VASurfaceAttrib attributes[] = {
        { .type = VASurfaceAttribPixelFormat, .flags = VA_SURFACE_ATTRIB_SETTABLE,
          .value = { .type = VAGenericValueTypeInteger, .value.i = VA_FOURCC_YV12 } },
        { .type = VASurfaceAttribMemoryType, .flags = VA_SURFACE_ATTRIB_SETTABLE,
          .value = { .type = VAGenericValueTypeInteger,
                     .value.i = VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2 } },
        { .type = VASurfaceAttribExternalBufferDescriptor, .flags = VA_SURFACE_ATTRIB_SETTABLE,
          .value = { .type = VAGenericValueTypePointer, .value.p = &input } },
    };
    VASurfaceID surface;
    VAStatus status = vaCreateSurfaces(display, VA_RT_FORMAT_YUV420, frame->width, frame->height,
                                       &surface, 1, attributes, 3);
    if (status != VA_STATUS_SUCCESS) {
        fprintf(stderr, "YV12_PRIME2 vaCreateSurfaces: %s\n", vaErrorStr(status));
        return -1;
    }

    VADRMPRIMESurfaceDescriptor output = {0};
    status = vaExportSurfaceHandle(display, surface, VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2,
                                   VA_EXPORT_SURFACE_READ_ONLY | VA_EXPORT_SURFACE_SEPARATE_LAYERS,
                                   &output);
    VAStatus destroyed = vaDestroySurfaces(display, &surface, 1);
    if (destroyed != VA_STATUS_SUCCESS)
        fprintf(stderr, "YV12_PRIME2 vaDestroySurfaces: %s\n", vaErrorStr(destroyed));
    if (status != VA_STATUS_SUCCESS) {
        fprintf(stderr, "YV12_PRIME2 vaExportSurfaceHandle: %s\n", vaErrorStr(status));
        return -1;
    }

    int fd = output.objects[0].fd;
    if (destroyed != VA_STATUS_SUCCESS || !valid_export(&output, frame, source_fd) ||
        fcntl(fd, F_SETFD, FD_CLOEXEC) != 0) {
        for (unsigned i = 0; i < output.num_objects &&
                            i < sizeof(output.objects) / sizeof(output.objects[0]); i++) {
            if (output.objects[i].fd >= 0 && output.objects[i].fd != source_fd)
                close(output.objects[i].fd);
        }
        fprintf(stderr, "YV12_PRIME2 frame=%u export rejected\n", frame->sequence);
        return -1;
    }

    printf("YV12_PRIME2 frame=%u dev=%" PRIu64 " ino=%" PRIu64 " size=%" PRIu64
           " offsets=%u,%u,%u pitches=%u,%u,%u extent=%ux%u\n", frame->sequence,
           frame->object_device, frame->object_inode, frame->object_size,
           frame->offsets[0], frame->offsets[1], frame->offsets[2],
           frame->pitches[0], frame->pitches[1], frame->pitches[2], frame->width, frame->height);
    return fd;
}
