/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Minimal Android NDK MediaCodec AVC probe for OPD2407 (MT6897).
 * Forces a component name, submits one SPS+PPS CSD and 4-8 VCL units,
 * then reports output timestamps and color/layout metadata.
 */
#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <media/NdkMediaCodec.h>
#include <media/NdkMediaFormat.h>

#include "avc_input.h"

#define IDLE_OUTPUT_LIMIT 40

static void print_output_format(AMediaCodec *codec)
{
    AMediaFormat *fmt = AMediaCodec_getOutputFormat(codec);
    if (!fmt) {
        printf("output_format unavailable\n");
        return;
    }

    int32_t width = -1, height = -1, stride = -1, slice = -1;
    int32_t color = -1;
    int l = -1, t = -1, r = -1, b = -1;
    AMediaFormat_getInt32(fmt, "width", &width);
    AMediaFormat_getInt32(fmt, "height", &height);
    AMediaFormat_getInt32(fmt, "stride", &stride);
    AMediaFormat_getInt32(fmt, "slice-height", &slice);
    bool have_color = AMediaFormat_getInt32(fmt, "color-format", &color);
    AMediaFormat_getRect(fmt, "crop", &l, &t, &r, &b);

    printf("output_format width=%d height=%d stride=%d slice_height=%d "
           "color_format=%s0x%x crop=%d,%d-%d,%d\n",
           width, height, stride, slice, have_color ? "" : "missing:",
           (unsigned)(uint32_t)color, l, t, r, b);
    AMediaFormat_delete(fmt);
}

int main(int argc, char **argv)
{
    if (argc < 2 || argc > 3) {
        fprintf(stderr, "usage: %s FILE.h264 [component-name]\n", argv[0]);
        return 64;
    }
    const char *path = argv[1];
    const char *component = argc == 3 ? argv[2] : "c2.mtk.avc.decoder";

    size_t file_len = 0;
    uint8_t *file = read_file(path, &file_len);
    if (!file)
        return 65;

    struct nalu units[MAX_UNITS];
    int nalu_count = split_annexb(file, file_len, units);
    if (!nalu_count) {
        fprintf(stderr, "no Annex-B NALUs found\n");
        free(file);
        return 65;
    }

    uint8_t csd[MAX_CSD];
    size_t csd_len = 0;
    int vcl_count = 0;
    bool have_sps = false, have_pps = false;
    for (int i = 0; i < nalu_count; i++) {
        int type = units[i].type;
        if (type == 7 || type == 8) {
            if (csd_len + units[i].len <= sizeof(csd)) {
                memcpy(csd + csd_len, units[i].data, units[i].len);
                csd_len += units[i].len;
            }
            have_sps |= type == 7;
            have_pps |= type == 8;
        } else if (type == 1 || type == 5) {
            vcl_count++;
        }
    }
    if (!have_sps || !have_pps || vcl_count < 4 || vcl_count > 8) {
        fprintf(stderr, "fixture must contain SPS+PPS and 4-8 VCL units "
                        "(found sps=%d pps=%d vcl=%d)\n",
                have_sps, have_pps, vcl_count);
        free(file);
        return 65;
    }

    AMediaCodec *codec = AMediaCodec_createCodecByName(component);
    if (!codec) {
        fprintf(stderr, "RESULT FAIL createCodecByName component=%s\n", component);
        free(file);
        return 2;
    }
    char *actual_name = NULL;
    if (AMediaCodec_getName(codec, &actual_name) == AMEDIA_OK && actual_name)
        printf("selected_component=%s\n", actual_name);
    else
        printf("selected_component=unknown\n");

    AMediaFormat *fmt = AMediaFormat_new();
    if (!fmt) {
        fprintf(stderr, "AMediaFormat_new failed\n");
        return 70;
    }
    AMediaFormat_setString(fmt, "mime", "video/avc");
    AMediaFormat_setInt32(fmt, "width", 96);
    AMediaFormat_setInt32(fmt, "height", 96);
    AMediaFormat_setInt32(fmt, "max-input-size", 1024 * 1024);
    AMediaFormat_setInt32(fmt, "low-latency", 1);

    media_status_t st = AMediaCodec_configure(codec, fmt, NULL, NULL, 0);
    AMediaFormat_delete(fmt);
    if (st != AMEDIA_OK) {
        fprintf(stderr, "RESULT FAIL configure component=%s status=%d\n",
                component, st);
        return 3;
    }
    st = AMediaCodec_start(codec);
    if (st != AMEDIA_OK) {
        fprintf(stderr, "RESULT FAIL start component=%s status=%d\n",
                component, st);
        return 4;
    }

    if (submit_one(codec, csd, csd_len, 0, AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG, 0) < 0)
        return 5;

    int64_t expected_pts[MAX_UNITS] = {0};
    int submitted = 0;
    if (submit_frames(codec, units, nalu_count, expected_pts, &submitted) < 0)
        return 6;

    int frames = 0, matched = 0, empty_outputs = 0, private_or_small = 0;
    int idle = 0;
    for (;;) {
        AMediaCodecBufferInfo info;
        ssize_t oi = AMediaCodec_dequeueOutputBuffer(codec, &info, OUTPUT_TIMEOUT_US);
        if (oi >= 0) {
            idle = 0;
            frames++;
            bool eos = (info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0;
            bool empty = info.size == 0;
            bool found = false;
            for (int i = 0; i < submitted; i++) {
                if (info.presentationTimeUs == expected_pts[i]) {
                    found = true;
                    matched++;
                    break;
                }
            }
            /* MTK may attach a private header to a byte-buffer output. */
            bool small = info.size > 0 && info.size < 96 * 96 * 3 / 2;
            private_or_small += small;
            empty_outputs += info.size == 0;
            printf("frame frames=%d index=%zd pts_us=%" PRId64
                   " pts_match=%s flags=0x%x size=%d offset=%d "
                   "private_or_small=%s eos=%s empty=%s\n",
                   frames, oi, info.presentationTimeUs,
                   found ? "yes" : "no", info.flags, info.size,
                   info.offset, small ? "yes" : "no",
                   eos ? "yes" : "no", empty ? "yes" : "no");
            AMediaCodec_releaseOutputBuffer(codec, (size_t)oi, false);
            if (eos)
                break;
        } else if (oi == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
            print_output_format(codec);
        } else if (oi == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) {
            continue;
        } else if (oi == AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
            if (++idle >= IDLE_OUTPUT_LIMIT)
                break;
        } else {
            fprintf(stderr, "dequeue output error %zd\n", oi);
            break;
        }
    }

    int picture_frames = frames - empty_outputs;
    printf("summary component=%s submitted=%d pictures=%d pts_matched=%d "
           "eos_empty=%d private_or_small=%d\n",
           actual_name ? actual_name : component, submitted, picture_frames,
           matched, empty_outputs, private_or_small);
    printf("RESULT %s component=%s pictures=%d pts=%d/%d\n",
           (picture_frames == submitted && matched == submitted) ? "PASS" : "FAIL",
           actual_name ? actual_name : component, picture_frames, matched,
           submitted);

    if (actual_name)
        AMediaCodec_releaseName(codec, actual_name);
    AMediaCodec_stop(codec);
    AMediaCodec_delete(codec);
    free(file);
    return (picture_frames == submitted && matched == submitted) ? 0 : 7;
}
