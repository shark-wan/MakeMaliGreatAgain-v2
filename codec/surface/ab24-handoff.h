/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MMGA_AB24_HANDOFF_H
#define MMGA_AB24_HANDOFF_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define MMGA_AB24_LINEAR UINT64_C(0)
#define MMGA_AB24_AFBC UINT64_C(0x0800000000000351)
#define MMGA_AB24_MAGIC UINT32_C(0x34324241)

/* Frame record for two ARM64 diagnostic processes on the same kernel. */
struct mmga_ab24_frame {
    uint64_t modifier;
    uint64_t size;
    uint32_t magic;
    uint32_t width;
    uint32_t height;
    uint32_t pitch;
    uint32_t frame;
    uint32_t reserved;
};

_Static_assert(sizeof(struct mmga_ab24_frame) == 40, "AB24 handoff ABI");

bool mmga_handoff_send_fds(int socket_fd, const void *payload, size_t size,
                          const int *fds, unsigned count);
bool mmga_handoff_receive_fds(int socket_fd, void *payload, size_t size,
                             int *fds, unsigned count);
bool mmga_ab24_send(int socket_fd, const struct mmga_ab24_frame *frame, int image_fd, int sync_fd);
bool mmga_ab24_receive(int socket_fd, struct mmga_ab24_frame *frame, int fds[2]);
bool mmga_ab24_send_release(int socket_fd, uint32_t frame, int sync_fd);
int mmga_ab24_receive_release(int socket_fd, uint32_t expected_frame);
int mmga_sync_file_status(int fd, unsigned *fence_count);
bool mmga_sync_file_wait(int fd, int timeout_ms);
int mmga_ab24_connect(const char *path);
int mmga_ab24_accept(const char *path);
bool mmga_ab24_ack(int socket_fd);
bool mmga_ab24_wait_ack(int socket_fd);

#endif
