#define _POSIX_C_SOURCE 200809L

#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <va/va.h>
#include <va/va_drm.h>
#include <va/va_str.h>

int main(void)
{
    int fd = open("/dev/mali0", O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        perror("/dev/mali0");
        return 1;
    }
    VADisplay display = vaGetDisplayDRM(fd);
    int major, minor;
    VAStatus status = vaInitialize(display, &major, &minor);
    if (status != VA_STATUS_SUCCESS) {
        fprintf(stderr, "vaInitialize: %s\n", vaErrorStr(status));
        close(fd);
        return 1;
    }

    const VAProfile profiles[] = {
        VAProfileH264ConstrainedBaseline, VAProfileH264Main, VAProfileH264High,
        VAProfileHEVCMain, VAProfileVP9Profile0,
    };
    for (unsigned i = 0; i < sizeof(profiles) / sizeof(profiles[0]); ++i) {
        VAConfigID config;
        VAConfigAttrib attribute = { .type = VAConfigAttribRTFormat };
        VAStatus query = vaGetConfigAttributes(display, profiles[i], VAEntrypointEncSlice,
                                               &attribute, 1);
        VAStatus create = vaCreateConfig(display, profiles[i], VAEntrypointEncSlice,
                                         NULL, 0, &config);
        printf("profile=%s attributes_status=%d rt=%08x encode_status=%d encode_text=%s\n",
               vaProfileStr(profiles[i]), query, attribute.value, create, vaErrorStr(create));
        if (create == VA_STATUS_SUCCESS)
            vaDestroyConfig(display, config);
    }
    status = vaTerminate(display);
    close(fd);
    return status != VA_STATUS_SUCCESS;
}
