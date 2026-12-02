#define _GNU_SOURCE
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

struct kbase_version {
    uint16_t major;
    uint16_t minor;
};

/* Use the same version queries as the Mesa Kbase backend. */
#define KBASE_VERSION_CSF _IOWR(0x80, 52, struct kbase_version)
#define KBASE_VERSION_JM _IOWR(0x80, 0, struct kbase_version)

int main(int argc, char **argv)
{
    long page_size = sysconf(_SC_PAGESIZE);
    if (page_size <= 0 || argc != 2)
        return 2;
    if (strncmp(argv[1], "/dev/mali", 9) != 0 ||
        strlen(argv[1]) != 10 || argv[1][9] < '0' || argv[1][9] > '7')
        return 2;

    const char *mode = "unavailable";
    const char *status = "open-failed";
    struct kbase_version version = {0};
    struct stat info;
    int fd = open(argv[1], O_RDWR | O_CLOEXEC | O_NOFOLLOW);
    if (fd >= 0 && fstat(fd, &info) == 0 && S_ISCHR(info.st_mode)) {
        status = "version-unavailable";
        if (ioctl(fd, KBASE_VERSION_CSF, &version) == 0 && version.major != 0) {
            mode = "csf";
            status = "queried";
        } else {
            version = (struct kbase_version){0};
            if (ioctl(fd, KBASE_VERSION_JM, &version) == 0 && version.major != 0) {
                mode = "jm";
                status = "queried";
            }
        }
    }
    if (fd >= 0)
        close(fd);

    printf("android_page_size\t%ld\n", page_size);
    printf("kbase_query\t%s\n", status);
    printf("kbase_api\t%s\n", mode);
    if (strcmp(status, "queried") == 0)
        printf("kbase_uapi\t%u.%u\n", (unsigned)version.major, (unsigned)version.minor);
    else
        puts("kbase_uapi\tunavailable");
    return 0;
}
