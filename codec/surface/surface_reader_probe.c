/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Minimal OPD2407 MediaCodec -> AImageReader probe.
 * One invocation tests one reader format.  It uses the same Annex-B input
 * model as codec/probe/mtk_avc_probe.c: one SPS+PPS CSD plus five IDR AUs.
 */
#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <android/hardware_buffer.h>
#include <android/sync.h>
#include <media/NdkImage.h>
#include <media/NdkImageReader.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaFormat.h>

#ifdef MMGA_AHB_GLES
#include "ahb_gles_probe.h"
#endif

#ifdef MMGA_AB24_HANDOFF
#include <limits.h>
#include <linux/magic.h>
#include <sys/statfs.h>
#include "ab24-handoff.h"
static const char *ab24_socket;
static uint64_t ab24_modifier;
static unsigned ab24_frames = 1;
static AHardwareBuffer *ab24_output;
static struct mmga_ab24_frame ab24_layout;
static int ab24_image_fd = -1;
static int ab24_peer = -1;
static bool ab24_gpu_sync;
static bool ab24_cpu_release;
static int ab24_release_fd = -1;
#endif

#ifdef MMGA_MAPPER_METADATA
#include "mapper-metadata.h"
#endif

#define MAX_UNITS 16
#define MAX_CSD (256u * 1024u)
#define INPUT_TIMEOUT_US 100000
#define OUTPUT_TIMEOUT_US 200000
#define ACQUIRE_TIMEOUT_US 2000000

struct nalu {
    uint8_t *data;
    size_t len;
};

enum fence_state {
    FENCE_ABSENT = -1,
    FENCE_ERROR = -2,
    FENCE_SIGNALED = 1,
};

struct result {
    int submitted;
    int outputs;
    int images;
    int pts_matches;
    int acquire_fences;
    int valid_fences;
    int signaled_fences;
    int fence_errors;
    int buffers;
    int nonnull_ids;
    int unique_ids;
    int mapped_yuv;
    int cpu_fallback;
#ifdef MMGA_AHB_GLES
    int gles_frames;
    bool gles_failed;
#endif
#ifdef MMGA_MAPPER_METADATA
    int mapper_metadata_frames;
#endif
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

static size_t find_start_code(const uint8_t *p, size_t len, size_t from)
{
    for (size_t i = from; i + 2 < len; i++)
        if (p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1)
            return i;
    return len;
}

static size_t start_code_len(const uint8_t *p, size_t len)
{
    if (len >= 4 && p[0] == 0 && p[1] == 0 && p[2] == 0 && p[3] == 1)
        return 4;
    if (len >= 3 && p[0] == 0 && p[1] == 0 && p[2] == 1)
        return 3;
    return 0;
}

static int split_annexb(uint8_t *file, size_t file_len, struct nalu *units,
                        int max_units, int *nalu_count)
{
    size_t pos = find_start_code(file, file_len, 0);
    int count = 0;
    while (pos < file_len && count < max_units) {
        size_t next = find_start_code(file, file_len, pos + 3);
        size_t end = next;
        while (end > pos + 3 && file[end - 1] == 0)
            end--;
        units[count].data = file + pos;
        units[count].len = end - pos;
        count++;
        pos = next;
    }
    *nalu_count = count;
    return count > 0 ? 0 : -1;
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

static const char *format_name(int32_t format)
{
    switch (format) {
    case AIMAGE_FORMAT_PRIVATE: return "PRIVATE";
    case AIMAGE_FORMAT_YUV_420_888: return "YUV_420_888";
    default: return "OTHER";
    }
}

static void fd_facts(const char *tag, int fd)
{
    if (fd < 0) {
        printf("%s fd=%d status=absent\n", tag, fd);
        return;
    }
    char path[64], target[256] = {0};
    snprintf(path, sizeof(path), "/proc/self/fd/%d", fd);
    ssize_t n = readlink(path, target, sizeof(target) - 1);
    int fdflags = fcntl(fd, F_GETFD);
    struct stat st;
    int st_ok = fstat(fd, &st);
    printf("%s fd=%d fdflags=0x%x readlink=%s stat=%s mode=0%o size=%" PRId64 "\n",
           tag, fd, fdflags, n >= 0 ? target : "error",
           st_ok == 0 ? "ok" : "error", st_ok == 0 ? (unsigned)st.st_mode : 0,
           st_ok == 0 ? (int64_t)st.st_size : (int64_t)-1);
}

static const char *fence_state_name(enum fence_state state)
{
    switch (state) {
    case FENCE_ABSENT: return "absent";
    case FENCE_ERROR: return "error";
    case FENCE_SIGNALED: return "signaled";
    default: return "invalid";
    }
}

/*
 * A negative fd means no fence is required; it is not a validated sync_file.
 * A nonnegative fd is usable only after sync_file_info() succeeds, its status
 * is checked, and an active status becomes signaled. A timeout, malformed fd,
 * sync_file_info failure, or non-signaled recheck is an error and must block
 * all image and buffer access.
 */
static enum fence_state wait_fence(const char *tag, int fd)
{
    fd_facts(tag, fd);
    if (fd < 0) {
        printf("%s state=%s\n", tag, fence_state_name(FENCE_ABSENT));
        return FENCE_ABSENT;
    }
    if (fcntl(fd, F_GETFD) < 0) {
        printf("%s state=%s fcntl_error=%s\n", tag,
               fence_state_name(FENCE_ERROR), strerror(errno));
        return FENCE_ERROR;
    }

    struct sync_file_info *info = sync_file_info(fd);
    if (!info) {
        printf("%s state=%s sync_info_error=%s\n", tag,
               fence_state_name(FENCE_ERROR), strerror(errno));
        return FENCE_ERROR;
    }
    printf("%s sync_info name=%s status=%d num_fences=%u\n", tag,
           info->name, info->status, info->num_fences);
    int sync_status = info->status;
    sync_file_info_free(info);
    if (sync_status < 0) {
        printf("%s state=%s sync_status=%d\n", tag,
               fence_state_name(FENCE_ERROR), sync_status);
        return FENCE_ERROR;
    }
    if (sync_status > 1) {
        printf("%s state=%s sync_status=%d\n", tag,
               fence_state_name(FENCE_ERROR), sync_status);
        return FENCE_ERROR;
    }
    if (sync_status == 1) {
        printf("%s state=%s\n", tag, fence_state_name(FENCE_SIGNALED));
        return FENCE_SIGNALED;
    }

    struct pollfd pfd = {.fd = fd, .events = POLLIN};
    int rc;
    do {
        rc = poll(&pfd, 1, 2500);
    } while (rc < 0 && errno == EINTR);
    if (rc < 0) {
        printf("%s state=%s poll_error=%s\n", tag,
               fence_state_name(FENCE_ERROR), strerror(errno));
        return FENCE_ERROR;
    }
    if (rc == 0) {
        printf("%s state=%s poll_timeout\n", tag,
               fence_state_name(FENCE_ERROR));
        return FENCE_ERROR;
    }
    if (pfd.revents & (POLLERR | POLLNVAL)) {
        printf("%s state=%s revents=0x%x\n", tag,
               fence_state_name(FENCE_ERROR), pfd.revents);
        return FENCE_ERROR;
    }

    info = sync_file_info(fd);
    if (!info) {
        printf("%s state=%s sync_recheck_error=%s\n", tag,
               fence_state_name(FENCE_ERROR), strerror(errno));
        return FENCE_ERROR;
    }
    printf("%s sync_recheck name=%s status=%d num_fences=%u\n", tag,
           info->name, info->status, info->num_fences);
    sync_status = info->status;
    sync_file_info_free(info);
    if (sync_status != 1) {
        printf("%s state=%s sync_recheck_status=%d\n", tag,
               fence_state_name(FENCE_ERROR), sync_status);
        return FENCE_ERROR;
    }
    printf("%s state=%s poll_rc=%d revents=0x%x\n", tag,
           fence_state_name(FENCE_SIGNALED), rc, pfd.revents);
    return FENCE_SIGNALED;
}


static void inspect_public_handle_fds(const char *tag, const AHardwareBuffer *buffer)
{
    int sv[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_SEQPACKET, 0, sv) != 0) {
        printf("%s handle_socket error=%s\n", tag, strerror(errno));
        return;
    }
    int send_rc = AHardwareBuffer_sendHandleToUnixSocket(buffer, sv[0]);
    printf("%s handle_send rc=%d\n", tag, send_rc);
    if (send_rc != 0) {
        close(sv[0]);
        close(sv[1]);
        return;
    }

    char data[4096 * sizeof(int)];
    char control[CMSG_SPACE(128 * sizeof(int))];
    struct iovec iov = {.iov_base = data, .iov_len = sizeof(data)};
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control;
    msg.msg_controllen = sizeof(control);
    ssize_t recv_len;
    do {
        recv_len = recvmsg(sv[1], &msg, MSG_CMSG_CLOEXEC);
    } while (recv_len < 0 && errno == EINTR);
    if (recv_len < 0) {
        printf("%s handle_recv error=%s\n", tag, strerror(errno));
        close(sv[0]);
        close(sv[1]);
        return;
    }

    int fd_count = 0;
    int unique = 0;
    uint64_t seen_dev_ino[16] = {0};
    for (struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg); cmsg;
         cmsg = CMSG_NXTHDR(&msg, cmsg)) {
        if (cmsg->cmsg_level != SOL_SOCKET || cmsg->cmsg_type != SCM_RIGHTS)
            continue;
        size_t payload = cmsg->cmsg_len - CMSG_LEN(0);
        int *fds = (int *)CMSG_DATA(cmsg);
        int n = (int)(payload / sizeof(int));
        for (int i = 0; i < n && fd_count < 128; i++, fd_count++) {
            int fd = fds[i];
            char path[64], target[256] = {0};
            snprintf(path, sizeof(path), "/proc/self/fd/%d", fd);
            ssize_t rl = readlink(path, target, sizeof(target) - 1);
            struct stat st;
            int stat_ok = fstat(fd, &st);
            bool duplicate = false;
            if (stat_ok == 0) {
                uint64_t key = ((uint64_t)(uint32_t)st.st_dev << 32) ^
                               (uint64_t)(uint32_t)st.st_ino;
                for (int j = 0; j < unique; j++)
                    if (seen_dev_ino[j] == key)
                        duplicate = true;
                if (!duplicate && unique < 16)
                    seen_dev_ino[unique++] = key;
            }
            printf("%s handle_fd=%d readlink=%s stat=%s mode=0%o size=%" PRId64 " "
                   "dev=%" PRIu64 " ino=%" PRIu64 " duplicate=%s\n",
                   tag, fd, rl >= 0 ? target : "error", stat_ok == 0 ? "ok" : "error",
                   stat_ok == 0 ? (unsigned)st.st_mode : 0,
                   stat_ok == 0 ? (int64_t)st.st_size : -1,
                   stat_ok == 0 ? (uint64_t)st.st_dev : 0,
                   stat_ok == 0 ? (uint64_t)st.st_ino : 0,
                   duplicate ? "yes" : "no");
            close(fd);
        }
    }
    printf("%s handle_fds data_bytes=%zd fd_count=%d unique_fds=%d\n",
           tag, recv_len, fd_count, unique);
    close(sv[0]);
    close(sv[1]);
}

#ifdef MMGA_MAPPER_METADATA
static int probe_export_allocations(void)
{
    const uint64_t sampled = AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE;
    const uint64_t render = AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT;
    const struct {
        const char *tag;
        uint32_t format;
        uint64_t usage;
    } cases[] = {
        {"export-rgba-render", AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM, sampled | render},
        {"export-rgba-render-cpu", AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM,
         sampled | render | AHARDWAREBUFFER_USAGE_CPU_READ_RARELY},
        {"export-yuv-sampled", AHARDWAREBUFFER_FORMAT_Y8Cb8Cr8_420, sampled},
        {"export-yuv-render", AHARDWAREBUFFER_FORMAT_Y8Cb8Cr8_420, sampled | render},
    };
    if (!mmga_mapper_init())
        return 1;

    unsigned allocated = 0;
    bool valid = true;
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        const char *tag = cases[i].tag;
        AHardwareBuffer_Desc request = {
            .width = 1920, .height = 1080, .layers = 1,
            .format = cases[i].format, .usage = cases[i].usage,
        };
        bool supported = AHardwareBuffer_isSupported(&request) == 1;
        printf("%s request format=0x%x usage=0x%" PRIx64 " supported=%s\n",
               tag, request.format, request.usage, supported ? "yes" : "no");
        if (!supported)
            continue;
        AHardwareBuffer *buffer = NULL;
        int status = AHardwareBuffer_allocate(&request, &buffer);
        if (status != 0 || !buffer) {
            fprintf(stderr, "%s allocate status=%d\n", tag, status);
            valid = false;
            continue;
        }
        allocated++;
        AHardwareBuffer_Desc actual = {0};
        AHardwareBuffer_describe(buffer, &actual);
        printf("%s actual width=%u height=%u stride=%u format=0x%x usage=0x%" PRIx64 "\n",
               tag, actual.width, actual.height, actual.stride, actual.format, actual.usage);
        inspect_public_handle_fds(tag, buffer);
        if (!mmga_mapper_inspect(tag, buffer))
            valid = false;
        AHardwareBuffer_release(buffer);
    }
    printf("MAPPER_EXPORT_LAYOUTS=%s allocations=%u\n", valid && allocated ? "PASS" : "FAIL",
           allocated);
    return valid && allocated ? 0 : 1;
}
#endif

#ifdef MMGA_AB24_HANDOFF
static uint64_t read_u64(const uint8_t *bytes)
{
    uint64_t value = 0;
    for (unsigned i = 0; i < 8; i++)
        value |= (uint64_t)bytes[i] << (8 * i);
    return value;
}

static bool type_is(const uint8_t *bytes, const char *name, uint64_t type)
{
    size_t length = strlen(name);
    return read_u64(bytes) == length && !memcmp(bytes + 8, name, length) &&
           read_u64(bytes + 8 + length) == type;
}

static bool query_export_layout(const AIMapper *mapper, buffer_handle_t handle,
                                const AHardwareBuffer_Desc *desc,
                                struct mmga_ab24_frame *frame)
{
    static const char ns[] = "android.hardware.graphics.common.StandardMetadataType";
    static const char comp[] = "android.hardware.graphics.common.PlaneLayoutComponentType";
    enum { PREFIX = sizeof(ns) - 1 + 16, COMP = sizeof(comp) - 1 + 32,
           PLANES = PREFIX + 16 + 4 * COMP + 8 * 8 };
    uint8_t bytes[PLANES];
    if (mapper->v5.getStandardMetadata(handle, 7, bytes, sizeof(bytes)) != PREFIX + 4 ||
        !type_is(bytes, ns, 7) || memcmp(bytes + PREFIX, "AB24", 4))
        return false;
    if (mapper->v5.getStandardMetadata(handle, 8, bytes, sizeof(bytes)) != PREFIX + 8 ||
        !type_is(bytes, ns, 8) || read_u64(bytes + PREFIX) != frame->modifier)
        return false;
    if (mapper->v5.getStandardMetadata(handle, 10, bytes, sizeof(bytes)) != PREFIX + 8 ||
        !type_is(bytes, ns, 10) || read_u64(bytes + PREFIX) > frame->size)
        return false;
    uint64_t allocation = read_u64(bytes + PREFIX);
    if (mapper->v5.getStandardMetadata(handle, 15, bytes, sizeof(bytes)) != PLANES ||
        !type_is(bytes, ns, 15) || read_u64(bytes + PREFIX) != 1 ||
        read_u64(bytes + PREFIX + 8) != 4)
        return false;
    const uint64_t channels[] = {1024, 2048, 4096, 1u << 30};
    const uint8_t *plane = bytes + PREFIX + 16;
    for (unsigned i = 0; i < 4; i++, plane += COMP)
        if (!type_is(plane, comp, channels[i]) || read_u64(plane + COMP - 16) != 8 * i ||
            read_u64(plane + COMP - 8) != 8)
            return false;
    uint64_t stride = read_u64(plane + 16);
    uint64_t width = read_u64(plane + 24);
    uint64_t height = read_u64(plane + 32);
    uint64_t extent = read_u64(plane + 40);
    if (read_u64(plane) != 0 || read_u64(plane + 8) != 32 ||
        stride != (uint64_t)desc->stride * 4 || stride > INT_MAX ||
        width < desc->width || width > desc->stride || height < desc->height || height > INT_MAX ||
        extent == 0 || extent > allocation ||
        read_u64(plane + 48) != 1 || read_u64(plane + 56) != 1)
        return false;
    if (frame->modifier == MMGA_AB24_LINEAR) {
        if (stride * (height - 1) + 4 * width > extent)
            return false;
    } else if (desc->stride % 128 || height % 128 ||
               (desc->stride / 16) * (height / 16) * 16 > extent) {
        return false;
    }
    frame->pitch = (uint32_t)stride;
    return true;
}

static bool describe_export_target(AHardwareBuffer *target, struct mmga_ab24_frame *frame,
                                   int *image_fd)
{
    const AIMapper *mapper = mmga_mapper_init();
    if (!mapper)
        return false;
    const native_handle_t *raw = mmga_mapper_get_native_handle(target);
    if (!raw || raw->numFds <= 0 || raw->numFds > 16)
        return false;
    for (int i = 0; i < raw->numFds; i++) {
        struct statfs fs;
        struct stat st;
        if (fstatfs(raw->data[i], &fs) || fs.f_type != DMA_BUF_MAGIC)
            continue;
        if (*image_fd >= 0 || fstat(raw->data[i], &st) || st.st_size <= 0 || st.st_size > INT_MAX)
            return false;
        *image_fd = raw->data[i];
        frame->size = (uint64_t)st.st_size;
    }
    if (*image_fd < 0)
        return false;
    AHardwareBuffer_Desc desc = {0};
    AHardwareBuffer_describe(target, &desc);
    if (desc.format != AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM || desc.width != frame->width ||
        desc.height != frame->height || desc.layers != 1)
        return false;
    buffer_handle_t imported = NULL;
    if (mapper->v5.importBuffer(raw, &imported) != AIMAPPER_ERROR_NONE || !imported)
        return false;
    bool valid = query_export_layout(mapper, imported, &desc, frame);
    return mapper->v5.freeBuffer(imported) == AIMAPPER_ERROR_NONE && valid;
}

static bool open_ab24_output(void)
{
    ab24_layout = (struct mmga_ab24_frame){
        .modifier = ab24_modifier, .magic = MMGA_AB24_MAGIC,
        .width = 1920, .height = 1080,
    };
    AHardwareBuffer_Desc request = {
        .width = ab24_layout.width, .height = ab24_layout.height, .layers = 1,
        .format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM,
        .usage = AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE | AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT,
    };
    if (ab24_modifier == MMGA_AB24_LINEAR)
        request.usage |= AHARDWAREBUFFER_USAGE_CPU_READ_RARELY;
    if (AHardwareBuffer_allocate(&request, &ab24_output) || !ab24_output) {
        fprintf(stderr, "AB24_HANDOFF target allocation failed\n");
        return false;
    }

    if (!describe_export_target(ab24_output, &ab24_layout, &ab24_image_fd)) {
        fprintf(stderr, "AB24_HANDOFF target layout rejected\n");
        return false;
    }
    printf("AB24_HANDOFF target=%ux%u pitch=%u size=%" PRIu64 " modifier=0x%016" PRIx64 "\n",
           ab24_layout.width, ab24_layout.height, ab24_layout.pitch, ab24_layout.size, ab24_layout.modifier);
    ab24_peer = mmga_ab24_connect(ab24_socket);
    if (ab24_peer < 0) {
        perror("AB24_HANDOFF connect");
        return false;
    }
    return true;
}

static void close_ab24_output(void)
{
    if (ab24_release_fd >= 0)
        close(ab24_release_fd);
    if (ab24_peer >= 0)
        close(ab24_peer);
    if (ab24_output)
        AHardwareBuffer_release(ab24_output);
}

static bool handoff_ab24(AHardwareBuffer *source, unsigned frame_number, int *decoder_release)
{
    if (!ab24_output && !open_ab24_output())
        return false;
    struct mmga_ab24_frame frame = ab24_layout;
    frame.frame = frame_number;
    int previous = ab24_release_fd;
    ab24_release_fd = -1;
    int fence_fd = mmga_ahb_gles_render_fenced(source, ab24_output, (int)frame.width,
                                              (int)frame.height, previous);
    if (fence_fd < 0)
        return false;
    bool sent = mmga_ab24_send(ab24_peer, &frame, ab24_image_fd, fence_fd);
    if (sent && ab24_gpu_sync) {
        /* The producer fence also covers the last sampling of the decoder image. */
        *decoder_release = fence_fd;
        int release = mmga_ab24_receive_release(ab24_peer, frame_number);
        if (release < 0) {
            fprintf(stderr, "AB24_HANDOFF missing Linux release fence for frame %u\n", frame_number);
            return false;
        }
        struct sync_file_info *info = sync_file_info(release);
        int status = info ? info->status : -1;
        bool valid = info && info->num_fences > 0 && (status == 0 || status == 1);
        if (info)
            sync_file_info_free(info);
        bool cpu_wait = ab24_cpu_release || frame_number == ab24_frames;
        if (valid && cpu_wait)
            valid = wait_fence("linux_release", release) == FENCE_SIGNALED;
        if (!valid || cpu_wait)
            close(release);
        else
            ab24_release_fd = release;
        if (valid)
            printf("AB24_HANDOFF release frame=%u mode=%s status=%d\n", frame_number,
                   frame_number == ab24_frames ? "teardown" :
                   (cpu_wait ? "cpu" : "gpu-next"), status);
        return valid;
    }
    close(fence_fd);
    if (!sent || !mmga_ab24_wait_ack(ab24_peer)) {
        fprintf(stderr, "AB24_HANDOFF no completed Linux readback for frame %u\n", frame_number);
        mmga_ahb_gles_finish();
        return false;
    }
    return true;
}
#endif

static void inspect_buffer(const char *tag, AImage *image,
                           uint64_t *seen_ids, int *seen_count, struct result *r)
{
    AHardwareBuffer *buffer = NULL;
    media_status_t st = AImage_getHardwareBuffer(image, &buffer);
    if (st != AMEDIA_OK || !buffer) {
        printf("%s hardware_buffer unavailable status=%d\n", tag, st);
        return;
    }
    r->buffers++;
    AHardwareBuffer_Desc d;
    memset(&d, 0, sizeof(d));
    AHardwareBuffer_describe(buffer, &d);
    uint64_t id = 0;
    int id_rc = AHardwareBuffer_getId(buffer, &id);
    printf("%s ahb format=0x%x width=%u height=%u layers=%u stride=%u "
           "usage=0x%" PRIx64 " id_rc=%d id=%" PRIu64 "\n",
           tag, d.format, d.width, d.height, d.layers, d.stride, d.usage,
           id_rc, id);
    if (id_rc == 0 && id != 0) {
        r->nonnull_ids++;
        bool duplicate = false;
        for (int i = 0; i < *seen_count; i++)
            if (seen_ids[i] == id)
                duplicate = true;
        if (!duplicate) {
            seen_ids[*seen_count] = id;
            (*seen_count)++;
            r->unique_ids++;
        }
    }

    inspect_public_handle_fds(tag, buffer);

#ifdef MMGA_MAPPER_METADATA
    if (mmga_mapper_inspect(tag, buffer))
        r->mapper_metadata_frames++;
    else
        fprintf(stderr, "%s mapper metadata incomplete\n", tag);
#endif

    int32_t planes = -1;
    st = AImage_getNumberOfPlanes(image, &planes);
    printf("%s image_planes=%d status=%d\n", tag, planes, st);
    if (d.format == AIMAGE_FORMAT_YUV_420_888 && planes == 3) {
        AHardwareBuffer_Planes hb_planes;
        memset(&hb_planes, 0, sizeof(hb_planes));
        int lock_rc = AHardwareBuffer_lockPlanes(
            buffer, AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN, -1, NULL, &hb_planes);
        printf("%s ahb_lock_planes rc=%d count=%u\n", tag, lock_rc,
               (unsigned)hb_planes.planeCount);
        if (lock_rc == 0 && hb_planes.planeCount == 3) {
            for (uint32_t i = 0; i < hb_planes.planeCount; i++)
                printf("%s ahb_plane=%u data=%s row_stride=%d pixel_stride=%d\n",
                       tag, i, hb_planes.planes[i].data ? "yes" : "no",
                       hb_planes.planes[i].rowStride,
                       hb_planes.planes[i].pixelStride);
            int32_t release_fence = -1;
            int unlock_rc = AHardwareBuffer_unlock(buffer, &release_fence);
            printf("%s ahb_unlock rc=%d fence=%d\n", tag, unlock_rc,
                   release_fence);
            if (release_fence >= 0) {
                enum fence_state release_state =
                    wait_fence("release_fence", release_fence);
                if (release_state == FENCE_ERROR)
                    r->fence_errors++;
                close(release_fence);
            }
            r->cpu_fallback++;
            r->mapped_yuv++;
        }
        for (int i = 0; i < planes; i++) {
            int32_t ps = -1, rs = -1;
            uint8_t *p = NULL;
            int len = 0;
            media_status_t pst = AImage_getPlanePixelStride(image, i, &ps);
            media_status_t rst = AImage_getPlaneRowStride(image, i, &rs);
            media_status_t dst = AImage_getPlaneData(image, i, &p, &len);
            printf("%s image_plane=%d pixel_stride=%d row_stride=%d "
                   "data=%s bytes=%d status=%d/%d/%d\n", tag, i, ps, rs,
                   p ? "yes" : "no", len, pst, rst, dst);
        }
    }
}

static int drain_images(AImageReader *reader, struct result *r,
                        int64_t expected_pts_us, uint64_t *seen_ids,
                        int *seen_count)
{
    int64_t deadline = now_us() + ACQUIRE_TIMEOUT_US;
    int frame_no = r->images + 1;
    while (now_us() < deadline) {
        AImage *image = NULL;
        int acquire_fence = -1;
        media_status_t st = AImageReader_acquireNextImageAsync(
            reader, &image, &acquire_fence);
        if (st == AMEDIA_ERROR_UNKNOWN) {
            usleep(5000);
            continue;
        }
        if (st != AMEDIA_OK || !image) {
            printf("acquire frame=%d status=%d image=%s\n", frame_no, st,
                   image ? "yes" : "no");
            return -1;
        }

        r->images++;
        if (acquire_fence >= 0)
            r->acquire_fences++;
        enum fence_state acquire_state =
            wait_fence("acquire_fence", acquire_fence);
        if (acquire_state == FENCE_SIGNALED) {
            r->valid_fences++;
            r->signaled_fences++;
        } else if (acquire_state == FENCE_ERROR) {
            r->fence_errors++;
        }
        if (acquire_fence >= 0)
            close(acquire_fence);

        /*
         * Do not inspect image or AHardwareBuffer contents until an existing
         * acquire fence has been proven signaled. The empty-fd case is safe by
         * AImageReader_acquireNextImageAsync contract.
         */
        if (acquire_state != FENCE_SIGNALED && acquire_state != FENCE_ABSENT) {
            AImage_deleteAsync(image, -1);
#ifdef MMGA_AHB_GLES
            r->gles_failed = true;
#endif
            return -1;
        }

        int32_t w = -1, h = -1, format = -1;
        int64_t ts_ns = -1;
        AImageCropRect crop = {0};
        media_status_t gw = AImage_getWidth(image, &w);
        media_status_t gh = AImage_getHeight(image, &h);
        media_status_t gf = AImage_getFormat(image, &format);
        media_status_t gt = AImage_getTimestamp(image, &ts_ns);
        media_status_t gc = AImage_getCropRect(image, &crop);
        int64_t pts_us = ts_ns / 1000;
        bool pts_match = expected_pts_us >= 0 && ts_ns >= 0 &&
                         pts_us == expected_pts_us;
        if (pts_match)
            r->pts_matches++;
        printf("image frame=%d width=%d height=%d format=0x%x(%s) "
               "timestamp_ns=%" PRId64 " pts_us=%" PRId64
               " expected_pts_us=%" PRId64 " pts_match=%s "
               "crop=%d,%d-%d,%d status=%d/%d/%d/%d/%d\n",
               frame_no, w, h, format, format_name(format), ts_ns, pts_us,
               expected_pts_us, pts_match ? "yes" : "no", crop.left, crop.top,
               crop.right, crop.bottom, gw, gh, gf, gt, gc);

        char tag[32];
        snprintf(tag, sizeof(tag), "buffer frame=%d", frame_no);
        int decoder_release = -1;
#ifdef MMGA_AHB_GLES
        AHardwareBuffer *buffer = NULL;
        bool check_frame = true;
#ifdef MMGA_AB24_HANDOFF
        bool use_handoff = ab24_socket != NULL;
        check_frame = !use_handoff || (unsigned)frame_no <= ab24_frames;
#endif
        if (check_frame && w == 96 && h == 96 && gc == AMEDIA_OK && crop.left == 0 && crop.top == 0 &&
            crop.right == w && crop.bottom == h &&
            AImage_getHardwareBuffer(image, &buffer) == AMEDIA_OK && buffer && pts_match) {
            bool success;
#ifdef MMGA_AB24_HANDOFF
            if (use_handoff)
                success = handoff_ab24(buffer, (unsigned)frame_no, &decoder_release);
            else
#endif
                success = mmga_ahb_gles_sample(buffer, frame_no);
            if (success)
                r->gles_frames++;
            else
                r->gles_failed = true;
        } else if (check_frame) {
            fprintf(stderr, "AHB_GLES sample failed frame=%d\n", frame_no);
            r->gles_failed = true;
        }
#endif
        inspect_buffer(tag, image, seen_ids, seen_count, r);

        /* In GPU mode AImageReader owns the producer fence after this call. */
        AImage_deleteAsync(image, decoder_release);
#ifdef MMGA_AHB_GLES
        if (r->gles_failed)
            return -1;
#endif
        return 0;
    }
    printf("acquire frame=%d timeout\n", frame_no);
    return -1;
}

int main(int argc, char **argv)
{
#ifdef MMGA_MAPPER_METADATA
    if (argc == 2 && strcmp(argv[1], "--mapper-export-layouts") == 0)
        return probe_export_allocations();
    if (argc == 2 && strcmp(argv[1], "--mapper-control") == 0) {
        AHardwareBuffer_Desc desc = {
            .width = 16, .height = 16, .layers = 1,
            .format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM,
            .usage = AHARDWAREBUFFER_USAGE_CPU_READ_RARELY |
                     AHARDWAREBUFFER_USAGE_CPU_WRITE_RARELY,
        };
        AHardwareBuffer *buffer = NULL;
        if (!mmga_mapper_init() || AHardwareBuffer_allocate(&desc, &buffer) != 0)
            return 1;
        bool valid = mmga_mapper_inspect("control", buffer);
        AHardwareBuffer_release(buffer);
        return valid ? 0 : 1;
    }
#endif
    if (argc != 4) {
        fprintf(stderr, "usage: %s FIXTURE.h264 COMPONENT private|yuv\n", argv[0]);
        return 64;
    }
    const char *fixture = argv[1];
    const char *component = argv[2];
    const char *mode = argv[3];
#ifdef MMGA_AB24_HANDOFF
    ab24_socket = getenv("MMGA_AB24_SOCKET");
    const char *export_modifier = getenv("MMGA_AB24_MODIFIER");
    const char *handoff_frames = getenv("MMGA_AB24_FRAMES");
    const char *gpu_sync = getenv("MMGA_AB24_GPU_SYNC");
    const char *cpu_release = getenv("MMGA_AB24_CPU_RELEASE");
    if (ab24_socket) {
        if (handoff_frames && strcmp(handoff_frames, "1") && strcmp(handoff_frames, "5")) {
            fprintf(stderr, "MMGA_AB24_FRAMES must be 1 or 5\n");
            return 64;
        }
        if (handoff_frames && !strcmp(handoff_frames, "5"))
            ab24_frames = 5;
        if (gpu_sync && strcmp(gpu_sync, "0") && strcmp(gpu_sync, "1")) {
            fprintf(stderr, "MMGA_AB24_GPU_SYNC must be 0 or 1\n");
            return 64;
        }
        ab24_gpu_sync = gpu_sync && !strcmp(gpu_sync, "1");
        if (cpu_release && strcmp(cpu_release, "0") && strcmp(cpu_release, "1")) {
            fprintf(stderr, "MMGA_AB24_CPU_RELEASE must be 0 or 1\n");
            return 64;
        }
        ab24_cpu_release = cpu_release && !strcmp(cpu_release, "1");
        if (!export_modifier || strcmp(export_modifier, "linear") == 0)
            ab24_modifier = MMGA_AB24_LINEAR;
        else if (strcmp(export_modifier, "afbc") == 0)
            ab24_modifier = MMGA_AB24_AFBC;
        else {
            fprintf(stderr, "MMGA_AB24_MODIFIER must be linear or afbc\n");
            return 64;
        }
    }
#endif
#ifdef MMGA_AHB_GLES
    if (strcmp(mode, "private") != 0) {
        fprintf(stderr, "AHB_GLES requires private mode and the gray chart fixture\n");
        return 64;
    }
#endif
#ifdef MMGA_MAPPER_METADATA
    if (!mmga_mapper_init())
        return 1;
#endif
    int32_t image_format;
    uint64_t usage;
    if (strcmp(mode, "private") == 0) {
        image_format = AIMAGE_FORMAT_PRIVATE;
        usage = AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE;
    } else if (strcmp(mode, "yuv") == 0) {
        image_format = AIMAGE_FORMAT_YUV_420_888;
        usage = AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN |
                AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE;
    } else {
        fprintf(stderr, "unknown mode %s\n", mode);
        return 64;
    }

    size_t file_len = 0;
    uint8_t *file = read_file(fixture, &file_len);
    if (!file)
        return 65;
    struct nalu units[MAX_UNITS];
    int nalu_count = 0;
    if (split_annexb(file, file_len, units, MAX_UNITS, &nalu_count) != 0) {
        fprintf(stderr, "no Annex-B NAL units\n");
        free(file);
        return 65;
    }

    uint8_t *csd = NULL;
    size_t csd_len = 0;
    int have_sps = 0, have_pps = 0, vcl_count = 0;
    for (int i = 0; i < nalu_count; i++) {
        size_t sc = start_code_len(units[i].data, units[i].len);
        if (sc == 0 || units[i].len <= sc)
            continue;
        int type = units[i].data[sc] & 0x1f;
        if (type == 7) have_sps = 1;
        if (type == 8) have_pps = 1;
        if (type == 1 || type == 5) vcl_count++;
        if ((type == 7 || type == 8) && csd_len < MAX_CSD) {
            size_t copy = units[i].len;
            if (csd_len + copy > MAX_CSD)
                copy = MAX_CSD - csd_len;
            uint8_t *grown = realloc(csd, csd_len + copy);
            if (!grown) {
                free(csd);
                free(file);
                return 70;
            }
            csd = grown;
            memcpy(csd + csd_len, units[i].data, copy);
            csd_len += copy;
        }
    }
    if (!have_sps || !have_pps || vcl_count < 1 || csd_len == 0) {
        fprintf(stderr, "fixture must contain SPS, PPS and VCL units "
                        "(sps=%d pps=%d vcl=%d)\n", have_sps, have_pps, vcl_count);
        free(csd);
        free(file);
        return 65;
    }

    AImageReader *reader = NULL;
    media_status_t st = AImageReader_newWithUsage(
        96, 96, image_format, usage, 6, &reader);
    printf("reader create format=0x%x(%s) usage=0x%" PRIx64 " status=%d\n",
           image_format, format_name(image_format), usage, st);
    if (st != AMEDIA_OK || !reader) {
        free(csd);
        free(file);
        return 2;
    }
    ANativeWindow *window = NULL;
    st = AImageReader_getWindow(reader, &window);
    if (st != AMEDIA_OK || !window) {
        fprintf(stderr, "AImageReader_getWindow failed status=%d\n", st);
        AImageReader_delete(reader);
        free(csd);
        free(file);
        return 3;
    }

    AMediaCodec *codec = AMediaCodec_createCodecByName(component);
    if (!codec) {
        fprintf(stderr, "createCodecByName failed component=%s\n", component);
        AImageReader_delete(reader);
        free(csd);
        free(file);
        return 4;
    }
    char *actual_name = NULL;
    if (AMediaCodec_getName(codec, &actual_name) == AMEDIA_OK && actual_name)
        printf("selected_component=%s\n", actual_name);
    else
        printf("selected_component=unknown\n");

    AMediaFormat *fmt = AMediaFormat_new();
    AMediaFormat_setString(fmt, "mime", "video/avc");
    AMediaFormat_setInt32(fmt, "width", 96);
    AMediaFormat_setInt32(fmt, "height", 96);
    AMediaFormat_setInt32(fmt, "max-input-size", 1024 * 1024);
    st = AMediaCodec_configure(codec, fmt, window, NULL, 0);
    AMediaFormat_delete(fmt);
    if (st != AMEDIA_OK) {
        fprintf(stderr, "configure failed status=%d\n", st);
        AMediaCodec_delete(codec);
        AImageReader_delete(reader);
        free(csd);
        free(file);
        return 5;
    }
    st = AMediaCodec_start(codec);
    if (st != AMEDIA_OK) {
        fprintf(stderr, "start failed status=%d\n", st);
        AMediaCodec_stop(codec);
        AMediaCodec_delete(codec);
        AImageReader_delete(reader);
        free(csd);
        free(file);
        return 6;
    }

    struct result r = {0};
    uint64_t seen_ids[32] = {0};
    int seen_count = 0;
    int64_t expected_pts[MAX_UNITS] = {0};
    int64_t pending_pts[MAX_UNITS] = {0};
    int pending_head = 0, pending_tail = 0;

    if (submit_one(codec, csd, csd_len, 0, AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG, 0) < 0)
        goto fail;
    for (int i = 0; i < nalu_count; i++) {
        size_t sc = start_code_len(units[i].data, units[i].len);
        if (sc == 0 || units[i].len <= sc)
            continue;
        int type = units[i].data[sc] & 0x1f;
        if (type != 1 && type != 5)
            continue;
        int n = r.submitted;
        expected_pts[n] = 100000 + (int64_t)n * 33333;
        if (submit_one(codec, units[i].data, units[i].len,
                       expected_pts[n], 0, n + 1) < 0)
            goto fail;
        r.submitted++;
    }
    if (submit_one(codec, (const uint8_t *)"", 0, 0,
                   AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM, r.submitted + 1) < 0)
        goto fail;

    int idle = 0;
    int eos = 0;
    while (!eos && idle < 40) {
        AMediaCodecBufferInfo info;
        ssize_t oi = AMediaCodec_dequeueOutputBuffer(codec, &info, OUTPUT_TIMEOUT_US);
        if (oi >= 0) {
            idle = 0;
            r.outputs++;
            bool is_eos = (info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0;
            bool is_config = (info.flags & AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG) != 0;
            printf("output index=%zd pts_us=%" PRId64 " flags=0x%x size=%d "
                   "offset=%d eos=%s config=%s\n", oi, info.presentationTimeUs,
                   info.flags, info.size, info.offset,
                   is_eos ? "yes" : "no", is_config ? "yes" : "no");
            if (!is_eos && !is_config && info.size >= 0) {
                if (pending_tail >= r.submitted) {
                    fprintf(stderr, "decoder produced more frames than submitted\n");
                    goto fail;
                }
#ifdef MMGA_AHB_GLES
                if (info.presentationTimeUs != expected_pts[pending_tail]) {
                    fprintf(stderr, "AHB_GLES decoder PTS mismatch at output %d\n", pending_tail);
                    goto fail;
                }
#endif
                pending_pts[pending_tail++] = info.presentationTimeUs;
            }
            media_status_t rel = AMediaCodec_releaseOutputBuffer(codec, (size_t)oi,
                                                                 true);
            printf("release index=%zd render=yes status=%d\n", oi, rel);
            eos = is_eos;
            while (pending_head < pending_tail) {
                if (drain_images(reader, &r, pending_pts[pending_head],
                                 seen_ids, &seen_count) < 0)
                    break;
                pending_head++;
            }
#ifdef MMGA_AHB_GLES
            if (r.gles_failed)
                goto fail;
#endif
        } else if (oi == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED) {
            printf("output_format_changed\n");
        } else if (oi == AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED) {
            printf("output_buffers_changed\n");
        } else if (oi == AMEDIACODEC_INFO_TRY_AGAIN_LATER) {
            idle++;
        } else {
            printf("dequeue_output error=%zd\n", oi);
            break;
        }
    }
    while (pending_head < pending_tail) {
        if (drain_images(reader, &r, pending_pts[pending_head],
                         seen_ids, &seen_count) < 0)
            break;
        pending_head++;
    }

    printf("summary mode=%s format=0x%x submitted=%d outputs=%d images=%d "
           "pts_matched=%d acquire_fences=%d valid_fences=%d "
           "signaled_fences=%d fence_errors=%d buffers=%d nonnull_ids=%d "
           "unique_ids=%d mapped_yuv=%d cpu_fallback=%d\n",
           mode, image_format, r.submitted, r.outputs, r.images,
           r.pts_matches, r.acquire_fences, r.valid_fences,
           r.signaled_fences, r.fence_errors, r.buffers, r.nonnull_ids,
           r.unique_ids, r.mapped_yuv, r.cpu_fallback);
    bool passed = r.images >= r.submitted && r.pts_matches == r.submitted;
#ifdef MMGA_AHB_GLES
    int wanted_frames = 5;
    const char *gles_marker = "AHB_GLES_RESULT";
#ifdef MMGA_AB24_HANDOFF
    if (ab24_socket) {
        wanted_frames = (int)ab24_frames;
        gles_marker = "AB24_HANDOFF_RESULT";
    }
#endif
    bool gles_passed = !r.gles_failed && r.submitted == 5 && r.gles_frames == wanted_frames;
    printf("%s=%s frames=%d/%d\n", gles_marker, gles_passed ? "PASS" : "FAIL",
           r.gles_frames, wanted_frames);
    passed = passed && gles_passed;
#endif
#ifdef MMGA_MAPPER_METADATA
    bool mapper_passed = r.mapper_metadata_frames > 0 && r.mapper_metadata_frames == r.submitted;
    printf("MAPPER_METADATA_RESULT=%s frames=%d/%d\n", mapper_passed ? "PASS" : "FAIL",
           r.mapper_metadata_frames, r.submitted);
    passed = passed && mapper_passed && r.fence_errors == 0;
#endif
    printf("RESULT %s mode=%s images=%d pts=%d/%d fences=%d/%d ahb_ids=%d/%d\n",
           passed ? "PASS" : "FAIL",
           mode, r.images, r.pts_matches, r.submitted,
           r.signaled_fences, r.acquire_fences, r.nonnull_ids, r.buffers);

    AMediaCodec_stop(codec);
    if (actual_name)
        AMediaCodec_releaseName(codec, actual_name);
    AMediaCodec_delete(codec);
    AImageReader_delete(reader);
#ifdef MMGA_AB24_HANDOFF
    close_ab24_output();
#endif
#ifdef MMGA_AHB_GLES
    mmga_ahb_gles_cleanup();
#endif
    free(csd);
    free(file);
    return passed ? 0 : 7;

fail:
#ifdef MMGA_AHB_GLES
#ifdef MMGA_AB24_HANDOFF
    close_ab24_output();
    if (ab24_socket)
        puts("AB24_HANDOFF_RESULT=FAIL");
    else
#endif
    printf("AHB_GLES_RESULT=FAIL frames=%d/%d\n", r.gles_frames, r.submitted);
    mmga_ahb_gles_cleanup();
#endif
    AMediaCodec_stop(codec);
    if (actual_name)
        AMediaCodec_releaseName(codec, actual_name);
    AMediaCodec_delete(codec);
    AImageReader_delete(reader);
    free(csd);
    free(file);
    return 7;
}
