/* Reap a host-PID session even if a descendant leaves its process group. */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int signal_children(int sig)
{
    DIR *processes = opendir("/proc");
    if (!processes) {
        perror("mmga-session-supervisor: open /proc");
        return -1;
    }

    pid_t self = getpid();
    int result = 0;
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(processes);
        if (!entry) {
            if (errno) {
                perror("mmga-session-supervisor: read /proc");
                result = -1;
            }
            break;
        }
        if (entry->d_name[0] < '1' || entry->d_name[0] > '9') continue;
        char *end;
        long pid = strtol(entry->d_name, &end, 10);
        if (*end || pid <= 1 || pid > INT_MAX || pid == self) continue;

        char path[64];
        snprintf(path, sizeof(path), "/proc/%ld/status", pid);
        FILE *status = fopen(path, "r");
        if (!status) continue;
        char line[128];
        long parent = -1;
        while (fgets(line, sizeof(line), status)) {
            if (strncmp(line, "PPid:", 5) == 0) {
                parent = strtol(line + 5, NULL, 10);
                break;
            }
        }
        fclose(status);

        /* Only this process reaps its direct children. A PID with this PPid
         * cannot be reused before the subsequent waitpid. */
        if (parent == self && kill((pid_t)pid, sig) < 0 && errno != ESRCH) {
            perror("mmga-session-supervisor: kill child");
            result = -1;
        }
    }
    closedir(processes);
    return result;
}

static long elapsed_ms(struct timespec start, struct timespec now)
{
    return (now.tv_sec - start.tv_sec) * 1000L + (now.tv_nsec - start.tv_nsec) / 1000000L;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "Usage: %s COMMAND [ARGUMENT ...]\n", argv[0]);
        return 2;
    }
    if (access("/proc/self/status", R_OK) < 0 ||
        prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) < 0) {
        perror("mmga-session-supervisor: subreaper preflight");
        return 125;
    }

    sigset_t signals, original_mask;
    sigemptyset(&signals);
    sigaddset(&signals, SIGCHLD);
    sigaddset(&signals, SIGINT);
    sigaddset(&signals, SIGTERM);
    const struct sigaction defaults = { .sa_handler = SIG_DFL };
    if (sigprocmask(SIG_BLOCK, &signals, &original_mask) < 0 ||
        sigaction(SIGCHLD, &defaults, NULL) < 0 ||
        sigaction(SIGINT, &defaults, NULL) < 0 ||
        sigaction(SIGTERM, &defaults, NULL) < 0) {
        perror("mmga-session-supervisor: signals");
        return 125;
    }

    pid_t primary = fork();
    if (primary < 0) {
        perror("mmga-session-supervisor: fork");
        return 125;
    }
    if (primary == 0) {
        if (sigprocmask(SIG_SETMASK, &original_mask, NULL) == 0) {
            execvp(argv[1], argv + 1);
        }
        perror("mmga-session-supervisor: exec");
        _exit(126);
    }

    bool stopping = false, cleanup_failed = false;
    struct timespec stop_time;
    int result = 125;
    for (;;) {
        int status;
        pid_t pid;
        while ((pid = waitpid(-1, &status, WNOHANG)) > 0) {
            if (pid != primary || stopping) continue;
            result = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
            stopping = true;
            clock_gettime(CLOCK_MONOTONIC, &stop_time);
        }
        if (pid < 0) {
            if (errno == EINTR) continue;
            if (errno == ECHILD) {
                if (cleanup_failed) return 125;
                fprintf(stderr, "mmga-session-supervisor: all descendants reaped\n");
                return result;
            }
            perror("mmga-session-supervisor: wait");
            return 125;
        }
        if (!stopping) {
            int sig = sigwaitinfo(&signals, NULL);
            if (sig == SIGINT || sig == SIGTERM) {
                result = 128 + sig;
                stopping = true;
                clock_gettime(CLOCK_MONOTONIC, &stop_time);
            } else if (sig < 0 && errno != EINTR) {
                perror("mmga-session-supervisor: sigwait");
                return 125;
            }
            continue;
        }

        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        long age = elapsed_ms(stop_time, now);
        if (age >= 4000) {
            fprintf(stderr, "mmga-session-supervisor: descendants did not exit\n");
            return 125;
        }
        if (signal_children(age < 1500 ? SIGTERM : SIGKILL) < 0) cleanup_failed = true;
        const struct timespec interval = { .tv_nsec = 100000000L };
        sigtimedwait(&signals, NULL, &interval);
    }
}
