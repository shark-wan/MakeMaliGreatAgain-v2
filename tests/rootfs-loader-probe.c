#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s MESA_PANVK_DSO\n", argv[0]);
        return 2;
    }
    void *handle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 1;
    }
    void *fixes = dlsym(handle, "wl_fixes_interface");
    if (!fixes) {
        fprintf(stderr, "wl_fixes_interface unresolved: %s\n", dlerror());
        return 1;
    }
    void *icd = dlsym(handle, "vk_icdGetInstanceProcAddr");
    if (!icd) {
        fprintf(stderr, "vk_icdGetInstanceProcAddr unresolved: %s\n", dlerror());
        return 1;
    }
    Dl_info info = {0};
    if (!dladdr(fixes, &info) || !info.dli_fname) {
        fprintf(stderr, "dladdr failed for wl_fixes_interface\n");
        return 1;
    }
    printf("PANVK-DSO=%s\nWL_FIXES_DSO=%s\nICD-ENTRY=ok\n", argv[1], info.dli_fname);
    return strstr(info.dli_fname, "/opt/mmga/wayland-1.26.0/") ? 0 : 3;
}
