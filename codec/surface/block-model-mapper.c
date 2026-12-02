/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _POSIX_C_SOURCE 200809L

#include <fcntl.h>
#include <inttypes.h>
#include <linux/dma-buf.h>
#include <linux/magic.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <unistd.h>

#include "ab24-handoff.h"
#include "block-model-yv12.h"
#include "mapper-metadata.h"

struct retained_buffer {
    int fd;
    struct yv12_layout layout;
    dev_t device;
    ino_t inode;
};

static bool handoff_buffer(const char *tag, int peer, int fd, unsigned frame, uint64_t id,
                           const struct stat *identity, const struct yv12_layout *layout,
                           uint32_t magic)
{
    if (!yv12_valid_ranges(layout))
        return false;
    struct mmga_yv12_frame input = {
        .object_size = layout->object_size, .object_device = identity->st_dev,
        .object_inode = identity->st_ino, .hardware_buffer_id = id,
        .magic = magic,
        .sequence = frame, .width = layout->width, .height = layout->height,
    };
    for (size_t i = 0; i < 3; i++) {
        if (layout->planes[i].offset > INT32_MAX || layout->planes[i].pitch > INT32_MAX)
            return false;
        input.offsets[i] = layout->planes[i].offset;
        input.pitches[i] = layout->planes[i].pitch;
    }

    struct dma_buf_export_sync_file acquire = {.flags = DMA_BUF_SYNC_READ, .fd = -1};
    if (ioctl(fd, DMA_BUF_IOCTL_EXPORT_SYNC_FILE, &acquire) != 0 || acquire.fd < 0) {
        perror("export YV12 DMA-BUF acquire fence");
        return false;
    }
    unsigned fence_count = 0;
    int status = mmga_sync_file_status(acquire.fd, &fence_count);
    int fds[] = {fd, acquire.fd};
    bool sent = status >= 0 && mmga_handoff_send_fds(peer, &input, sizeof(input), fds, 2);
    close(acquire.fd);
    if (!sent)
        return false;
    printf("%s acquire_sync_file status=%d fences=%u\n", tag, status, fence_count);
    fflush(stdout);

    int release = mmga_ab24_receive_release(peer, frame);
    if (release < 0)
        return false;
    status = mmga_sync_file_status(release, &fence_count);
    bool signaled = status >= 0 && fence_count > 0 && mmga_sync_file_wait(release, 3000);
    close(release);
    printf("%s release_sync_file status=%d fences=%u signaled=%s\n", tag, status,
           fence_count, signaled ? "true" : "false");
    return signaled;
}

static bool inspect_buffer(AHardwareBuffer *buffer, uint64_t sender_id, int frame, int frames,
                           const uint8_t *reference, size_t reference_size, int peer,
                           bool trace_storage, struct retained_buffer *retained, uint32_t magic)
{
    uint64_t id;
    if (AHardwareBuffer_getId(buffer, &id) != 0 || id != sender_id) {
        fprintf(stderr, "buffer frame=%d bad HardwareBuffer identity\n", frame);
        return false;
    }

    char tag[32];
    snprintf(tag, sizeof(tag), "buffer frame=%d", frame);
    AHardwareBuffer_Desc desc = {0};
    AHardwareBuffer_describe(buffer, &desc);
    printf("%s ahb format=0x%x width=%u height=%u stride=%u layers=%u "
           "usage=0x%" PRIx64 " id=%" PRIu64 " sender_id=%" PRIu64 "\n",
           tag, desc.format, desc.width, desc.height, desc.stride, desc.layers,
           desc.usage, id, sender_id);

    const native_handle_t *handle = mmga_mapper_get_native_handle(buffer);
    if (!handle || handle->numFds <= 0 || handle->numFds > NATIVE_HANDLE_MAX_FDS)
        return false;

    struct yv12_layout layout = {0};
    bool fixture_crop = magic == MMGA_YV12_FIXTURE_CROP_MAGIC;
    unsigned objects = 0;
    int dma_fd = -1;
    struct stat identity;
    for (int i = 0; i < handle->numFds; i++) {
        struct statfs fs;
        struct stat st;
        int fd = handle->data[i];
        if (fstatfs(fd, &fs) != 0 || fs.f_type != DMA_BUF_MAGIC ||
            fstat(fd, &st) != 0 || st.st_size <= 0)
            continue;

        printf("%s dmabuf fd_index=%d size=%" PRIu64 " dev=%" PRIu64 " ino=%" PRIu64 "\n",
               tag, i, (uint64_t)st.st_size, (uint64_t)st.st_dev, (uint64_t)st.st_ino);
        if (trace_storage) {
            char stats[96];
            snprintf(stats, sizeof(stats), "/sys/kernel/dmabuf/buffers/%" PRIu64 "/size",
                     (uint64_t)st.st_ino);
            printf("%s dmabuf_sysfs ino=%" PRIu64 " live=%s\n", tag, (uint64_t)st.st_ino,
                   access(stats, R_OK) == 0 ? "yes" : "unavailable");
        }
        objects++;
        dma_fd = fd;
        identity = st;
        layout.object_size = st.st_size;
    }
    if (!reference && peer < 0)
        return mmga_mapper_inspect(tag, buffer) && objects > 0;
    if (!mmga_mapper_inspect_with_metadata(tag, buffer, yv12_read_metadata, &layout, fixture_crop) ||
        objects != 1 || desc.layers != 1) {
        fprintf(stderr, "%s expected linear YV12 metadata and exactly one DMA-BUF\n", tag);
        return false;
    }
    if (fixture_crop) {
        const struct yv12_rect visible = {
            .right = MMGA_YV12_FIXTURE_RIGHT_CROP_WIDTH, .bottom = MMGA_YV12_FIXTURE_HEIGHT,
        };
        struct yv12_layout view;
        if (desc.width != MMGA_YV12_FIXTURE_RIGHT_CROP_WIDTH ||
            desc.height != MMGA_YV12_FIXTURE_HEIGHT ||
            layout.width != MMGA_YV12_FIXTURE_WIDTH || layout.height != MMGA_YV12_FIXTURE_HEIGHT ||
            !yv12_crop_view(&layout, &visible, &view)) {
            fprintf(stderr, "%s SPS right crop disagrees with the physical allocation\n", tag);
            return false;
        }
        printf("%s physical=%ux%u visible=%ux%u origin=0,0 gralloc_crop=%s\n",
               tag, layout.width, layout.height, view.width, view.height,
               layout.has_crop ? "compatible" : "unsupported");
        return handoff_buffer(tag, peer, dma_fd, frame, id, &identity, &view, magic);
    }
    if (layout.width != desc.width || layout.height != desc.height) {
        fprintf(stderr, "%s physical layout %ux%u disagrees with AHB extent %ux%u\n",
                tag, layout.width, layout.height, desc.width, desc.height);
        return false;
    }
    if (peer >= 0)
        return layout.width == MMGA_YV12_FIXTURE_WIDTH && layout.height == MMGA_YV12_FIXTURE_HEIGHT &&
               handoff_buffer(tag, peer, dma_fd, frame, id, &identity, &layout, magic);
    if (!yv12_compare_pixels(tag, dma_fd, &layout, reference, reference_size, frame, frames))
        return false;
    if (retained) {
        int fd = fcntl(dma_fd, F_DUPFD_CLOEXEC, 0);
        if (fd < 0) {
            perror("duplicate retained YV12 DMA-BUF");
            return false;
        }
        *retained = (struct retained_buffer){
            .fd = fd, .layout = layout, .device = identity.st_dev, .inode = identity.st_ino,
        };
        printf("retained phase=hold frame=%d dev=%" PRIu64 " ino=%" PRIu64 "\n",
               frame, (uint64_t)retained->device, (uint64_t)retained->inode);
    }
    return true;
}

static bool send_ack(void)
{
    const char ack = 'k';
    return send(STDIN_FILENO, &ack, sizeof(ack), MSG_NOSIGNAL) == 1;
}

static bool check_retained(const struct retained_buffer retained[MMGA_YV12_RETAINED_FRAMES],
                           const uint8_t *reference, size_t reference_size, int frames,
                           char checkpoint, const char *phase)
{
    char command;
    if (recv(STDIN_FILENO, &command, sizeof(command), MSG_TRUNC) != 1 || command != checkpoint) {
        fprintf(stderr, "missing retained YV12 checkpoint %s\n", phase);
        return false;
    }
    for (int i = 0; i < MMGA_YV12_RETAINED_FRAMES; i++) {
        const struct retained_buffer *old = &retained[i];
        struct stat identity;
        if (fstat(old->fd, &identity) != 0 || identity.st_dev != old->device ||
            identity.st_ino != old->inode || identity.st_size < 0 ||
            (uint64_t)identity.st_size != old->layout.object_size) {
            fprintf(stderr, "retained YV12 identity changed phase=%s frame=%d\n", phase, i + 1);
            return false;
        }
        char tag[64];
        snprintf(tag, sizeof(tag), "retained phase=%s frame=%d", phase, i + 1);
        printf("%s dev=%" PRIu64 " ino=%" PRIu64 "\n", tag,
               (uint64_t)old->device, (uint64_t)old->inode);
        if (!yv12_compare_pixels(tag, old->fd, &old->layout, reference, reference_size, i + 1, frames))
            return false;
    }
    return fflush(stdout) == 0 && send_ack();
}

static int inspect_frames(int frames, const uint8_t *reference, size_t reference_size,
                          int peer, bool retain_yv12, uint32_t magic)
{
    if (!mmga_mapper_init())
        return 1;
    puts("mapper_worker=ready");
    if (fflush(stdout) != 0 || !send_ack())
        return 1;

    const char *storage_trace = getenv("MMGA_BLOCK_STORAGE_TRACE");
    bool trace_storage = storage_trace && storage_trace[0] == '1' && storage_trace[1] == '\0';
    struct retained_buffer retained[MMGA_YV12_RETAINED_FRAMES];
    for (int i = 0; i < MMGA_YV12_RETAINED_FRAMES; i++)
        retained[i].fd = -1;
    bool tagged = magic != MMGA_YV12_MAGIC;
    /* Both PRIME2 modes receive Java's AHB-relative full crop proof. */
    size_t identity_size = tagged ? 2 * sizeof(uint64_t) : sizeof(uint64_t);
    int result = 1;
    for (int frame = 1; frame <= frames; frame++) {
        uint64_t identity[2];
        ssize_t received = recv(STDIN_FILENO, identity, identity_size, MSG_TRUNC);
        if (received != (ssize_t)identity_size ||
            (tagged && identity[1] != MMGA_YV12_FULL_CROP_MAGIC)) {
            fprintf(stderr, "buffer frame=%d missing HardwareBuffer identity or crop proof\n", frame);
            goto finish;
        }
        AHardwareBuffer *buffer = NULL;
        int status = AHardwareBuffer_recvHandleFromUnixSocket(STDIN_FILENO, &buffer);
        if (status != 0 || !buffer) {
            fprintf(stderr, "buffer frame=%d receive failed status=%d\n", frame, status);
            goto finish;
        }
        struct retained_buffer *hold = retain_yv12 && frame <= MMGA_YV12_RETAINED_FRAMES ?
                                       &retained[frame - 1] : NULL;
        const uint8_t *check_reference = !retain_yv12 || hold ? reference : NULL;
        bool inspected = inspect_buffer(buffer, identity[0], frame, frames, check_reference,
                                        reference_size, peer, trace_storage, hold, magic);
        AHardwareBuffer_release(buffer);
        if (fflush(stdout) != 0 || !inspected || !send_ack())
            goto finish;
    }
    if (!retain_yv12 ||
        (check_retained(retained, reference, reference_size, frames, MMGA_YV12_CHECK_EOS, "after_output_eos") &&
         check_retained(retained, reference, reference_size, frames, MMGA_YV12_CHECK_CODEC_RELEASE,
                        "after_codec_release")))
        result = 0;

finish:
    for (int i = 0; i < MMGA_YV12_RETAINED_FRAMES; i++) {
        if (retained[i].fd >= 0)
            close(retained[i].fd);
    }
    return result;
}

int main(int argc, char **argv)
{
    if (argc != 2 && argc != 3)
        return 64;
    char *end = NULL;
    long frames = strtol(argv[1], &end, 10);
    if (*end || frames < 1 || frames > 30)
        return 64;
    const char *socket_path = getenv("MMGA_BLOCK_YV12_SOCKET");
    const char *retention = getenv("MMGA_BLOCK_RETAIN_YV12");
    bool retain_yv12 = retention && retention[0] == '1' && retention[1] == '\0';
    const char *crop = getenv("MMGA_BLOCK_YV12_REQUIRE_FULL_CROP");
    bool require_full_crop = crop && crop[0] == '1' && crop[1] == '\0';
    const char *fixture = getenv("MMGA_BLOCK_YV12_FIXTURE_RIGHT_CROP");
    bool fixture_crop = fixture && fixture[0] == '1' && fixture[1] == '\0';
    if ((require_full_crop && !socket_path) || (fixture_crop && !require_full_crop))
        return 64;
    if (retain_yv12 && (argc != 3 || socket_path || frames <= MMGA_YV12_RETAINED_FRAMES))
        return 64;
    if (socket_path) {
        if (argc != 2)
            return 64;
        int peer = mmga_ab24_connect(socket_path);
        if (peer < 0) {
            perror("connect Linux YV12 importer");
            return 1;
        }
        uint32_t magic = MMGA_YV12_MAGIC;
        if (require_full_crop)
            magic = fixture_crop ? MMGA_YV12_FIXTURE_CROP_MAGIC : MMGA_YV12_FULL_CROP_MAGIC;
        int result = inspect_frames(frames, NULL, 0, peer, false, magic);
        close(peer);
        return result;
    }
    if (argc == 2)
        return inspect_frames(frames, NULL, 0, -1, false, MMGA_YV12_MAGIC);

    int fd = open(argv[2], O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        perror("open yuv420p reference");
        return 1;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 ||
        st.st_size > 64 * 1024 * 1024) {
        fprintf(stderr, "expected a regular yuv420p reference up to 64 MiB\n");
        close(fd);
        return 1;
    }
    const uint8_t *reference = mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (reference == MAP_FAILED) {
        perror("map yuv420p reference");
        return 1;
    }
    int result = inspect_frames(frames, reference, st.st_size, -1, retain_yv12, MMGA_YV12_MAGIC);
    if (munmap((void *)reference, st.st_size) != 0)
        return 1;
    return result;
}
