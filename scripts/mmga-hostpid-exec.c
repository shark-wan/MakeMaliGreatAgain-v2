/*
 * mmga-hostpid-exec - Run a command inside a Droidspaces container's real
 * mount context while staying in the Android initial PID namespace.
 *
 * Why this exists
 * ---------------
 * The vendor Mali kbase driver records `kctx->tgid = current->tgid` (an
 * initial-PID-namespace value) and then resolves it with find_get_pid(), which
 * searches the caller's *active* PID namespace. A task in a nested Droidspaces
 * PID namespace therefore fails that lookup, kbase_create_context() returns
 * -ESRCH, and kbase_file_create_kctx() surfaces it as -ENOMEM on
 * KBASE_IOCTL_SET_FLAGS. The GPU context never comes up.
 *
 * Keeping the GPU-using process in the Android initial PID namespace, while
 * still using the container's mount tree (device nodes, DMA heaps, display
 * socket, libraries, numeric users), restores GPU bring-up with no ioctl
 * proxy, no kernel module, and no change to the running container.
 *
 * Sequence (every /proc/<pid> path is opened before setns so the target does
 * not have to stay reachable afterwards):
 *   1. open target_root = /proc/<pid>/root  (O_PATH dir fd)
 *   2. open target_mnt  = /proc/<pid>/ns/mnt
 *   3. setns(target_mnt, CLONE_NEWNS)        join the container mount tree
 *   4. fchdir(root_fd); chroot("."); chdir("/")
 *   5. unshare(CLONE_NEWNS); "/" MS_REC|MS_PRIVATE
 *        private clone, so our proc overmount cannot propagate back to the
 *        running container
 *   6. mount a fresh procfs at /proc (default hidepid=2)
 *        a new procfs is bound to the PID namespace of the task that creates
 *        it, which is still the Android initial namespace, so /proc/self and
 *        /proc/self/fd resolve correctly again
 *   7. setgroups (cleared unless --groups), setgid, setuid
 *   8. PR_SET_NO_NEW_PRIVS (default) so a setuid binary cannot re-elevate
 *   9. execvp
 *
 * A desktop can also join the container's network namespace and privately
 * replace its Anland socket with the standalone host broker's socket.
 *
 * The process never joins the container's PID namespace and never mounts
 * anything into a namespace shared with the running container. --fork-pidns
 * is a diagnostic mode that additionally unshares the PID namespace, to
 * reproduce the ordinary Droidspaces negative case at the same UID.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <limits.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

static void die(const char *what)
{
    fprintf(stderr, "mmga-hostpid-exec: %s: %s\n", what, strerror(errno));
    exit(127);
}

static void usage(const char *argv0)
{
    fprintf(stderr,
            "Usage: %s --target-pid PID [options] -- COMMAND [ARGS...]\n"
            "Options:\n"
            "  --uid U              numeric UID to run as (default: keep current)\n"
            "  --gid G              numeric GID to run as (default: keep current)\n"
            "  --groups G1,G2       supplementary groups; omit to clear all\n"
            "  --container-net      join the target's network namespace\n"
            "  --anland-socket PATH bind host socket over guest /run/display.sock\n"
            "  --no-proc            do not mount a fresh procfs at /proc\n"
            "  --vaapi-devices      use a private /dev with only Mali VA-API and basic devices\n"
            "  --chdir DIR          absolute working directory in the new root\n"
            "  --allow-new-privs    do NOT set PR_SET_NO_NEW_PRIVS (default: set)\n"
            "  --fork-pidns         diagnostic: also unshare a fresh PID namespace\n"
            "  --dry-run            print the resolved plan and exit before setns\n",
            argv0);
    exit(2);
}

/* Parse a non-negative decimal integer covering the whole string. */
static int parse_ulong_full(const char *s, unsigned long max, unsigned long *out)
{
    if (!s || *s < '0' || *s > '9')
        return -1;
    char *end = NULL;
    errno = 0;
    unsigned long v = strtoul(s, &end, 10);
    if (errno != 0 || !end || *end != '\0' || v > max)
        return -1;
    *out = v;
    return 0;
}

static void mount_vaapi_devices(void)
{
    static const char *const devices[] = {
        "null", "zero", "full", "random", "urandom", "tty",
        "mali0", "dri/card0", "dma_heap/system",
    };
    int dev_fd = open("/dev", O_PATH | O_DIRECTORY | O_CLOEXEC);
    if (dev_fd < 0)
        die("open original /dev");
    if (mount("tmpfs", "/dev", "tmpfs", MS_NOSUID | MS_NOEXEC, "mode=0755") < 0)
        die("mount private VA-API /dev");
    /* The browser runner creates its private staging files under umask 077.
     * The device directories must remain traversable after dropping root. */
    mode_t previous_umask = umask(0);
    if (mkdir("/dev/dri", 0755) < 0 || mkdir("/dev/dma_heap", 0755) < 0 ||
        mkdir("/dev/shm", 0755) < 0)
        die("create private VA-API device directories");
    umask(previous_umask);
    for (size_t i = 0; i < sizeof(devices) / sizeof(devices[0]); i++) {
        char source[128], dest[64];
        snprintf(source, sizeof(source), "/proc/self/fd/%d/%s", dev_fd, devices[i]);
        snprintf(dest, sizeof(dest), "/dev/%s", devices[i]);
        struct stat st;
        if (stat(source, &st) < 0)
            die(source);
        if (!S_ISCHR(st.st_mode) || major(st.st_rdev) == 81) {
            errno = ENODEV;
            die(source);
        }
        int fd = open(dest, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
        if (fd < 0)
            die(dest);
        close(fd);
        if (mount(source, dest, NULL, MS_BIND, NULL) < 0)
            die(dest);
    }

    char shm[64];
    snprintf(shm, sizeof(shm), "/proc/self/fd/%d/shm", dev_fd);
    if (mount(shm, "/dev/shm", NULL, MS_BIND, NULL) < 0)
        die("bind original /dev/shm");
    close(dev_fd);

    if (symlink("/proc/self/fd", "/dev/fd") < 0 ||
        symlink("fd/0", "/dev/stdin") < 0 || symlink("fd/1", "/dev/stdout") < 0 ||
        symlink("fd/2", "/dev/stderr") < 0)
        die("create private VA-API /dev fd links");
}

static int parse_groups(const char *spec, gid_t *out, size_t max, size_t *count)
{
    size_t n = 0;
    const char *p = spec;
    if (*p == '\0')
        return -1;
    while (*p) {
        const char *comma = strchr(p, ',');
        size_t len = comma ? (size_t)(comma - p) : strlen(p);
        char buf[32];
        if (len == 0 || len >= sizeof(buf))
            return -1;
        memcpy(buf, p, len);
        buf[len] = '\0';
        unsigned long v;
        if (parse_ulong_full(buf, 0xffffffffUL, &v) != 0)
            return -1;
        if (n >= max)
            return -1;
        out[n++] = (gid_t)v;
        if (!comma)
            break;
        p = comma + 1;
    }
    *count = n;
    return 0;
}

int main(int argc, char **argv)
{
    long target_pid = -1;
    unsigned long uid = 0, gid = 0;
    int have_uid = 0, have_gid = 0;
    int mount_proc = 1, dry_run = 0, no_new_privs = 1, fork_pidns = 0;
    int vaapi_devices = 0, container_net = 0;
    const char *anland_socket = NULL;
    const char *chdir_path = "/";
    gid_t groups[256];
    size_t group_count = 0;
    int have_groups = 0;

    int i = 1;
    for (; i < argc; i++) {
        const char *a = argv[i];
        if (strcmp(a, "--") == 0) {
            i++;
            break;
        } else if (strcmp(a, "--target-pid") == 0 && i + 1 < argc) {
            unsigned long v;
            if (parse_ulong_full(argv[++i], INT_MAX, &v) != 0) {
                fprintf(stderr, "mmga-hostpid-exec: bad --target-pid\n");
                return 2;
            }
            target_pid = (long)v;
        } else if (strcmp(a, "--uid") == 0 && i + 1 < argc) {
            if (parse_ulong_full(argv[++i], 0xffffffffUL, &uid) != 0) {
                fprintf(stderr, "mmga-hostpid-exec: bad --uid\n");
                return 2;
            }
            have_uid = 1;
        } else if (strcmp(a, "--gid") == 0 && i + 1 < argc) {
            if (parse_ulong_full(argv[++i], 0xffffffffUL, &gid) != 0) {
                fprintf(stderr, "mmga-hostpid-exec: bad --gid\n");
                return 2;
            }
            have_gid = 1;
        } else if (strcmp(a, "--groups") == 0 && i + 1 < argc) {
            if (parse_groups(argv[++i], groups, 256, &group_count) != 0) {
                fprintf(stderr, "mmga-hostpid-exec: bad --groups value\n");
                return 2;
            }
            have_groups = 1;
        } else if (strcmp(a, "--no-proc") == 0) {
            mount_proc = 0;
        } else if (strcmp(a, "--container-net") == 0) {
            container_net = 1;
        } else if (strcmp(a, "--anland-socket") == 0 && i + 1 < argc) {
            anland_socket = argv[++i];
        } else if (strcmp(a, "--vaapi-devices") == 0) {
            vaapi_devices = 1;
        } else if (strcmp(a, "--chdir") == 0 && i + 1 < argc) {
            chdir_path = argv[++i];
        } else if (strcmp(a, "--allow-new-privs") == 0) {
            no_new_privs = 0;
        } else if (strcmp(a, "--fork-pidns") == 0) {
            fork_pidns = 1;
        } else if (strcmp(a, "--dry-run") == 0) {
            dry_run = 1;
        } else {
            usage(argv[0]);
        }
    }
    if (target_pid <= 0 || i >= argc)
        usage(argv[0]);
    if (chdir_path[0] != '/') {
        fprintf(stderr, "mmga-hostpid-exec: --chdir must be absolute\n");
        return 2;
    }

    if (anland_socket && (anland_socket[0] != '/' || !mount_proc)) {
        fprintf(stderr, "mmga-hostpid-exec: --anland-socket requires an absolute path and procfs\n");
        return 2;
    }

    if (vaapi_devices &&
        (!mount_proc || !have_uid || uid == 0 || !have_gid || gid == 0 ||
         !no_new_privs)) {
        fprintf(stderr,
                "mmga-hostpid-exec: --vaapi-devices requires proc, non-root UID/GID and no new privileges\n");
        return 2;
    }

    char root_path[64], mnt_path[64], net_path[64];
    snprintf(root_path, sizeof(root_path), "/proc/%ld/root", target_pid);
    snprintf(mnt_path, sizeof(mnt_path), "/proc/%ld/ns/mnt", target_pid);
    snprintf(net_path, sizeof(net_path), "/proc/%ld/ns/net", target_pid);

    if (dry_run) {
        printf("target_pid=%ld\nroot=%s\nmnt_ns=%s\n", target_pid, root_path, mnt_path);
        printf("uid=%s%lu gid=%s%lu groups=%zu mount_proc=%d no_new_privs=%d "
               "fork_pidns=%d chdir=%s\n",
               have_uid ? "" : "(keep)", uid, have_gid ? "" : "(keep)", gid,
               group_count, mount_proc, no_new_privs, fork_pidns, chdir_path);
        if (vaapi_devices)
            printf("vaapi_devices=1\n");
        if (container_net)
            printf("net_ns=%s\n", net_path);
        if (anland_socket)
            printf("anland_socket=%s -> /run/display.sock\n", anland_socket);
        for (int k = i; k < argc; k++)
            printf("argv[%d]=%s\n", k - i, argv[k]);
        return 0;
    }

    char process_path[64];
    snprintf(process_path, sizeof(process_path), "/proc/%ld", target_pid);
    int process_fd = open(process_path, O_PATH | O_DIRECTORY | O_CLOEXEC);
    if (process_fd < 0)
        die("open target process");
    int root_fd = openat(process_fd, "root", O_PATH | O_DIRECTORY | O_CLOEXEC);
    if (root_fd < 0)
        die("open target root");
    int mnt_fd = openat(process_fd, "ns/mnt", O_RDONLY | O_CLOEXEC);
    if (mnt_fd < 0)
        die("open target mount namespace");

    if (container_net) {
        int net_fd = openat(process_fd, "ns/net", O_RDONLY | O_CLOEXEC);
        if (net_fd < 0)
            die("open target network namespace");
        if (setns(net_fd, CLONE_NEWNET) < 0)
            die("setns(network)");
        close(net_fd);
    }
    close(process_fd);

    int anland_mount = -1;
    if (anland_socket) {
        struct stat st;
        int anland_fd = open(anland_socket, O_PATH | O_NOFOLLOW | O_CLOEXEC);
        if (anland_fd < 0 || fstat(anland_fd, &st) < 0)
            die("open host Anland socket");
        if (!S_ISSOCK(st.st_mode)) {
            errno = ENOTSOCK;
            die("host Anland socket");
        }
        /* Clone the file mount while the host path belongs to our current
         * namespace. A bind from /proc/self/fd after setns can fail because
         * the source mount still belongs to the Android namespace. */
        anland_mount = syscall(SYS_open_tree, anland_fd, "",
                               AT_EMPTY_PATH | OPEN_TREE_CLONE | OPEN_TREE_CLOEXEC);
        if (anland_mount < 0)
            die("clone host Anland socket mount");
        close(anland_fd);
    }

    if (setns(mnt_fd, CLONE_NEWNS) < 0)
        die("setns(mount)");
    close(mnt_fd);

    if (fchdir(root_fd) < 0)
        die("fchdir(target root)");
    if (chroot(".") < 0)
        die("chroot");
    if (chdir("/") < 0)
        die("chdir /");
    close(root_fd);

    if (unshare(CLONE_NEWNS) < 0)
        die("unshare(CLONE_NEWNS)");
    if (mount(NULL, "/", NULL, MS_REC | MS_PRIVATE, NULL) < 0)
        die("make mounts private");

    if (mount_proc) {
        /* hidepid=2 hides other users' processes; fall back cleanly if the
         * kernel/config refuses the option. The mount is bound to our current
         * (Android initial) PID namespace regardless. */
        if (mount("proc", "/proc", "proc",
                  MS_NOSUID | MS_NODEV | MS_NOEXEC, "hidepid=2") < 0) {
            if (mount("proc", "/proc", "proc",
                      MS_NOSUID | MS_NODEV | MS_NOEXEC, NULL) < 0) {
                if (vaapi_devices || anland_socket)
                    die("mount proc for private device or socket bind");
                fprintf(stderr,
                        "mmga-hostpid-exec: warning: mounting fresh proc: %s\n",
                        strerror(errno));
            } else
                fprintf(stderr,
                        "mmga-hostpid-exec: note: hidepid=2 unsupported; "
                        "mounted proc without hidepid\n");
        }
    }

    if (anland_mount >= 0) {
        const char *destination = "/run/display.sock";
        struct stat st;
        if (lstat(destination, &st) < 0)
            die("find guest /run/display.sock (enable Droidspaces Anland Display)");
        if (!S_ISSOCK(st.st_mode)) {
            errno = ENOTSOCK;
            die("guest /run/display.sock");
        }
        if (syscall(SYS_move_mount, anland_mount, "", AT_FDCWD, destination,
                    MOVE_MOUNT_F_EMPTY_PATH) < 0)
            die("attach private Anland socket mount");
        close(anland_mount);
    }

    if (vaapi_devices)
        mount_vaapi_devices();

    if (fork_pidns) {
        /* Diagnostic negative control: children enter a fresh PID namespace,
         * reproducing the ordinary Droidspaces case at this same UID. */
        if (unshare(CLONE_NEWPID) < 0)
            die("unshare(CLONE_NEWPID)");
        pid_t child = fork();
        if (child < 0)
            die("fork");
        if (child > 0) {
            int status = 0;
            while (waitpid(child, &status, 0) < 0 && errno == EINTR)
                ;
            if (WIFEXITED(status))
                return WEXITSTATUS(status);
            return 128 + (WIFSIGNALED(status) ? WTERMSIG(status) : 0);
        }
    }

    if (chdir(chdir_path) < 0)
        die("chdir target directory");

    /* Supplementary groups must be dropped while we still have CAP_SETGID:
     * the launcher inherits Android root groups (e.g. tty/video/input) that
     * must not survive the switch to an unprivileged UID. */
    if (have_groups) {
        if (setgroups(group_count, groups) < 0)
            die("setgroups");
    } else if (setgroups(0, NULL) < 0) {
        die("setgroups(clear)");
    }
    if (have_gid && setgid((gid_t)gid) < 0)
        die("setgid");
    if (have_uid && setuid((uid_t)uid) < 0)
        die("setuid");

    if (no_new_privs && prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) < 0)
        die("prctl(PR_SET_NO_NEW_PRIVS)");

    execvp(argv[i], &argv[i]);
    die("execvp");
    return 127;
}
