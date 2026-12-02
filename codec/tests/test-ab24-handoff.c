/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <assert.h>
#include <fcntl.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "ab24-handoff.h"

static void reject_packet(int producer, int consumer, size_t size,
                          const int *fds, unsigned count)
{
    char payload[sizeof(struct mmga_ab24_frame) + 1] = {0};
    struct iovec data = {.iov_base = payload, .iov_len = size};
    union { struct cmsghdr align; char bytes[CMSG_SPACE(3 * sizeof(int))]; } control = {0};
    struct msghdr message = {.msg_iov = &data, .msg_iovlen = 1,
        .msg_control = control.bytes, .msg_controllen = CMSG_SPACE(count * sizeof(int))};
    struct cmsghdr *rights = CMSG_FIRSTHDR(&message);
    rights->cmsg_level = SOL_SOCKET;
    rights->cmsg_type = SCM_RIGHTS;
    rights->cmsg_len = CMSG_LEN(count * sizeof(int));
    memcpy(CMSG_DATA(rights), fds, count * sizeof(int));
    assert(sendmsg(producer, &message, 0) == (ssize_t)size);
    struct mmga_ab24_frame received;
    int rejected[2];
    assert(!mmga_ab24_receive(consumer, &received, rejected));
}

int main(void)
{
    int sockets[2], pipe_fds[2];
    assert(socketpair(AF_UNIX, SOCK_SEQPACKET, 0, sockets) == 0);
    assert(pipe(pipe_fds) == 0);
    const struct mmga_ab24_frame sent = {.magic = MMGA_AB24_MAGIC, .width = 1920};
    struct mmga_ab24_frame received;
    int fds[2];
    assert(mmga_ab24_send(sockets[0], &sent, pipe_fds[0], pipe_fds[1]));
    assert(mmga_ab24_receive(sockets[1], &received, fds));
    assert(memcmp(&sent, &received, sizeof(sent)) == 0);
    assert(fcntl(fds[0], F_GETFD) == FD_CLOEXEC);
    assert(fcntl(fds[1], F_GETFD) == FD_CLOEXEC);
    char byte;
    assert(write(fds[1], "A", 1) == 1);
    assert(read(fds[0], &byte, 1) == 1 && byte == 'A');
    close(fds[0]);
    close(fds[1]);
    assert(mmga_ab24_ack(sockets[1]));
    assert(mmga_ab24_wait_ack(sockets[0]));
    assert(send(sockets[1], "KK", 2, 0) == 2);
    assert(!mmga_ab24_wait_ack(sockets[0]));

    reject_packet(sockets[0], sockets[1], sizeof(sent), pipe_fds, 1);
    const int extra_fds[] = {pipe_fds[0], pipe_fds[1], pipe_fds[0]};
    reject_packet(sockets[0], sockets[1], sizeof(sent), extra_fds, 3);
    reject_packet(sockets[0], sockets[1], sizeof(sent) + 1, pipe_fds, 2);
    reject_packet(sockets[0], sockets[1], sizeof(sent) - 1, pipe_fds, 2);

    assert(mmga_ab24_send_release(sockets[1], 3, pipe_fds[1]));
    int release = mmga_ab24_receive_release(sockets[0], 3);
    assert(release >= 0 && fcntl(release, F_GETFD) == FD_CLOEXEC);
    close(release);
    assert(mmga_ab24_send_release(sockets[1], 3, pipe_fds[1]));
    assert(mmga_ab24_receive_release(sockets[0], 4) < 0);

    close(pipe_fds[0]);
    close(pipe_fds[1]);
    close(sockets[0]);
    close(sockets[1]);
}
