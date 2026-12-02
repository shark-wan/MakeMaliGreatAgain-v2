/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "mapper-metadata.h"

#include <dlfcn.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>

static const AIMapper *mapper;
static const native_handle_t *(*get_native_handle)(const AHardwareBuffer *);

const AIMapper *mmga_mapper_init(void)
{
    if (mapper)
        return mapper;

    void *vndk = dlopen("libvndksupport.so", RTLD_NOW | RTLD_LOCAL);
    void *native_window = dlopen("libnativewindow.so", RTLD_NOW | RTLD_LOCAL);
    if (!vndk || !native_window) {
        const char *reason = dlerror();
        fprintf(stderr, "mapper prerequisites unavailable: %s\n",
                reason ? reason : "unknown loader error");
        return NULL;
    }
    void *(*load_sphal)(const char *, int) = dlsym(vndk, "android_load_sphal_library");
    get_native_handle = dlsym(native_window, "AHardwareBuffer_getNativeHandle");
    if (!load_sphal || !get_native_handle) {
        fprintf(stderr, "mapper prerequisites lack required symbols\n");
        return NULL;
    }

    const char *path = "/vendor/lib64/hw/mapper.mediatek.so";
    void *module = load_sphal(path, RTLD_NOW | RTLD_LOCAL);
    if (!module) {
        const char *reason = dlerror();
        fprintf(stderr, "mapper load path=%s error=%s\n", path,
                reason ? reason : "unknown loader error");
        return NULL;
    }
    AIMapper_Error (*load_mapper)(AIMapper **) = dlsym(module, "AIMapper_loadIMapper");
    const uint32_t *hal_version = dlsym(module, "ANDROID_HAL_MAPPER_VERSION");
    if (!load_mapper || !hal_version || *hal_version < AIMAPPER_VERSION_5) {
        fprintf(stderr, "mapper stable-C v5 entry point missing\n");
        return NULL;
    }
    AIMapper *implementation = NULL;
    AIMapper_Error status = load_mapper(&implementation);
    if (status != AIMAPPER_ERROR_NONE || !implementation ||
        implementation->version < AIMAPPER_VERSION_5) {
        fprintf(stderr, "mapper initialization failed status=%d\n", status);
        return NULL;
    }
    mapper = implementation;
    printf("mapper path=%s hal_version=%" PRIu32 " abi_version=%u\n", path, *hal_version,
           (unsigned)implementation->version);
    return mapper;
}

const native_handle_t *mmga_mapper_get_native_handle(const AHardwareBuffer *buffer)
{
    return get_native_handle(buffer);
}

bool mmga_mapper_inspect_with_metadata(const char *tag, const AHardwareBuffer *buffer,
                                       mmga_mapper_metadata_reader read, void *context,
                                       bool inspect_crop)
{
    // Numeric IDs from the pinned StandardMetadataType.aidl.
    const struct { const char *name; int64_t id; } fields[] = {
        {"fourcc", 7},
        {"modifier", 8},
        {"allocation_size", 10},
        {"plane_layouts", 15},
    };
    const native_handle_t *raw = mmga_mapper_get_native_handle(buffer);
    if (!raw) {
        fprintf(stderr, "%s mapper missing native handle\n", tag);
        return false;
    }
    buffer_handle_t imported = NULL;
    AIMapper_Error status = mapper->v5.importBuffer(raw, &imported);
    if (status != AIMAPPER_ERROR_NONE || !imported) {
        fprintf(stderr, "%s mapper import status=%d\n", tag, status);
        return false;
    }
    bool valid = true;
    for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); i++) {
        uint8_t bytes[4096];
        int32_t size = mapper->v5.getStandardMetadata(imported, fields[i].id,
                                                       bytes, sizeof(bytes));
        printf("%s mapper key=%s size=%" PRId32, tag, fields[i].name, size);
        if (size > 0 && (size_t)size <= sizeof(bytes)) {
            printf(" hex=");
            for (int32_t j = 0; j < size; j++)
                printf("%02x", (unsigned)bytes[j]);
            if (read && !read(context, fields[i].id, bytes, (size_t)size))
                valid = false;
        } else {
            valid = false;
        }
        putchar('\n');
    }
    if (inspect_crop) {
        uint8_t bytes[4096];
        int32_t size = mapper->v5.getStandardMetadata(imported, 16, bytes, sizeof(bytes));
        printf("%s gralloc_crop size=%" PRId32, tag, size);
        if (size > 0 && (size_t)size <= sizeof(bytes)) {
            printf(" hex=");
            for (int32_t i = 0; i < size; i++)
                printf("%02x", (unsigned)bytes[i]);
            if (!read(context, 16, bytes, (size_t)size))
                valid = false;
        } else if (size != -AIMAPPER_ERROR_UNSUPPORTED) {
            valid = false;
        }
        putchar('\n');
    }
    status = mapper->v5.freeBuffer(imported);
    if (status != AIMAPPER_ERROR_NONE) {
        fprintf(stderr, "%s mapper free status=%d\n", tag, status);
        return false;
    }
    return valid;
}

bool mmga_mapper_inspect(const char *tag, const AHardwareBuffer *buffer)
{
    return mmga_mapper_inspect_with_metadata(tag, buffer, NULL, NULL, false);
}
