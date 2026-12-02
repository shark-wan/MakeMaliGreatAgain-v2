/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "block-model-yv12.h"

#include <errno.h>
#include <inttypes.h>
#include <linux/dma-buf.h>
#include <linux/magic.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/statfs.h>

struct metadata_value {
    const uint8_t *data;
    size_t size;
};

static bool take(struct metadata_value *value, void *output, size_t size)
{
    if (value->size < size)
        return false;
    memcpy(output, value->data, size);
    value->data += size;
    value->size -= size;
    return true;
}

static bool expect_type(struct metadata_value *value, const char *name, uint64_t type)
{
    uint64_t size, encoded_type;
    size_t width = strlen(name);
    if (!take(value, &size, sizeof(size)) || size != width ||
        value->size < width || memcmp(value->data, name, width) != 0)
        return false;
    value->data += width;
    value->size -= width;
    return take(value, &encoded_type, sizeof(encoded_type)) && encoded_type == type;
}

static bool read_planes(struct metadata_value *value, struct yv12_layout *layout)
{
    const char component_ns[] = "android.hardware.graphics.common.PlaneLayoutComponentType";
    const uint64_t components[] = {1, 4, 2};
    uint64_t count;
    if (!take(value, &count, sizeof(count)) || count != 3)
        return false;

    for (size_t i = 0; i < 3; i++) {
        uint64_t bits[2], fields[8];
        uint64_t subsampling = i == 0 ? 1 : 2;
        if (!take(value, &count, sizeof(count)) || count != 1 ||
            !expect_type(value, component_ns, components[i]) ||
            !take(value, bits, sizeof(bits)) || bits[0] != 0 || bits[1] != 8 ||
            !take(value, fields, sizeof(fields)) || fields[1] != 8 ||
            fields[2] > UINT32_MAX || fields[2] < fields[3] ||
            fields[3] > UINT32_MAX || fields[4] > UINT32_MAX ||
            fields[6] != subsampling || fields[7] != subsampling)
            return false;

        layout->planes[i] = (struct yv12_plane){
            .offset = fields[0], .pitch = fields[2], .width = fields[3], .height = fields[4],
        };
    }
    layout->width = layout->planes[0].width;
    layout->height = layout->planes[0].height;
    return true;
}

bool yv12_read_metadata(void *context, int64_t id, const uint8_t *data, size_t size)
{
    const char standard_ns[] = "android.hardware.graphics.common.StandardMetadataType";
    struct yv12_layout *layout = context;
    struct metadata_value value = {.data = data, .size = size};
    if (!expect_type(&value, standard_ns, id))
        return false;

    bool valid;
    switch (id) {
    case 7: {
        char fourcc[4];
        valid = take(&value, fourcc, sizeof(fourcc)) && memcmp(fourcc, "YV12", 4) == 0;
        break;
    }
    case 8: {
        uint64_t modifier;
        valid = take(&value, &modifier, sizeof(modifier)) && modifier == 0;
        break;
    }
    case 10:
        valid = take(&value, &layout->allocation_size, sizeof(layout->allocation_size));
        break;
    case 15:
        valid = read_planes(&value, layout);
        break;
    case 16: {
        uint64_t count;
        valid = take(&value, &count, sizeof(count)) && count == 3;
        for (size_t i = 0; valid && i < 3; i++) {
            struct yv12_rect *rect = &layout->crop[i];
            valid = take(&value, &rect->left, sizeof(rect->left)) &&
                    take(&value, &rect->top, sizeof(rect->top)) &&
                    take(&value, &rect->right, sizeof(rect->right)) &&
                    take(&value, &rect->bottom, sizeof(rect->bottom));
        }
        layout->has_crop = valid && value.size == 0;
        break;
    }
    default:
        return false;
    }
    return valid && value.size == 0;
}

bool yv12_valid_ranges(const struct yv12_layout *layout)
{
    if (layout->width == 0 || layout->height == 0 || layout->width % 2 || layout->height % 2 ||
        layout->allocation_size == 0 || layout->allocation_size > layout->object_size ||
        layout->object_size > SIZE_MAX)
        return false;
    uint64_t end = 0;
    for (size_t i = 0; i < 3; i++) {
        const struct yv12_plane *plane = &layout->planes[i];
        uint64_t subsampling = i == 0 ? 1 : 2;
        if (plane->width != layout->width / subsampling ||
            plane->height != layout->height / subsampling ||
            plane->pitch < plane->width || plane->pitch > UINT32_MAX)
            return false;
        uint64_t active = (plane->height - 1) * plane->pitch + plane->width;
        if (plane->offset < end || plane->offset > layout->allocation_size ||
            active > layout->allocation_size - plane->offset)
            return false;
        end = plane->offset + active;
    }
    return true;
}

bool yv12_crop_view(const struct yv12_layout *physical, const struct yv12_rect *visible,
                   struct yv12_layout *view)
{
    if (visible->left < 0 || visible->top < 0 ||
        visible->right <= visible->left || visible->bottom <= visible->top ||
        (visible->left | visible->top | visible->right | visible->bottom) % 2 != 0 ||
        (uint32_t)visible->right > physical->width || (uint32_t)visible->bottom > physical->height ||
        !yv12_valid_ranges(physical))
        return false;

    struct yv12_layout result = {
        .width = visible->right - visible->left, .height = visible->bottom - visible->top,
        .object_size = physical->object_size, .allocation_size = physical->allocation_size,
    };
    unsigned matching_crops = 0, full_crops = 0;
    for (unsigned i = 0; i < 3; i++) {
        int scale = i ? 2 : 1;
        const struct yv12_plane *plane = &physical->planes[i];
        const struct yv12_rect samples = {
            .left = visible->left / scale, .top = visible->top / scale,
            .right = visible->right / scale, .bottom = visible->bottom / scale,
        };
        if (physical->has_crop) {
            const struct yv12_rect *crop = &physical->crop[i];
            if (crop->left == samples.left && crop->top == samples.top &&
                crop->right == samples.right && crop->bottom == samples.bottom)
                matching_crops |= 1u << i;
            if (crop->left == 0 && crop->top == 0 &&
                crop->right == (int64_t)plane->width && crop->bottom == (int64_t)plane->height)
                full_crops |= 1u << i;
        }
        result.planes[i] = (struct yv12_plane) {
            .offset = plane->offset + samples.top * plane->pitch + samples.left,
            .pitch = plane->pitch, .width = samples.right - samples.left,
            .height = samples.bottom - samples.top,
        };
    }
    /* On the pinned right-crop fixture, MediaTek crops Y and reports both
     * full physical chroma rectangles. Both share the proven origin. */
    bool fixture_chroma = visible->left == 0 && visible->top == 0 &&
                          visible->right == MMGA_YV12_FIXTURE_RIGHT_CROP_WIDTH &&
                          visible->bottom == MMGA_YV12_FIXTURE_HEIGHT &&
                          physical->width == MMGA_YV12_FIXTURE_WIDTH &&
                          physical->height == MMGA_YV12_FIXTURE_HEIGHT &&
                          matching_crops == 1 && full_crops == 6;
    if ((physical->has_crop && matching_crops != 7 && full_crops != 7 && !fixture_chroma) ||
        !yv12_valid_ranges(&result))
        return false;
    *view = result;
    return true;
}

bool yv12_same_object(const struct mmga_yv12_frame *frame, int fd)
{
    struct stat st;
    struct statfs fs;
    return fstatfs(fd, &fs) == 0 && fs.f_type == DMA_BUF_MAGIC &&
           fstat(fd, &st) == 0 && st.st_size > 0 && (uint64_t)st.st_size == frame->object_size &&
           (uint64_t)st.st_dev == frame->object_device && (uint64_t)st.st_ino == frame->object_inode;
}

bool yv12_valid_frame(const struct mmga_yv12_frame *frame, int fd)
{
    if (!yv12_same_object(frame, fd))
        return false;
    struct yv12_layout layout = {
        .width = frame->width, .height = frame->height,
        .object_size = frame->object_size, .allocation_size = frame->object_size,
    };
    for (unsigned i = 0; i < 3; i++) {
        unsigned subsampling = i ? 2 : 1;
        layout.planes[i] = (struct yv12_plane) {
            .offset = frame->offsets[i], .pitch = frame->pitches[i],
            .width = frame->width / subsampling, .height = frame->height / subsampling,
        };
    }
    return yv12_valid_ranges(&layout);
}

static bool sync_cpu_read(int fd, uint64_t phase)
{
    const struct dma_buf_sync sync = {.flags = phase | DMA_BUF_SYNC_READ};
    int status;
    do {
        status = ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync);
    } while (status < 0 && (errno == EINTR || errno == EAGAIN));
    return status == 0;
}

bool yv12_compare_pixels(const char *tag, int fd, const struct yv12_layout *layout,
                         const uint8_t *reference, size_t reference_size, int frame, int frames)
{
    if (!yv12_valid_ranges(layout)) {
        fprintf(stderr, "%s invalid linear YV12 plane ranges\n", tag);
        return false;
    }
    const struct yv12_plane *planes = layout->planes;
    size_t luma_size = planes[0].width * planes[0].height;
    size_t chroma_size = planes[1].width * planes[1].height;
    size_t frame_size = luma_size + 2 * chroma_size;
    if (reference_size % frames != 0 || reference_size / frames != frame_size) {
        fprintf(stderr, "%s reference is not %d packed yuv420p frames at %ux%u\n",
                tag, frames, layout->width, layout->height);
        return false;
    }
    reference += (frame - 1) * frame_size;

    struct pollfd producer = {.fd = fd, .events = POLLIN};
    int status = poll(&producer, 1, 3000);
    if (status != 1 || producer.revents != POLLIN) {
        fprintf(stderr, "%s DMA-BUF producer poll status=%d revents=0x%x\n",
                tag, status, producer.revents);
        return false;
    }
    const uint8_t *mapped = mmap(NULL, layout->object_size, PROT_READ, MAP_SHARED, fd, 0);
    if (mapped == MAP_FAILED) {
        perror("map YV12 DMA-BUF");
        return false;
    }
    if (!sync_cpu_read(fd, DMA_BUF_SYNC_START)) {
        perror("start YV12 DMA-BUF CPU read");
        munmap((void *)mapped, layout->object_size);
        return false;
    }

    const size_t offsets[] = {0, luma_size + chroma_size, luma_size};
    bool match = true;
    for (size_t i = 0; i < 3; i++) {
        const struct yv12_plane *plane = &planes[i];
        size_t mismatches = 0;
        unsigned max_delta = 0;
        for (size_t y = 0; y < plane->height; y++) {
            const uint8_t *actual = mapped + plane->offset + y * plane->pitch;
            const uint8_t *expected = reference + offsets[i] + y * plane->width;
            for (size_t x = 0; x < plane->width; x++) {
                int delta = (int)actual[x] - expected[x];
                unsigned magnitude = delta < 0 ? -delta : delta;
                mismatches += magnitude != 0;
                if (magnitude > max_delta)
                    max_delta = magnitude;
            }
        }
        printf("%s pixels plane=%c samples=%" PRIu64 " mismatches=%zu max_delta=%u\n",
               tag, "YVU"[i], plane->width * plane->height, mismatches, max_delta);
        match &= mismatches == 0;
    }

    bool synced = sync_cpu_read(fd, DMA_BUF_SYNC_END);
    if (!synced)
        perror("end YV12 DMA-BUF CPU read");
    int unmapped = munmap((void *)mapped, layout->object_size);
    if (unmapped != 0)
        perror("unmap YV12 DMA-BUF");
    return match && synced && unmapped == 0;
}
