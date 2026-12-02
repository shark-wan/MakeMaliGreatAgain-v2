#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/dma-buf.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>

static int parse_positive(const char *value, const char *name, size_t *result)
{
    char *end = NULL;
    errno = 0;
    unsigned long long parsed = strtoull(value, &end, 10);
    if (errno != 0 || end == value || *end != '\0' || parsed == 0 || parsed > SIZE_MAX) {
        fprintf(stderr, "invalid %s: %s\n", name, value);
        return -1;
    }
    *result = (size_t)parsed;
    return 0;
}

static void print_pixel(const char *label, const uint8_t *pixels,
                        size_t stride, size_t width, size_t height,
                        size_t x, size_t y)
{
    if (x >= width) {
        x = width - 1;
    }
    if (y >= height) {
        y = height - 1;
    }
    const uint8_t *pixel = pixels + y * stride + x * 4;
    printf("%s=(%zu,%zu):%u,%u,%u,%u\n", label, x, y,
           pixel[0], pixel[1], pixel[2], pixel[3]);
}

int main(int argc, char **argv)
{
    if (argc != 6) {
        fprintf(stderr, "usage: %s PID FD WIDTH HEIGHT STRIDE_BYTES\n", argv[0]);
        return 2;
    }

    size_t pid_value;
    size_t source_fd;
    size_t width;
    size_t height;
    size_t stride;
    if (parse_positive(argv[1], "pid", &pid_value) != 0 || pid_value > INT_MAX ||
        parse_positive(argv[2], "fd", &source_fd) != 0 || source_fd > INT_MAX ||
        parse_positive(argv[3], "width", &width) != 0 ||
        parse_positive(argv[4], "height", &height) != 0 ||
        parse_positive(argv[5], "stride", &stride) != 0 ||
        width > SIZE_MAX / 4 || stride < width * 4 || height > SIZE_MAX / stride) {
        fprintf(stderr, "invalid DMA-BUF geometry\n");
        return 2;
    }
    const size_t length = height * stride;

    int pidfd = (int)syscall(SYS_pidfd_open, (pid_t)pid_value, 0);
    if (pidfd < 0) {
        perror("pidfd_open");
        return 1;
    }
    int fd = (int)syscall(SYS_pidfd_getfd, pidfd, (int)source_fd, 0);
    close(pidfd);
    if (fd < 0) {
        perror("pidfd_getfd DMA-BUF");
        return 1;
    }

    struct dma_buf_sync sync = {.flags = DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ};
    if (ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync) != 0) {
        perror("DMA_BUF_IOCTL_SYNC START");
        close(fd);
        return 1;
    }

    const uint8_t *pixels = mmap(NULL, length, PROT_READ, MAP_SHARED, fd, 0);
    if (pixels == MAP_FAILED) {
        perror("mmap DMA-BUF");
        sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ;
        ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync);
        close(fd);
        return 1;
    }

    uint8_t min_rgb[3] = {255, 255, 255};
    uint8_t max_rgb[3] = {0, 0, 0};
    size_t nonblack_samples = 0;
    uint64_t hash = UINT64_C(1469598103934665603);
    for (size_t y = 0; y < height; y += 32) {
        for (size_t x = 0; x < width; x += 32) {
            const uint8_t *pixel = pixels + y * stride + x * 4;
            for (size_t channel = 0; channel < 3; channel++) {
                if (pixel[channel] < min_rgb[channel]) {
                    min_rgb[channel] = pixel[channel];
                }
                if (pixel[channel] > max_rgb[channel]) {
                    max_rgb[channel] = pixel[channel];
                }
                hash ^= pixel[channel];
                hash *= UINT64_C(1099511628211);
            }
            if (pixel[0] != 0 || pixel[1] != 0 || pixel[2] != 0) {
                nonblack_samples++;
            }
        }
    }

    printf("geometry=%zux%zu stride=%zu mapped=%zu\n", width, height, stride, length);
    printf("sampled nonblack=%zu rgb_min=%u,%u,%u rgb_max=%u,%u,%u hash=%016" PRIx64 "\n",
           nonblack_samples,
           min_rgb[0], min_rgb[1], min_rgb[2],
           max_rgb[0], max_rgb[1], max_rgb[2], hash);
    print_pixel("top-left", pixels, stride, width, height, 0, 0);
    print_pixel("top-center", pixels, stride, width, height, width / 2, 0);
    print_pixel("center", pixels, stride, width, height, width / 2, height / 2);
    print_pixel("bottom-right", pixels, stride, width, height, width - 1, height - 1);

    munmap((void *)pixels, length);
    sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ;
    if (ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync) != 0) {
        perror("DMA_BUF_IOCTL_SYNC END");
        close(fd);
        return 1;
    }
    close(fd);
    return 0;
}
