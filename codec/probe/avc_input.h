/* SPDX-License-Identifier: GPL-3.0-or-later
 * Shared Annex-B fixture input for the byte-buffer and surface AVC probes.
 */
#ifndef MMGA_AVC_INPUT_H
#define MMGA_AVC_INPUT_H

#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <media/NdkMediaCodec.h>

#define MAX_UNITS 16
#define MAX_CSD (256u * 1024u)
#define INPUT_TIMEOUT_US 100000
#define OUTPUT_TIMEOUT_US 200000

struct nalu {
    uint8_t *data;
    size_t len;
    int type;
};

static int64_t now_us(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
}

static uint8_t *read_file(const char *path, size_t *size_out)
{
    struct stat st;
    if (stat(path, &st) != 0 || st.st_size <= 0) {
        fprintf(stderr, "read_file: stat %s: %s\n", path, strerror(errno));
        return NULL;
    }
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "read_file: open %s: %s\n", path, strerror(errno));
        return NULL;
    }
    size_t size = (size_t)st.st_size;
    uint8_t *data = malloc(size);
    if (!data || fread(data, 1, size, f) != size) {
        fprintf(stderr, "read_file: read %s failed\n", path);
        free(data);
        fclose(f);
        return NULL;
    }
    fclose(f);
    *size_out = size;
    return data;
}

// Match the 00 00 01 suffix of either form of Annex-B start code.
static size_t find_start_code(const uint8_t *p, size_t len, size_t from)
{
    for (size_t i = from + 2; i < len; i++) {
        const uint8_t *one = memchr(p + i, 1, len - i);
        if (!one)
            break;
        i = (size_t)(one - p);
        if (one[-2] == 0 && one[-1] == 0)
            return i - 2;
    }
    return len;
}

// The caller owns the backing buffer. Skip empty units during submission.
static int split_annexb(uint8_t *file, size_t size, struct nalu *units)
{
    size_t pos = find_start_code(file, size, 0);
    int count = 0;
    while (pos < size && count < MAX_UNITS) {
        size_t next = find_start_code(file, size, pos + 3);
        size_t end = next;
        while (end > pos + 3 && file[end - 1] == 0)
            end--;
        units[count++] = (struct nalu){
            .data = file + pos,
            .len = end - pos,
            .type = end > pos + 3 ? file[pos + 3] & 0x1f : -1,
        };
        pos = next;
    }
    return count;
}

static int submit_one(AMediaCodec *codec, const uint8_t *data, size_t len,
                      int64_t pts_us, uint32_t flags, int unit_no)
{
    int64_t deadline = now_us() + 2000000;
    ssize_t idx = AMEDIACODEC_INFO_TRY_AGAIN_LATER;
    while (now_us() < deadline) {
        idx = AMediaCodec_dequeueInputBuffer(codec, INPUT_TIMEOUT_US);
        if (idx >= 0)
            break;
        if (idx != AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
            fprintf(stderr, "unit %d: dequeue input error %zd\n", unit_no, idx);
            return -1;
        }
    }
    if (idx < 0) {
        fprintf(stderr, "unit %d: no input buffer\n", unit_no);
        return -1;
    }

    size_t cap = 0;
    uint8_t *buf = AMediaCodec_getInputBuffer(codec, (size_t)idx, &cap);
    if (!buf || cap < len) {
        fprintf(stderr, "unit %d: input buffer too small (%zu < %zu)\n",
                unit_no, cap, len);
        return -1;
    }
    memcpy(buf, data, len);
    media_status_t st = AMediaCodec_queueInputBuffer(
        codec, (size_t)idx, 0, len, pts_us, flags);
    if (st != AMEDIA_OK) {
        fprintf(stderr, "unit %d: queueInputBuffer failed: %d\n", unit_no, st);
        return -1;
    }
    fprintf(stderr, "submit unit=%d bytes=%zu pts_us=%" PRId64 " flags=0x%x\n",
            unit_no, len, pts_us, flags);
    return 0;
}

static int submit_frames(AMediaCodec *codec, const struct nalu *units, int count,
                         int64_t *expected_pts, int *submitted)
{
    for (int i = 0; i < count; i++) {
        if (units[i].type != 1 && units[i].type != 5)
            continue;
        int n = *submitted;
        expected_pts[n] = 100000 + (int64_t)n * 33333;
        if (submit_one(codec, units[i].data, units[i].len, expected_pts[n], 0, n + 1) < 0)
            return -1;
        (*submitted)++;
    }
    return submit_one(codec, (const uint8_t *)"", 0, 0,
                      AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM, *submitted + 1);
}

#endif
