// SPDX-License-Identifier: MIT
#include <errno.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/hwcontext.h>
#include <libavutil/imgutils.h>
#include <libavutil/time.h>

static enum AVPixelFormat select_vaapi(AVCodecContext *decoder,
                                      const enum AVPixelFormat *formats)
{
    (void)decoder;
    for (; *formats != AV_PIX_FMT_NONE; ++formats)
        if (*formats == AV_PIX_FMT_VAAPI)
            return *formats;

    return AV_PIX_FMT_NONE;
}

static int parse_bounded(const char *arg, unsigned long max, unsigned long *value)
{
    char *end = NULL;
    errno = 0;
    *value = strtoul(arg, &end, 10);
    return !errno && end != arg && !*end && *value <= max;
}

static int download_frame(FILE *output, const AVFrame *hw, AVFrame *copy,
                          unsigned index, unsigned pending)
{
    const AVHWFramesContext *pool = (const AVHWFramesContext *)hw->hw_frames_ctx->data;
    if ((pool->sw_format != AV_PIX_FMT_NV12 && pool->sw_format != AV_PIX_FMT_P010LE) ||
        hw->width <= 0 || hw->height <= 0 || (hw->width & 1) || (hw->height & 1))
        return AVERROR_INVALIDDATA;

    printf("t=%" PRId64 " download_begin=%u surface=%" PRIuPTR " retained=%u\n",
           av_gettime_relative(), index, (uintptr_t)hw->data[3], pending);
    copy->format = pool->sw_format;
    int status = av_hwframe_transfer_data(copy, hw, 0);
    printf("t=%" PRId64 " download_end=%u status=%d\n",
           av_gettime_relative(), index, status);
    if (status < 0)
        return status;
    if (copy->format != pool->sw_format)
        return AVERROR_INVALIDDATA;

    for (unsigned plane = 0; plane < 2; ++plane) {
        const int rows = plane ? hw->height / 2 : hw->height;
        const int bytes = av_image_get_linesize(copy->format, hw->width, plane);
        if (bytes <= 0 || !copy->data[plane] || copy->linesize[plane] < bytes)
            return AVERROR_INVALIDDATA;
        for (int row = 0; row < rows; ++row)
            if (fwrite(copy->data[plane] + (size_t)row * copy->linesize[plane],
                       1, bytes, output) != (size_t)bytes)
                return AVERROR(EIO);
    }
    av_frame_unref(copy);
    return 0;
}

static int open_decoder(AVCodecContext **decoder, const AVCodecParameters *parameters,
                        AVBufferRef *device, int thread_count)
{
    /* The preferred AV1 decoder may be libdav1d, which has no VAAPI path. */
    const AVCodec *codec = parameters->codec_id == AV_CODEC_ID_AV1 ?
                           avcodec_find_decoder_by_name("av1") :
                           avcodec_find_decoder(parameters->codec_id);
    if (!codec)
        return AVERROR_DECODER_NOT_FOUND;
    printf("decoder=%s\n", codec->name);
    AVCodecContext *context = *decoder = avcodec_alloc_context3(codec);
    if (!context)
        return AVERROR(ENOMEM);

    int status = avcodec_parameters_to_context(context, parameters);
    if (status < 0)
        return status;
    context->hw_device_ctx = av_buffer_ref(device);
    if (!context->hw_device_ctx)
        return AVERROR(ENOMEM);
    context->get_format = select_vaapi;
    context->thread_count = thread_count;
    status = avcodec_open2(context, codec, NULL);
    if (status == 0)
        printf("thread_count=%d frame_threaded=%d\n", context->thread_count,
               !!(context->active_thread_type & FF_THREAD_FRAME));
    return status;
}

enum { MAX_DEFERRED = 24 };

static int decode_pass(AVFormatContext *input, AVCodecContext *decoder, int stream,
                       FILE *output, unsigned long deferred, unsigned long pause_after,
                       unsigned long pause_ms, AVFrame *retain_tail, int hold_tail)
{
    AVPacket *packet = av_packet_alloc();
    AVFrame *copy = av_frame_alloc();
    AVFrame *queue[MAX_DEFERRED + 1] = {0};
    const unsigned capacity = (unsigned)deferred + 1;
    unsigned received = 0, written = 0, pending = 0;
    int status = AVERROR(ENOMEM);
    if (!packet || !copy)
        goto cleanup;
    for (unsigned slot = 0; slot < capacity; ++slot) {
        queue[slot] = av_frame_alloc();
        if (!queue[slot])
            goto cleanup;
    }

    unsigned packets = 0;
    for (;;) {
        status = av_read_frame(input, packet);
        const int eof = status == AVERROR_EOF;
        if (status < 0 && !eof)
            goto cleanup;
        if (!eof && packet->stream_index != stream) {
            av_packet_unref(packet);
            continue;
        }
        printf("t=%" PRId64 " send=%u demux_eof=%d\n",
               av_gettime_relative(), packets, eof);
        status = avcodec_send_packet(decoder, eof ? NULL : packet);
        av_packet_unref(packet);
        if (status < 0)
            goto cleanup;
        packets += !eof;

        AVFrame *hw = queue[received % capacity];
        while ((status = avcodec_receive_frame(decoder, hw)) == 0) {
            if (hw->format != AV_PIX_FMT_VAAPI || !hw->hw_frames_ctx) {
                status = AVERROR_INVALIDDATA;
                goto cleanup;
            }
            const AVHWFramesContext *pool = (const AVHWFramesContext *)hw->hw_frames_ctx->data;
            ++received;
            ++pending;
            printf("t=%" PRId64 " received=%u surface=%" PRIuPTR " retained=%u initial_pool=%d\n",
                   av_gettime_relative(), received, (uintptr_t)hw->data[3], pending,
                   pool->initial_pool_size);
            if (pending == capacity) {
                AVFrame *oldest = queue[written % capacity];
                status = download_frame(output, oldest, copy, written + 1, pending);
                if (status < 0)
                    goto cleanup;
                av_frame_unref(oldest);
                ++written;
                --pending;
            }
            hw = queue[received % capacity];
        }
        if (eof && status == AVERROR_EOF) {
            printf("t=%" PRId64 " decoder_eof received=%u retained=%u\n",
                   av_gettime_relative(), received, pending);
            break;
        }
        if (eof || status != AVERROR(EAGAIN))
            goto cleanup;
        if (packets == pause_after) {
            printf("t=%" PRId64 " pause_begin packets=%u duration_ms=%lu\n",
                   av_gettime_relative(), packets, pause_ms);
            av_usleep(pause_ms * 1000);
            printf("t=%" PRId64 " pause_end packets=%u\n", av_gettime_relative(), packets);
        }
    }

    status = received && packets > pause_after ? 0 : AVERROR_INVALIDDATA;
    if (status < 0)
        goto cleanup;
    while (pending) {
        AVFrame *oldest = queue[written % capacity];
        if (retain_tail && pending == 1) {
            status = av_frame_ref(retain_tail, oldest);
            if (status < 0)
                goto cleanup;
            printf("retained_old_surface=%" PRIuPTR " hold_tail=%d\n",
                   (uintptr_t)oldest->data[3], hold_tail);
            if (hold_tail)
                break;
        }
        status = download_frame(output, oldest, copy, written + 1, pending);
        if (status < 0)
            goto cleanup;
        av_frame_unref(oldest);
        ++written;
        --pending;
    }

cleanup:
    if (status >= 0 && !hold_tail)
        printf("PASS frames=%u deferred=%lu\n", written, deferred);
    else if (status < 0)
        fprintf(stderr, "decode pass failed after %u/%u frames\n", written, received);
    for (unsigned slot = 0; slot < capacity; ++slot)
        av_frame_free(&queue[slot]);
    av_frame_free(&copy);
    av_packet_free(&packet);
    return status;
}

int main(int argc, char **argv)
{
    if (argc != 4 && argc != 5 && argc != 6) {
        fprintf(stderr, "usage: %s INPUT OUTPUT_YUV DEFERRED_FRAMES (0-%d) "
                        "[PAUSE_AFTER_PACKET PAUSE_MS | --seek-reopen [--hold-tail] | "
                        "--seek-flush [--hold-tail]]\n",
                argv[0], MAX_DEFERRED);
        return 2;
    }
    unsigned long deferred, pause_after = 0, pause_ms = 0;
    unsigned long thread_count = 1;
    const char *threads = getenv("MMGA_EOF_PROBE_THREADS");
    if (threads && !parse_bounded(threads, 16, &thread_count)) {
        fprintf(stderr, "MMGA_EOF_PROBE_THREADS must be 0 (auto) through 16\n");
        return 2;
    }
    if (!parse_bounded(argv[3], MAX_DEFERRED, &deferred)) {
        fprintf(stderr, "invalid number of deferred frames: %s\n", argv[3]);
        return 2;
    }
    const int reopen = argc >= 5 && !strcmp(argv[4], "--seek-reopen");
    const int flush = argc >= 5 && !strcmp(argv[4], "--seek-flush");
    const int hold_tail = (reopen || flush) && argc == 6 && !strcmp(argv[5], "--hold-tail");
    if ((argc == 5 && !(reopen || flush)) ||
        ((reopen || flush) && (!deferred || (argc == 6 && !hold_tail)))) {
        fprintf(stderr, "seek requires --seek-reopen or --seek-flush and at least one deferred frame\n");
        return 2;
    }
    if (argc == 6 && !hold_tail && (!parse_bounded(argv[4], UINT32_MAX - 1, &pause_after) ||
                                  !pause_after || !parse_bounded(argv[5], 10000, &pause_ms) || !pause_ms)) {
        fprintf(stderr, "invalid pause, use a positive packet count and 1-10000 ms\n");
        return 2;
    }
    if (setvbuf(stdout, NULL, _IOLBF, 0) != 0)
        return 1;

    FILE *output = fopen(argv[2], "wbx");
    if (!output) {
        perror(argv[2]);
        return 1;
    }

    AVFormatContext *input = NULL;
    AVCodecContext *decoder = NULL;
    AVBufferRef *device = NULL;
    AVFrame *tail = NULL;
    AVFrame *copy = NULL;
    int status = avformat_open_input(&input, argv[1], NULL, NULL);
    if (status < 0)
        goto cleanup;
    status = avformat_find_stream_info(input, NULL);
    if (status < 0)
        goto cleanup;
    const int stream = av_find_best_stream(input, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (stream < 0) {
        status = stream;
        goto cleanup;
    }
    const AVStream *video = input->streams[stream];
    const char *device_path = getenv("MMGA_TEST_VA_DEVICE");
    if (!device_path || !*device_path)
        device_path = "/dev/mali0";
    status = av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VAAPI, device_path, NULL, 0);
    if (status < 0)
        goto cleanup;
    status = open_decoder(&decoder, video->codecpar, device, (int)thread_count);
    if (status < 0)
        goto cleanup;
    if (reopen || flush) {
        tail = av_frame_alloc();
        copy = av_frame_alloc();
        if (!tail || !copy) {
            status = AVERROR(ENOMEM);
            goto cleanup;
        }
    }
    status = decode_pass(input, decoder, stream, output, deferred, pause_after, pause_ms, tail, hold_tail);
    if (status < 0 || !tail)
        goto cleanup;

    const int64_t start = video->start_time == AV_NOPTS_VALUE ? 0 : video->start_time;
    status = av_seek_frame(input, stream, start, AVSEEK_FLAG_BACKWARD);
    printf("t=%" PRId64 " seek=%s timestamp=%" PRId64 " status=%d\n",
           av_gettime_relative(), reopen ? "reopen" : "flush", start, status);
    if (status < 0)
        goto cleanup;
    if (reopen) {
        avcodec_free_context(&decoder);
        status = open_decoder(&decoder, video->codecpar, device, (int)thread_count);
        if (status < 0)
            goto cleanup;
    } else {
        avcodec_flush_buffers(decoder);
    }
    if (hold_tail) {
        printf("downloading_unsynced_old_surface=%" PRIuPTR "\n", (uintptr_t)tail->data[3]);
        status = download_frame(output, tail, copy, 1, 1);
        if (status < 0)
            goto cleanup;
    }
    status = decode_pass(input, decoder, stream, output, deferred, 0, 0, NULL, 0);
    if (status < 0)
        goto cleanup;
    printf("checking_retained_old_surface=%" PRIuPTR "\n", (uintptr_t)tail->data[3]);
    status = download_frame(output, tail, copy, 1, 1);

cleanup:
    if (fclose(output) != 0 && status >= 0)
        status = AVERROR(errno);
    if (status < 0) {
        char error[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(status, error, sizeof(error));
        fprintf(stderr, "decode probe failed: %s\n", error);
    }
    av_frame_free(&copy);
    av_frame_free(&tail);
    avcodec_free_context(&decoder);
    av_buffer_unref(&device);
    avformat_close_input(&input);
    return status < 0;
}
