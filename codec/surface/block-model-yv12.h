/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MMGA_BLOCK_MODEL_YV12_H
#define MMGA_BLOCK_MODEL_YV12_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct yv12_plane {
    uint64_t offset;
    uint64_t pitch;
    uint64_t width;
    uint64_t height;
};

struct yv12_rect {
    int32_t left, top, right, bottom;
};

struct yv12_layout {
    uint32_t width;
    uint32_t height;
    uint64_t object_size;
    uint64_t allocation_size;
    struct yv12_plane planes[3];
    /* Optional gralloc CROP metadata, in samples with exclusive right/bottom. */
    bool has_crop;
    struct yv12_rect crop[3];
};

#define MMGA_YV12_MAGIC UINT32_C(0x32315659)
#define MMGA_YV12_FULL_CROP_MAGIC UINT32_C(0x33315659)
#define MMGA_YV12_FIXTURE_CROP_MAGIC UINT32_C(0x34315659)

enum {
    MMGA_YV12_FIXTURE_WIDTH = 128,
    MMGA_YV12_FIXTURE_HEIGHT = 128,
    MMGA_YV12_FIXTURE_RIGHT_CROP_WIDTH = 126,
};

enum {
    MMGA_YV12_RETAINED_FRAMES = 3,
    MMGA_YV12_CHECK_EOS = 'e',
    MMGA_YV12_CHECK_CODEC_RELEASE = 'r',
};

/* One DMA-BUF with separate Y, V, U views. The endpoint accepts linear layouts. */
struct mmga_yv12_frame {
    uint64_t object_size;
    uint64_t object_device;
    uint64_t object_inode;
    uint64_t hardware_buffer_id;
    uint32_t magic;
    uint32_t sequence;
    uint32_t width;
    uint32_t height;
    uint32_t offsets[3];
    uint32_t pitches[3];
};

_Static_assert(sizeof(struct mmga_yv12_frame) == 72, "YV12 handoff ABI");

bool yv12_read_metadata(void *context, int64_t id, const uint8_t *data, size_t size);
bool yv12_valid_ranges(const struct yv12_layout *layout);
bool yv12_crop_view(const struct yv12_layout *physical, const struct yv12_rect *visible,
                   struct yv12_layout *view);
bool yv12_same_object(const struct mmga_yv12_frame *frame, int fd);
bool yv12_valid_frame(const struct mmga_yv12_frame *frame, int fd);
bool yv12_compare_pixels(const char *tag, int fd, const struct yv12_layout *layout,
                         const uint8_t *reference, size_t reference_size, int frame, int frames);

#endif
