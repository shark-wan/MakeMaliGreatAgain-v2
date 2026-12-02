#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <linux/sync_file.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

/* Anland 5.24's KWin method and synchronous legacy fence-channel sendmsg. */
#define PRESENT_SYMBOL "_ZN4KWin13AnlandBackend12presentFrameEi"
#define QUEUE_CAPACITY 128
#define MAX_FENCE_POINTS 64

struct observation {
    uint64_t sequence;
    uint64_t begin_ns;
    uint64_t send_ns;
    uint64_t return_ns;
    uint64_t socket_inode;
    int fence;
    const char *status;
};

static ssize_t (*next_sendmsg)(int, const struct msghdr *, int);
static bool (*next_present)(void *, int);
static _Thread_local struct observation *current;
static struct observation queue[QUEUE_CAPACITY];
static size_t head, used;
static pthread_mutex_t queue_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_t writer;
static FILE *report;
static atomic_uint_fast64_t sequence;
static atomic_uint_fast64_t dropped;
static atomic_bool shutdown_writer;

static uint64_t monotonic_ns(void)
{
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0)
        return 0;
    return (uint64_t)now.tv_sec * 1000000000 + (uint64_t)now.tv_nsec;
}

/* Match Android Fence::getSignalTime(): latest signaled point in the sync_file. */
static uint64_t fence_timestamp(int fd)
{
    struct pollfd poll_fd = { .fd = fd, .events = POLLIN };
    struct sync_file_info info = {0};
    struct sync_fence_info points[MAX_FENCE_POINTS] = {0};
    uint64_t latest = 0;
    int result;

    do {
        result = poll(&poll_fd, 1, 250);
    } while (result < 0 && errno == EINTR);
    if (result != 1 || poll_fd.revents != POLLIN ||
        ioctl(fd, SYNC_IOC_FILE_INFO, &info) != 0 || info.status != 1 ||
        info.num_fences == 0 || info.num_fences > MAX_FENCE_POINTS)
        return 0;

    info.sync_fence_info = (uintptr_t)points;
    if (ioctl(fd, SYNC_IOC_FILE_INFO, &info) != 0 || info.status != 1)
        return 0;

    for (uint32_t i = 0; i < info.num_fences; i++) {
        if (points[i].status != 1 || points[i].timestamp_ns == 0)
            return 0;
        if (points[i].timestamp_ns > latest)
            latest = points[i].timestamp_ns;
    }
    return latest;
}

static void *write_report(void *unused)
{
    const struct timespec idle = { .tv_nsec = 30000000 };
    struct observation batch[QUEUE_CAPACITY];
    (void)unused;

    for (;;) {
        pthread_mutex_lock(&queue_lock);
        size_t count = used;
        for (size_t i = 0; i < count; i++)
            batch[i] = queue[(head + i) % QUEUE_CAPACITY];
        head = (head + count) % QUEUE_CAPACITY;
        used = 0;
        pthread_mutex_unlock(&queue_lock);

        if (count == 0) {
            if (atomic_load(&shutdown_writer))
                break;
            nanosleep(&idle, NULL);
            continue;
        }

        for (size_t i = 0; i < count; i++) {
            const struct observation *frame = &batch[i];
            uint64_t acquire_ns = 0;
            const char *status = frame->status;
            if (frame->fence >= 0) {
                if (!status)
                    acquire_ns = fence_timestamp(frame->fence);
                close(frame->fence);
            }
            if (!status)
                status = acquire_ns ? "ok" : "invalid_fence";
            fprintf(report, "%" PRIu64 "\t%" PRIu64 "\t%" PRIu64 "\t%" PRIu64
                    "\t%" PRIu64 "\t%" PRIu64 "\t%" PRIuFAST64 "\t%s\n",
                    frame->sequence, frame->begin_ns, frame->send_ns, frame->return_ns,
                    frame->socket_inode, acquire_ns, atomic_load(&dropped), status);
        }
    }
    return NULL;
}

static void enqueue(struct observation frame)
{
    if (pthread_mutex_trylock(&queue_lock) == 0) {
        if (used < QUEUE_CAPACITY) {
            queue[(head + used) % QUEUE_CAPACITY] = frame;
            used++;
            pthread_mutex_unlock(&queue_lock);
            return;
        }
        pthread_mutex_unlock(&queue_lock);
    }

    atomic_fetch_add(&dropped, 1);
    if (frame.fence >= 0)
        close(frame.fence);
}

static bool is_render_done(const struct msghdr *msg, int flags)
{
    return flags == (MSG_NOSIGNAL | MSG_DONTWAIT) && msg && !msg->msg_name &&
           !msg->msg_namelen && msg->msg_iovlen == 1 && msg->msg_iov &&
           msg->msg_iov[0].iov_len == 1 && msg->msg_iov[0].iov_base &&
           *(const unsigned char *)msg->msg_iov[0].iov_base == 0;
}

static void record_send(struct observation *frame, int sock, const struct msghdr *msg,
                        ssize_t result, uint64_t send_ns, uint64_t return_ns)
{
    struct stat socket_stat;
    int fd;

    if (frame->send_ns) {
        frame->status = "multiple_sends";
        return;
    }
    frame->send_ns = send_ns;
    frame->return_ns = return_ns;
    if (result != 1) {
        frame->status = "send_failed";
        return;
    }
    const struct cmsghdr *control = CMSG_FIRSTHDR(msg);
    if (msg->msg_controllen != CMSG_SPACE(sizeof(fd)) || !control ||
        control->cmsg_len != CMSG_LEN(sizeof(fd)) || control->cmsg_level != SOL_SOCKET ||
        control->cmsg_type != SCM_RIGHTS) {
        frame->status = "no_fence";
        return;
    }
    if (fstat(sock, &socket_stat) != 0 || !S_ISSOCK(socket_stat.st_mode) ||
        socket_stat.st_ino == 0) {
        frame->status = "invalid_socket";
        return;
    }
    frame->socket_inode = socket_stat.st_ino;
    memcpy(&fd, CMSG_DATA(control), sizeof(fd));
    frame->fence = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    if (frame->fence < 0)
        frame->status = "dup_failed";
}

__attribute__((visibility("default")))
ssize_t sendmsg(int sock, const struct msghdr *msg, int flags)
{
    struct observation *frame = current;
    if (!frame || !is_render_done(msg, flags))
        return next_sendmsg(sock, msg, flags);

    int saved_errno = errno;
    uint64_t start = monotonic_ns();
    errno = saved_errno;
    ssize_t sent = next_sendmsg(sock, msg, flags);
    saved_errno = errno;
    uint64_t end = monotonic_ns();
    record_send(frame, sock, msg, sent, start, end);
    errno = saved_errno;
    return sent;
}

__attribute__((visibility("default")))
bool present_frame(void *self, int fence) __asm__(PRESENT_SYMBOL);

bool present_frame(void *self, int fence)
{
    if (!report)
        return next_present(self, fence);

    int saved_errno = errno;
    struct observation frame = {
        .sequence = atomic_fetch_add(&sequence, 1) + 1,
        .begin_ns = monotonic_ns(),
        .fence = -1,
    };
    struct observation *outer = current;
    if (outer)
        outer->status = "nested_present";
    current = &frame;
    errno = saved_errno;
    bool presented = next_present(self, fence);
    saved_errno = errno;
    current = outer;
    if (!frame.status) {
        if (!presented)
            frame.status = "present_failed";
        else if (!frame.send_ns)
            frame.status = "no_send";
    }
    enqueue(frame);
    errno = saved_errno;
    return presented;
}

static void __attribute__((constructor)) open_report(void)
{
    next_sendmsg = dlsym(RTLD_NEXT, "sendmsg");
    next_present = dlsym(RTLD_NEXT, PRESENT_SYMBOL);
    const char *path = getenv("MMGA_ANLAND_PRODUCER_TRACE");
    if (!path || !next_present || strcmp(program_invocation_short_name, "kwin_wayland") != 0)
        return;

    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0)
        return;
    report = fdopen(fd, "w");
    if (!report) {
        close(fd);
        return;
    }
    setvbuf(report, NULL, _IOLBF, 0);
    fputs("sequence\tbegin_ns\tsend_ns\treturn_ns\tsocket_inode\tacquire_ns\tdropped\tstatus\n",
          report);
    if (pthread_create(&writer, NULL, write_report, NULL) != 0) {
        fclose(report);
        report = NULL;
    }
}

static void __attribute__((destructor)) close_report(void)
{
    if (report) {
        atomic_store(&shutdown_writer, true);
        pthread_join(writer, NULL);
        fclose(report);
    }
}
