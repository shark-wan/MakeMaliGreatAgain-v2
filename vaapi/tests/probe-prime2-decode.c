// SPDX-License-Identifier: MIT
#include <errno.h>
#include <inttypes.h>
#include <linux/dma-buf.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <drm_fourcc.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/hwcontext_vaapi.h>
#include <libavutil/pixfmt.h>
#include <libavutil/time.h>
#include <va/va_drmcommon.h>

static enum AVPixelFormat select_vaapi(AVCodecContext *decoder,
                                      const enum AVPixelFormat *formats)
{
    (void)decoder;
    for (; *formats != AV_PIX_FMT_NONE; ++formats)
        if (*formats == AV_PIX_FMT_VAAPI)
            return *formats;

    return AV_PIX_FMT_NONE;
}

static int dma_sync(int fd, uint64_t flags)
{
    struct dma_buf_sync sync = { .flags = flags };
    int status;
    do {
        status = ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync);
    } while (status < 0 && (errno == EINTR || errno == EAGAIN));
    return status;
}

static int check_nv12(const AVFrame *hw, const AVFrame *reference,
                      VADisplay display, unsigned index, int separate, FILE *dump,
                      bool trace_queue)
{
    if (hw->format != AV_PIX_FMT_VAAPI ||
        (reference && (reference->format != AV_PIX_FMT_NV12 ||
                       reference->width < hw->width || reference->height < hw->height)) ||
        hw->width <= 0 || hw->height <= 0 || (hw->width & 1) || (hw->height & 1) ||
        hw->crop_top || hw->crop_left || hw->crop_bottom || hw->crop_right)
        return AVERROR_INVALIDDATA;

    VADRMPRIMESurfaceDescriptor desc = {0};
    VASurfaceID surface = (uintptr_t)hw->data[3];
    const unsigned layers = separate ? VA_EXPORT_SURFACE_SEPARATE_LAYERS :
                                       VA_EXPORT_SURFACE_COMPOSED_LAYERS;
    const int64_t export_start_us = trace_queue ? av_gettime_relative() : 0;
    VAStatus va_status = vaExportSurfaceHandle(display, surface,
                                               VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2,
                                               VA_EXPORT_SURFACE_READ_ONLY | layers, &desc);
    if (trace_queue) {
        const int64_t export_done_us = av_gettime_relative();
        printf("prime2-export frame=%u surface=%#x layout=%s status=%d"
               " start_us=%" PRId64 " done_us=%" PRId64 "\n",
               index, surface, separate ? "separate" : "composed", va_status,
               export_start_us, export_done_us);
    }
    if (va_status != VA_STATUS_SUCCESS) {
        fprintf(stderr, "frame %u: PRIME2 export failed: %s\n", index, vaErrorStr(va_status));
        return AVERROR_EXTERNAL;
    }

    int status = AVERROR_INVALIDDATA;
    const unsigned width = hw->width;
    const unsigned height = hw->height;
    /* The descriptor describes the coded allocation. The cropped AVFrame
     * exposes the visible rows compared against the software reference. */
    if (desc.fourcc != VA_FOURCC_NV12 || desc.width < width || desc.height < height ||
        desc.num_objects != 1 || desc.num_layers != (separate ? 2u : 1u) ||
        desc.layers[0].num_planes != (separate ? 1u : 2u) ||
        desc.layers[0].drm_format != (separate ? DRM_FORMAT_R8 : DRM_FORMAT_NV12) ||
        (separate && (desc.layers[1].num_planes != 1 || desc.layers[1].drm_format != DRM_FORMAT_GR88)) ||
        desc.objects[0].drm_format_modifier != DRM_FORMAT_MOD_LINEAR)
        goto close_objects;

    const int fd = desc.objects[0].fd;
    const unsigned size = desc.objects[0].size;
    struct stat info;
    if (!size || fstat(fd, &info) < 0 || info.st_size != size)
        goto close_objects;

    unsigned offsets[2];
    unsigned pitches[2];
    for (unsigned plane = 0; plane < 2; ++plane) {
        const unsigned rows = plane ? height / 2 : height;
        const unsigned layer = separate ? plane : 0;
        const unsigned layer_plane = separate ? 0 : plane;
        const unsigned offset = desc.layers[layer].offset[layer_plane];
        const unsigned pitch = desc.layers[layer].pitch[layer_plane];
        offsets[plane] = offset;
        pitches[plane] = pitch;
        if (desc.layers[layer].object_index[layer_plane] != 0 || pitch < width ||
            (uint64_t)offset + (uint64_t)(rows - 1) * pitch + width > size ||
            (reference && reference->linesize[plane] < (int)width))
            goto close_objects;
    }

    if (!reference) {
        status = 0;
        goto close_objects;
    }

    const uint8_t *pixels = mmap(NULL, size, PROT_READ, MAP_SHARED, fd, 0);
    if (pixels == MAP_FAILED)
        goto close_objects;
    if (dma_sync(fd, DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ) == 0) {
        status = 0;
        for (unsigned plane = 0; plane < 2; ++plane) {
            const unsigned rows = plane ? height / 2 : height;
            const unsigned pitch = pitches[plane];
            const uint8_t *export = pixels + offsets[plane];
            for (unsigned row = 0; row < rows; ++row) {
                if (memcmp(export + (size_t)row * pitch,
                           reference->data[plane] + (size_t)row * reference->linesize[plane], width))
                    status = AVERROR_INVALIDDATA;
                if (dump && separate && status == 0 &&
                    fwrite(export + (size_t)row * pitch, 1, width, dump) != width)
                    status = AVERROR(EIO);
            }
        }
        if (dma_sync(fd, DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ) < 0)
            status = AVERROR(errno);
    }
    munmap((void *)pixels, size);

    if (status == 0)
        printf("frame=%u layout=%s bytes=%" PRIu64 " size=%u y=%u/%u uv=%u/%u pixels=match\n",
               index, separate ? "separate" : "composed", (uint64_t)width * height * 3 / 2,
               size, offsets[0], pitches[0], offsets[1], pitches[1]);

close_objects:
    for (unsigned i = 0; i < desc.num_objects && i < 4; ++i)
        close(desc.objects[i].fd);
    return status;
}

static int verify_frame(AVFrame *hw, AVFrame *reference, VADisplay display,
                        unsigned *count, FILE *dump, int64_t received_us)
{
    const bool trace_queue = received_us >= 0;
    const int64_t verify_start_us = trace_queue ? av_gettime_relative() : 0;
    int status = 0;
    if (reference) {
        status = av_hwframe_transfer_data(reference, hw, 0);
        if (status < 0)
            return status;
        if (trace_queue) {
            const int64_t download_done_us = av_gettime_relative();
            printf("prime2-download frame=%u start_us=%" PRId64 " done_us=%" PRId64 "\n",
                   *count + 1, verify_start_us, download_done_us);
        }
    }

    ++*count;
    for (int separate = !reference; separate <= 1; ++separate) {
        status = check_nv12(hw, reference, display, *count, separate, dump, trace_queue);
        if (status < 0)
            return status;
    }
    if (trace_queue) {
        const int64_t verify_done_us = av_gettime_relative();
        printf("prime2-queue frame=%u pts=%" PRId64 " received_us=%" PRId64
               " verify_start_us=%" PRId64 " verify_done_us=%" PRId64 "\n",
               *count, hw->pts, received_us, verify_start_us, verify_done_us);
    }
    if (reference)
        av_frame_unref(reference);
    av_frame_unref(hw);
    return 0;
}

int main(int argc, char **argv)
{
    const bool trace_queue = argc > 1 && strcmp(argv[1], "--queue-depth") == 0;
    const bool export_only = trace_queue && argc > 3 && strcmp(argv[3], "--export-only") == 0;
    const int input_arg = (trace_queue ? 3 : 1) + export_only;
    const int max_inputs = export_only ? 1 : 2;
    if (argc - input_arg < 1 || argc - input_arg > max_inputs ||
        (trace_queue && strcmp(argv[2], "1") != 0 && strcmp(argv[2], "2") != 0)) {
        fprintf(stderr, "usage: %s [--queue-depth 1|2 [--export-only]] AVC_FILE [EXPORTED_NV12]\n", argv[0]);
        return 2;
    }
    if (trace_queue && !av_gettime_relative_is_monotonic()) {
        fprintf(stderr, "queue timing requires a monotonic clock\n");
        return 1;
    }

    const bool defer_verify = trace_queue && strcmp(argv[2], "2") == 0;
    const char *input_path = argv[input_arg];
    const char *dump_path = argc - input_arg == 2 ? argv[input_arg + 1] : NULL;
    FILE *dump = dump_path ? fopen(dump_path, "wbx") : NULL;
    if (dump_path && !dump) {
        perror(dump_path);
        return 1;
    }

    AVFormatContext *input = NULL;
    AVCodecContext *decoder = NULL;
    AVBufferRef *device = NULL;
    AVPacket *packet = av_packet_alloc();
    AVFrame *hw = av_frame_alloc();
    AVFrame *reference = export_only ? NULL : av_frame_alloc();
    AVFrame *queued = defer_verify ? av_frame_alloc() : NULL;
    int64_t queued_received_us = -1;
    int64_t loop_start_us = 0;
    int status = AVERROR(ENOMEM);
    unsigned count = 0;
    if (!packet || !hw || (!export_only && !reference) || (defer_verify && !queued))
        goto cleanup;

    status = avformat_open_input(&input, input_path, NULL, NULL);
    if (status < 0)
        goto cleanup;
    status = avformat_find_stream_info(input, NULL);
    if (status < 0)
        goto cleanup;
    const AVCodec *codec;
    const int stream = av_find_best_stream(input, AVMEDIA_TYPE_VIDEO, -1, -1, &codec, 0);
    status = stream;
    if (stream < 0)
        goto cleanup;

    status = av_hwdevice_ctx_create(&device, AV_HWDEVICE_TYPE_VAAPI, "/dev/mali0", NULL, 0);
    if (status < 0)
        goto cleanup;
    const AVHWDeviceContext *context = (const AVHWDeviceContext *)device->data;
    const AVVAAPIDeviceContext *va = context->hwctx;

    decoder = avcodec_alloc_context3(codec);
    if (!decoder) {
        status = AVERROR(ENOMEM);
        goto cleanup;
    }
    status = avcodec_parameters_to_context(decoder, input->streams[stream]->codecpar);
    if (status < 0)
        goto cleanup;
    decoder->hw_device_ctx = av_buffer_ref(device);
    if (!decoder->hw_device_ctx) {
        status = AVERROR(ENOMEM);
        goto cleanup;
    }
    decoder->get_format = select_vaapi;
    decoder->thread_count = 1;
    decoder->pkt_timebase = input->streams[stream]->time_base;
    status = avcodec_open2(decoder, codec, NULL);
    if (status < 0)
        goto cleanup;

    if (trace_queue)
        loop_start_us = av_gettime_relative();
    for (;;) {
        status = av_read_frame(input, packet);
        const int eof = status == AVERROR_EOF;
        if (status < 0 && !eof)
            goto cleanup;
        if (!eof && packet->stream_index != stream) {
            av_packet_unref(packet);
            continue;
        }
        status = avcodec_send_packet(decoder, eof ? NULL : packet);
        av_packet_unref(packet);
        if (status < 0)
            goto cleanup;
        while ((status = avcodec_receive_frame(decoder, hw)) == 0) {
            const int64_t received_us = trace_queue ? av_gettime_relative() : -1;
            if (queued) {
                /* Keep the previous surface alive until the next receive
                 * has given the decoder a chance to submit another AU. */
                if (queued->buf[0]) {
                    status = verify_frame(queued, reference, va->display, &count,
                                          dump, queued_received_us);
                    if (status < 0)
                        goto cleanup;
                }
                av_frame_move_ref(queued, hw);
                queued_received_us = received_us;
            } else {
                status = verify_frame(hw, reference, va->display, &count, dump, received_us);
                if (status < 0)
                    goto cleanup;
            }
        }
        if (eof && status == AVERROR_EOF) {
            status = count ? 0 : AVERROR_INVALIDDATA;
            if (queued && queued->buf[0])
                status = verify_frame(queued, reference, va->display, &count,
                                      dump, queued_received_us);
            break;
        }
        if (status != AVERROR(EAGAIN) || eof)
            goto cleanup;
    }

cleanup:
    if (dump && fclose(dump) != 0 && status >= 0)
        status = AVERROR(errno);
    if (status < 0) {
        char error[AV_ERROR_MAX_STRING_SIZE];
        av_strerror(status, error, sizeof(error));
        fprintf(stderr, "PRIME2 verification failed after %u frames: %s\n", count, error);
    } else {
        if (trace_queue) {
            const int64_t loop_done_us = av_gettime_relative();
            printf("prime2-run frames=%u start_us=%" PRId64 " done_us=%" PRId64 "\n",
                   count, loop_start_us, loop_done_us);
        }
        printf("PRIME2 PASS frames=%u\n", count);
    }
    av_frame_free(&reference);
    av_frame_free(&hw);
    av_frame_free(&queued);
    av_packet_free(&packet);
    avcodec_free_context(&decoder);
    av_buffer_unref(&device);
    avformat_close_input(&input);
    return status < 0;
}
