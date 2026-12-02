/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _GNU_SOURCE
#include <errno.h>
#include <linux/sync_file.h>
#include <stddef.h>
#include <poll.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

#include "ab24-handoff.h"

static socklen_t socket_address(struct sockaddr_un *address, const char *path)
{
    size_t len = strlen(path);
    if (path[0] != '/' || len >= sizeof(address->sun_path)) {
        errno = EINVAL;
        return 0;
    }
    *address = (struct sockaddr_un){.sun_family = AF_UNIX};
    memcpy(address->sun_path, path, len + 1);
    return (socklen_t)(offsetof(struct sockaddr_un, sun_path) + len + 1);
}

static int with_timeout(int fd)
{
    const struct timeval timeout = {.tv_sec = 12};
    if (fd >= 0 &&
        (setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) ||
         setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)))) {
        int error = errno;
        close(fd);
        errno = error;
        return -1;
    }
    return fd;
}

int mmga_ab24_connect(const char *path)
{
    struct sockaddr_un address;
    socklen_t len = socket_address(&address, path);
    if (!len)
        return -1;
    int fd = with_timeout(socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0));
    if (fd >= 0 && connect(fd, (const struct sockaddr *)&address, len)) {
        int error = errno;
        close(fd);
        errno = error;
        return -1;
    }
    return fd;
}

int mmga_ab24_accept(const char *path)
{
    struct sockaddr_un address;
    socklen_t len = socket_address(&address, path);
    if (!len)
        return -1;
    int listener = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (listener < 0)
        return -1;
    if (bind(listener, (const struct sockaddr *)&address, len)) {
        int error = errno;
        close(listener);
        errno = error;
        return -1;
    }
    int peer = -1;
    if (!listen(listener, 1)) {
        struct pollfd entry = {.fd = listener, .events = POLLIN};
        int ready = poll(&entry, 1, 12000);
        if (ready == 1 && (entry.revents & POLLIN))
            peer = accept4(listener, NULL, NULL, SOCK_CLOEXEC);
        else if (ready >= 0)
            errno = ready ? EIO : ETIMEDOUT;
    }
    int error = errno;
    unlink(path);
    close(listener);
    errno = error;
    return with_timeout(peer);
}

bool mmga_handoff_send_fds(int socket_fd, const void *payload, size_t size,
                          const int *fds, unsigned count)
{
    if (count == 0 || count > 2)
        return false;
    struct iovec data = {.iov_base = (void *)payload, .iov_len = size};
    union { struct cmsghdr align; char bytes[CMSG_SPACE(2 * sizeof(int))]; } ancillary = {0};
    struct msghdr message = {.msg_iov = &data, .msg_iovlen = 1,
        .msg_control = ancillary.bytes, .msg_controllen = CMSG_SPACE(count * sizeof(int))};
    struct cmsghdr *rights = CMSG_FIRSTHDR(&message);
    rights->cmsg_level = SOL_SOCKET;
    rights->cmsg_type = SCM_RIGHTS;
    rights->cmsg_len = CMSG_LEN(count * sizeof(int));
    memcpy(CMSG_DATA(rights), fds, count * sizeof(int));
    return sendmsg(socket_fd, &message, MSG_NOSIGNAL) == (ssize_t)size;
}

bool mmga_handoff_receive_fds(int socket_fd, void *payload, size_t size,
                             int *fds, unsigned wanted)
{
    if (wanted == 0 || wanted > 2)
        return false;
    struct iovec data = {.iov_base = payload, .iov_len = size};
    union { struct cmsghdr align; char bytes[CMSG_SPACE(2 * sizeof(int))]; } ancillary = {0};
    struct msghdr message = {.msg_iov = &data, .msg_iovlen = 1,
        .msg_control = ancillary.bytes, .msg_controllen = sizeof(ancillary.bytes)};
    ssize_t n = recvmsg(socket_fd, &message, MSG_CMSG_CLOEXEC);
    if (n < 0)
        return false;

    bool valid = n == (ssize_t)size && !(message.msg_flags & (MSG_CTRUNC | MSG_TRUNC));
    unsigned count = 0;
    for (struct cmsghdr *item = CMSG_FIRSTHDR(&message); item; item = CMSG_NXTHDR(&message, item)) {
        if (item->cmsg_level != SOL_SOCKET || item->cmsg_type != SCM_RIGHTS ||
            item->cmsg_len < CMSG_LEN(0)) {
            valid = false;
            continue;
        }
        size_t bytes = item->cmsg_len - CMSG_LEN(0);
        if (bytes % sizeof(int))
            valid = false;
        for (size_t i = 0; i < bytes / sizeof(int); i++) {
            int fd;
            memcpy(&fd, CMSG_DATA(item) + i * sizeof(fd), sizeof(fd));
            if (count < wanted)
                fds[count++] = fd;
            else {
                close(fd);
                valid = false;
            }
        }
    }
    if (valid && count == wanted)
        return true;
    for (unsigned i = 0; i < count; i++)
        close(fds[i]);
    return false;
}

bool mmga_ab24_send(int socket_fd, const struct mmga_ab24_frame *frame, int image_fd, int sync_fd)
{
    const int fds[] = {image_fd, sync_fd};
    return mmga_handoff_send_fds(socket_fd, frame, sizeof(*frame), fds, 2);
}

bool mmga_ab24_receive(int socket_fd, struct mmga_ab24_frame *frame, int fds[2])
{
    return mmga_handoff_receive_fds(socket_fd, frame, sizeof(*frame), fds, 2);
}

bool mmga_ab24_send_release(int socket_fd, uint32_t frame, int sync_fd)
{
    return mmga_handoff_send_fds(socket_fd, &frame, sizeof(frame), &sync_fd, 1);
}

int mmga_ab24_receive_release(int socket_fd, uint32_t expected_frame)
{
    uint32_t frame;
    int fd;
    if (!mmga_handoff_receive_fds(socket_fd, &frame, sizeof(frame), &fd, 1))
        return -1;
    if (frame == expected_frame)
        return fd;
    close(fd);
    return -1;
}

int mmga_sync_file_status(int fd, unsigned *fence_count)
{
    struct sync_file_info info = {0};
    if (ioctl(fd, SYNC_IOC_FILE_INFO, &info) != 0 ||
        (info.status != 0 && info.status != 1))
        return -1;
    if (!info.num_fences && !info.status)
        return -1;
    if (fence_count)
        *fence_count = info.num_fences;
    return info.status;
}

bool mmga_sync_file_wait(int fd, int timeout_ms)
{
    int status = mmga_sync_file_status(fd, NULL);
    if (status != 0)
        return status == 1;
    struct pollfd entry = {.fd = fd, .events = POLLIN};
    return poll(&entry, 1, timeout_ms) == 1 && entry.revents == POLLIN &&
           mmga_sync_file_status(fd, NULL) == 1;
}

bool mmga_ab24_ack(int socket_fd)
{
    static const char done = 'K';
    return send(socket_fd, &done, sizeof(done), MSG_NOSIGNAL) == sizeof(done);
}

bool mmga_ab24_wait_ack(int socket_fd)
{
    char done[2];
    return recv(socket_fd, done, sizeof(done), 0) == 1 && done[0] == 'K';
}
