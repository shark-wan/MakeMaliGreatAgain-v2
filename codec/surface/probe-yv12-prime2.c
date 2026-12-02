/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _GNU_SOURCE
#include "yv12-prime2.h"

#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <va/va_drm.h>

static void require(bool ok, const char *message)
{
    if (!ok) {
        fprintf(stderr, "%s\n", message);
        exit(EXIT_FAILURE);
    }
}

static unsigned fd_count(void)
{
    DIR *dir = opendir("/proc/self/fd");
    require(dir != NULL, "cannot count FDs");
    unsigned count = 0;
    const struct dirent *entry;
    while ((entry = readdir(dir)))
        if (entry->d_name[0] != '.')
            count++;
    closedir(dir);
    return count;
}

static void read_plane_metadata(const char *path, struct yv12_layout *physical)
{
    FILE *file = fopen(path, "rb");
    require(file != NULL, "cannot open captured gralloc plane metadata");
    uint8_t metadata[4096];
    size_t length = fread(metadata, 1, sizeof(metadata), file);
    require(feof(file) && !ferror(file), "cannot read captured gralloc plane metadata");
    fclose(file);
    require(yv12_read_metadata(physical, 15, metadata, length), "invalid captured plane metadata");
}

static struct mmga_yv12_frame check_crop(const char *path, const struct mmga_yv12_frame *frame)
{
    struct yv12_layout physical = {
        .object_size = frame->object_size, .allocation_size = 24768,
    };
    read_plane_metadata(path, &physical);
    require(physical.width == 128 && physical.height == 128 &&
            physical.planes[1].width == 64 && physical.planes[2].width == 64,
            "gralloc plane metadata lost the physical extent");
    struct yv12_layout view;
    struct yv12_rect right_crop = {.right = 126, .bottom = 128};
    require(yv12_crop_view(&physical, &right_crop, &view) &&
            view.width == 126 && view.height == 128 && view.planes[1].width == 63,
            "right-crop projection did not produce 126x128 Y and 63x64 chroma");
    const struct yv12_rect interior = {.left = 2, .top = 4, .right = 126, .bottom = 124};
    require(yv12_crop_view(&physical, &interior, &view) &&
            view.planes[0].offset == 514 && view.planes[1].offset == 16513 &&
            view.planes[2].offset == 20609, "incorrect luma or chroma origin");
    const struct yv12_rect invalid[] = {
        {.left = 1, .right = 127, .bottom = 128},
        {.top = 1, .right = 126, .bottom = 127},
        {.right = 127, .bottom = 128},
        {.right = 130, .bottom = 128},
        {.right = 126, .bottom = 130},
        {.left = -2, .right = 126, .bottom = 128},
        {.left = 126, .right = 126, .bottom = 128},
    };
    for (unsigned i = 0; i < sizeof(invalid) / sizeof(invalid[0]); i++)
        require(!yv12_crop_view(&physical, &invalid[i], &view), "invalid crop accepted");

    /* Stable-C CROP payload: typed header, rect count and exclusive plane rectangles. */
    const char name[] = "android.hardware.graphics.common.StandardMetadataType";
    const uint64_t name_len = sizeof(name) - 1, id = 16, count = 3;
    int32_t rects[] = {0, 0, 126, 128, 0, 0, 63, 64, 0, 0, 63, 64};
    uint8_t bytes[sizeof(name_len) + sizeof(name) - 1 + sizeof(id) + sizeof(count) + sizeof(rects)];
    size_t pos = 0;
    memcpy(bytes + pos, &name_len, sizeof(name_len));
    pos += sizeof(name_len);
    memcpy(bytes + pos, name, name_len);
    pos += name_len;
    memcpy(bytes + pos, &id, sizeof(id));
    pos += sizeof(id);
    memcpy(bytes + pos, &count, sizeof(count));
    pos += sizeof(count);
    memcpy(bytes + pos, rects, sizeof(rects));
    require(yv12_read_metadata(&physical, 16, bytes, sizeof(bytes)) &&
            yv12_crop_view(&physical, &right_crop, &view), "valid gralloc crop rejected");
    rects[6] = rects[10] = 64;
    memcpy(bytes + pos, rects, sizeof(rects));
    require(yv12_read_metadata(&physical, 16, bytes, sizeof(bytes)) &&
            yv12_crop_view(&physical, &right_crop, &view) && view.planes[1].width == 63 &&
            view.planes[2].width == 63, "MediaTek full chroma rectangles changed visible size");
    rects[10] = 63;
    memcpy(bytes + pos, rects, sizeof(rects));
    require(yv12_read_metadata(&physical, 16, bytes, sizeof(bytes)) &&
            !yv12_crop_view(&physical, &right_crop, &view), "inconsistent chroma crop accepted");
    rects[4] = 1;
    memcpy(bytes + pos, rects, sizeof(rects));
    require(yv12_read_metadata(&physical, 16, bytes, sizeof(bytes)) &&
            !yv12_crop_view(&physical, &right_crop, &view), "mismatched chroma origin accepted");
    require(!yv12_read_metadata(&physical, 16, bytes, sizeof(bytes) - 1), "truncated crop metadata accepted");

    physical.has_crop = false;
    require(yv12_crop_view(&physical, &right_crop, &view), "unpadded view rejected");
    struct mmga_yv12_frame cropped = *frame;
    cropped.magic = MMGA_YV12_FIXTURE_CROP_MAGIC;
    cropped.width = view.width;
    cropped.height = view.height;
    for (unsigned i = 0; i < 3; i++) {
        cropped.offsets[i] = view.planes[i].offset;
        cropped.pitches[i] = view.planes[i].pitch;
    }
    return cropped;
}

static void check_export(const struct mmga_yv12_frame *frame, int export_fd, bool has_padding)
{
    int flags = fcntl(export_fd, F_GETFD);
    require(flags >= 0 && (flags & FD_CLOEXEC), "PRIME2 export is missing close-on-exec");
    unsigned char *map = mmap(NULL, frame->object_size, PROT_READ, MAP_SHARED, export_fd, 0);
    require(map != MAP_FAILED, "exported DMA-BUF cannot be mapped after VA destruction");
    const unsigned char values[] = {27, 183, 91};
    for (unsigned i = 0; i < 3; i++) {
        unsigned subsampling = i ? 2 : 1;
        size_t last = frame->offsets[i] + (frame->height / subsampling - 1) * frame->pitches[i]
                      + frame->width / subsampling - 1;
        bool cropped = frame->magic == MMGA_YV12_FIXTURE_CROP_MAGIC;
        unsigned char expected_last = has_padding && !cropped ? 0xef : values[i];
        require(map[frame->offsets[i]] == values[i] && map[last] == expected_last,
                "wrong Y/V/U contents from exported FD");
        if (cropped)
            require(map[last + 1] == 0xef, "right padding was not excluded from the visible extent");
    }
    require(munmap(map, frame->object_size) == 0, "cannot unmap data");
    close(export_fd);
}

int main(int argc, char **argv)
{
    if (argc != 3 && argc != 4) {
        fprintf(stderr, "usage: %s INHERITED-DMA-BUF-FD DRM-DEVICE [GRALLOC-PLANES.bin]\n", argv[0]);
        return 64;
    }
    char *end;
    long number = strtol(argv[1], &end, 10);
    require(end != argv[1] && !*end && number >= 3 && number <= INT32_MAX, "invalid DMA-BUF FD");
    int input = number;
    struct stat st;
    require(fstat(input, &st) == 0 && st.st_size == 28672, "wrong control DMA-BUF size");
    struct mmga_yv12_frame frame = {
        .magic = MMGA_YV12_FULL_CROP_MAGIC, .sequence = 1, .width = 128, .height = 128,
        .object_size = st.st_size, .object_device = st.st_dev, .object_inode = st.st_ino,
        .offsets = {0, 16384, 20480}, .pitches = {128, 64, 64},
    };
    int drm = open(argv[2], O_RDWR | O_CLOEXEC);
    require(drm >= 0, "cannot open DRM device");
    VADisplay display = vaGetDisplayDRM(drm);
    int major, minor;
    require(display && vaInitialize(display, &major, &minor) == VA_STATUS_SUCCESS,
            "cannot initialize libva");
    const char *vendor = vaQueryVendorString(display);
    require(vendor && strstr(vendor, "softpipe (termux-va bridge)"), "expected Termux:VA softpipe");
    printf("libva=%d.%d vendor=%s\n", major, minor, vendor);

    unsigned baseline = fd_count();
    struct mmga_yv12_frame bad = frame;
    bad.magic = MMGA_YV12_MAGIC;
    require(yv12_prime2_roundtrip(display, &bad, input) == -1, "unverified crop accepted");
    bad = frame;
    bad.offsets[2] = bad.offsets[1];
    require(yv12_prime2_roundtrip(display, &bad, input) == -1, "overlapping offsets accepted");
    bad = frame;
    bad.pitches[1] = 63;
    require(yv12_prime2_roundtrip(display, &bad, input) == -1, "undersized pitch accepted");
    bad = frame;
    bad.object_size--;
    require(yv12_prime2_roundtrip(display, &bad, input) == -1, "false size accepted");
    bad = frame;
    bad.object_inode++;
    require(yv12_prime2_roundtrip(display, &bad, input) == -1, "false identity accepted");
    require(fd_count() == baseline, "failed round trips leaked or consumed an FD");

    bool has_padding = argc == 4;
    if (has_padding) {
        struct mmga_yv12_frame cropped = check_crop(argv[3], &frame);
        int exported = yv12_prime2_roundtrip(display, &cropped, input);
        require(exported >= 0, "could not export the visible 126x128 surface");
        check_export(&cropped, exported, has_padding);
        require(fd_count() == baseline, "crop round trip leaked or consumed an FD");
        puts("YV12_PRIME2_CROP_CONTROL=PASS visible=126x128 chroma=63x64");
    }

    for (unsigned i = 0; i < 20; i++, frame.sequence++) {
        int exported = yv12_prime2_roundtrip(display, &frame, input);
        require(exported >= 0 && exported != input, "VA did not return an owned duplicate");
        check_export(&frame, exported, has_padding);
        require(fd_count() == baseline, "PRIME2 round trip leaked or consumed an FD");
    }

    int final = yv12_prime2_roundtrip(display, &frame, input);
    require(final >= 0 && final != input, "missing final export");
    close(input);
    require(vaTerminate(display) == VA_STATUS_SUCCESS, "failed to terminate libva");
    close(drm);
    check_export(&frame, final, has_padding);
    printf("YV12_PRIME2_CONTROL=PASS exports=%u invalid=5 baseline_fds=%u\n",
           has_padding ? 22 : 21, baseline);
    return 0;
}
