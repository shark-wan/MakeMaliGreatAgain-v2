/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MMGA_MAPPER_METADATA_H
#define MMGA_MAPPER_METADATA_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <android/hardware_buffer.h>

/* The AOSP header defines fixed-width enums but uses the C++ tag spelling. */
enum AIMapper_Version : uint32_t;
enum AIMapper_Error : int32_t;
typedef enum AIMapper_Version AIMapper_Version;
typedef enum AIMapper_Error AIMapper_Error;
#include <android/hardware/graphics/mapper/IMapper.h>

const AIMapper *mmga_mapper_init(void);
const native_handle_t *mmga_mapper_get_native_handle(const AHardwareBuffer *buffer);
typedef bool (*mmga_mapper_metadata_reader)(void *context, int64_t id,
                                            const uint8_t *data, size_t size);
bool mmga_mapper_inspect_with_metadata(const char *tag, const AHardwareBuffer *buffer,
                                       mmga_mapper_metadata_reader read, void *context,
                                       bool inspect_crop);
bool mmga_mapper_inspect(const char *tag, const AHardwareBuffer *buffer);

#endif
