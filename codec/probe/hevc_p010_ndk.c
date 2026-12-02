/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _POSIX_C_SOURCE 200809L

#include <android/api-level.h>
#include <fcntl.h>
#include <inttypes.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaExtractor.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "hevc_p010_layout.h"

static const char decoder[] = "c2.mtk.hevc.decoder";
static const char mime[] = "video/hevc";

enum { MAIN10_PROFILE = 2, YUV_P010 = 54, FRAMES = 30, DEQUEUE_US = 5000 };

static int fail(const char *operation, int status)
{
    fprintf(stderr, "%s failed (%d)\n", operation, status);
    return 1;
}

static bool pack_output(AMediaCodec *codec, size_t index, AMediaCodecBufferInfo info,
                        int api, int width, int height, FILE *out)
{
    size_t reported_size = 0;
    const uint8_t *buffer = AMediaCodec_getOutputBuffer(codec, index, &reported_size);
    AMediaFormat *format = AMediaCodec_getBufferFormat(codec, index);
    int32_t color = -1, pitch = -1, slice = -1;
    int32_t left = -1, top = -1, right = -1, bottom = -1;
    bool have_layout = format &&
        AMediaFormat_getInt32(format, AMEDIAFORMAT_KEY_COLOR_FORMAT, &color) &&
        AMediaFormat_getInt32(format, AMEDIAFORMAT_KEY_STRIDE, &pitch) &&
        AMediaFormat_getInt32(format, AMEDIAFORMAT_KEY_SLICE_HEIGHT, &slice) &&
        AMediaFormat_getRect(format, AMEDIAFORMAT_KEY_DISPLAY_CROP, &left, &top, &right, &bottom);
    if (format)
        AMediaFormat_delete(format);

    printf("buffer pts_us=%" PRId64 " info_offset=%d info_size=%d out_size=%zu"
           " format=%d pitch=%d slice=%d crop=%d,%d-%d,%d\n",
           info.presentationTimeUs, info.offset, info.size, reported_size,
           color, pitch, slice, left, top, right, bottom);
    struct p010_layout layout;
    if (!have_layout || !buffer || color != YUV_P010 ||
        (int64_t)right - left + 1 != width ||
        (int64_t)bottom - top + 1 != height ||
        (api >= 36 && (reported_size < (size_t)info.size || info.offset != 0)) ||
        !p010_buffer_layout((size_t)info.size, width, height, pitch, slice, left, top, &layout))
        return false;

    printf("planes y_offset=%zu uv_offset=%zu row_bytes=%zu\n",
           layout.y_offset, layout.uv_offset, layout.row_bytes);
    for (size_t row = 0; row < (size_t)height; ++row)
        if (fwrite(buffer + layout.y_offset + row * layout.pitch, 1, layout.row_bytes, out) != layout.row_bytes)
            return false;
    for (size_t row = 0; row < (size_t)height / 2; ++row)
        if (fwrite(buffer + layout.uv_offset + row * layout.pitch, 1, layout.row_bytes, out) != layout.row_bytes)
            return false;
    return true;
}

static int decode(AMediaExtractor *source, AMediaCodec *codec, int api,
                  int width, int height, FILE *out)
{
    struct timespec start, now;
    if (clock_gettime(CLOCK_MONOTONIC, &start))
        return fail("clock_gettime", -1);

    bool input_eos = false;
    int submitted = 0, decoded = 0;
    while (clock_gettime(CLOCK_MONOTONIC, &now) == 0 && now.tv_sec - start.tv_sec < 15) {
        if (!input_eos) {
            ssize_t index = AMediaCodec_dequeueInputBuffer(codec, DEQUEUE_US);
            if (index >= 0) {
                size_t capacity = 0;
                uint8_t *buffer = AMediaCodec_getInputBuffer(codec, (size_t)index, &capacity);
                int64_t pts = AMediaExtractor_getSampleTime(source);
                ssize_t size = AMediaExtractor_getSampleSize(source);
                if (size < 0) {
                    int status = AMediaCodec_queueInputBuffer(codec, (size_t)index, 0, 0, 0,
                                                              AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM);
                    if (status != AMEDIA_OK)
                        return fail("queue input EOS", status);
                    input_eos = true;
                } else {
                    if (!buffer || size == 0 || (size_t)size > capacity || pts < 0 ||
                        submitted == FRAMES ||
                        AMediaExtractor_readSampleData(source, buffer, capacity) != size)
                        return fail("extract input sample", -1);
                    int status = AMediaCodec_queueInputBuffer(codec, (size_t)index, 0,
                                                              (size_t)size, (uint64_t)pts, 0);
                    if (status != AMEDIA_OK)
                        return fail("queue input sample", status);
                    printf("sample=input index=%d pts_us=%" PRId64 " bytes=%zd\n", ++submitted, pts, size);
                    AMediaExtractor_advance(source);
                }
            } else if (index != AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
                return fail("dequeue input buffer", (int)index);
            }
        }

        AMediaCodecBufferInfo info = {0};
        ssize_t index = AMediaCodec_dequeueOutputBuffer(codec, &info, DEQUEUE_US);
        if (index == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
            AMediaFormat *format = AMediaCodec_getOutputFormat(codec);
            if (format) {
                printf("output_format=%s\n", AMediaFormat_toString(format));
                AMediaFormat_delete(format);
            }
        } else if (index >= 0) {
            bool frame = info.size > 0 && !(info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG);
            bool packed = !frame ||
                (decoded < FRAMES && pack_output(codec, (size_t)index, info, api, width, height, out));
            int status = AMediaCodec_releaseOutputBuffer(codec, (size_t)index, false);
            if (status != AMEDIA_OK || !packed)
                return fail("read and release P010 output", status);
            if (frame)
                printf("sample=output index=%d pts_us=%" PRId64 " layout=p010 bytes=%d flags=%u\n",
                       ++decoded, info.presentationTimeUs, info.size, info.flags);
            if (info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM)
                return input_eos && submitted == FRAMES && decoded == FRAMES ? 0 : fail("unexpected EOS", decoded);
        } else if (index != AMEDIACODEC_INFO_TRY_AGAIN_LATER && index != AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) {
            return fail("dequeue output buffer", (int)index);
        }
    }
    return fail("decode deadline", decoded);
}

int main(int argc, char **argv)
{
    if (argc != 3) {
        fprintf(stderr, "usage: %s HEVC_MP4 NEW_OUTPUT.p010le\n", argv[0]);
        return 2;
    }
    setvbuf(stdout, NULL, _IOLBF, 0);
    int api = android_get_device_api_level();
    printf("request=p010 mime=%s component=%s profile=%d api=%d\n", mime, decoder, MAIN10_PROFILE, api);
    AMediaExtractor *source = AMediaExtractor_new();
    if (!source)
        return fail("create extractor", -1);

    AMediaFormat *format = NULL;
    AMediaCodec *codec = NULL;
    FILE *out = NULL;
    int result = 1;
    int fd = open(argv[1], O_RDONLY | O_CLOEXEC);
    struct stat fixture;
    int status = fd >= 0 && fstat(fd, &fixture) == 0 && S_ISREG(fixture.st_mode) && fixture.st_size > 0
        ? AMediaExtractor_setDataSourceFd(source, fd, 0, fixture.st_size) : -1;
    if (status != AMEDIA_OK) {
        fail("open fixture", status);
        goto done;
    }
    format = AMediaExtractor_getTrackCount(source) == 1 ? AMediaExtractor_getTrackFormat(source, 0) : NULL;
    const char *actual_mime = NULL;
    int32_t profile = 0, width = 0, height = 0;
    if (!format || !AMediaFormat_getString(format, AMEDIAFORMAT_KEY_MIME, &actual_mime) ||
        strcmp(actual_mime, mime) ||
        !AMediaFormat_getInt32(format, AMEDIAFORMAT_KEY_PROFILE, &profile) || profile != MAIN10_PROFILE ||
        !AMediaFormat_getInt32(format, AMEDIAFORMAT_KEY_WIDTH, &width) ||
        !AMediaFormat_getInt32(format, AMEDIAFORMAT_KEY_HEIGHT, &height) ||
        !((width == 128 && height == 128) || (width == 194 && height == 130)) ||
        AMediaExtractor_selectTrack(source, 0) != AMEDIA_OK) {
        fail("select HEVC Main 10 fixture track", -1);
        goto done;
    }
    printf("fixture width=%d height=%d\n", width, height);
    codec = AMediaCodec_createCodecByName(decoder);
    char *name = NULL;
    if (!codec || AMediaCodec_getName(codec, &name) != AMEDIA_OK || !name) {
        fail("select decoder by name", -1);
        goto done;
    }
    bool selected = !strcmp(name, decoder);
    printf("selected_decoder=%s backend=ndk\n", name);
    AMediaCodec_releaseName(codec, name);
    if (!selected)
        goto done;
    AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_PROFILE, MAIN10_PROFILE);
    AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_COLOR_FORMAT, YUV_P010);
    status = AMediaCodec_configure(codec, format, NULL, NULL, 0);
    if (status == AMEDIA_OK)
        status = AMediaCodec_start(codec);
    if (status != AMEDIA_OK) {
        fail("configure and start P010 decoder", status);
        goto done;
    }
    out = fopen(argv[2], "wbx");
    if (!out) {
        perror("open new output");
        goto done;
    }
    result = decode(source, codec, api, width, height, out);

done:
    if (out && fclose(out) && !result)
        result = fail("close output", -1);
    if (codec)
        AMediaCodec_delete(codec);
    if (format)
        AMediaFormat_delete(format);
    AMediaExtractor_delete(source);
    if (fd >= 0)
        close(fd);
    if (!result)
        printf("P010_PROBE_RESULT=complete frames=%d eos=1\n", FRAMES);
    return result;
}
