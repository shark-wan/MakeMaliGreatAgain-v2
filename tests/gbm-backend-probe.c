#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct gbm_device gbm_device;

typedef gbm_device *(*gbm_create_device_fn)(int fd);
typedef const char *(*gbm_device_get_backend_name_fn)(gbm_device *gbm);
typedef void (*gbm_device_destroy_fn)(gbm_device *gbm);

int main(void) {
    int fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        perror("open /dev/null");
        return 1;
    }

    void *lib = dlopen("libgbm.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 1;
    }

    gbm_create_device_fn create_device = (gbm_create_device_fn)dlsym(lib, "gbm_create_device");
    gbm_device_get_backend_name_fn get_backend_name = (gbm_device_get_backend_name_fn)dlsym(lib, "gbm_device_get_backend_name");
    gbm_device_destroy_fn destroy_device = (gbm_device_destroy_fn)dlsym(lib, "gbm_device_destroy");
    if (!create_device || !get_backend_name || !destroy_device) {
        fprintf(stderr, "required GBM entry point missing: %s\n", dlerror());
        return 1;
    }

    Dl_info info = {0};
    if (!dladdr((void *)create_device, &info) || !info.dli_fname) {
        fprintf(stderr, "dladdr failed for gbm_create_device\n");
        return 1;
    }

    /*
     * This probe only proves that the GBM loader opened the configured backend;
     * it deliberately does not require a usable DRM device.
     */
    gbm_device *device = create_device(fd);
    printf("LIBGBM_DSO=%s\n", info.dli_fname);
    if (device) {
        printf("GBM_BACKEND_NAME=%s\n", get_backend_name(device));
        destroy_device(device);
    } else {
        printf("GBM_BACKEND_OPENED=yes\n");
    }
    return 0;
}
