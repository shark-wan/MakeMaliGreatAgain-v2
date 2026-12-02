#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void *must_dlopen(const char *path)
{
    void *h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!h) {
        fprintf(stderr, "FAIL dlopen %s: %s\n", path, dlerror());
        exit(1);
    }
    printf("PASS dlopen %s\n", path);
    return h;
}

static void must_symbol(void *h, const char *path, const char *name)
{
    dlerror();
    void *sym = dlsym(h, name);
    const char *err = dlerror();
    if (err || !sym) {
        fprintf(stderr, "FAIL dlsym %s from %s: %s\n", name, path,
                err ? err : "null symbol");
        exit(1);
    }
    printf("PASS dlsym %s from %s\n", name, path);
}

int main(int argc, char **argv)
{
    if (argc != 3) {
        fprintf(stderr, "usage: %s BRIDGE SHIM\n", argv[0]);
        return 2;
    }
    /* The driver is a libva module; make libva's public symbols available
     * without initializing a display or calling into the driver. */
    void *va = must_dlopen("libva.so.2");
    must_symbol(va, "libva.so.2", "vaInitialize");
    void *bridge = must_dlopen(argv[1]);
    must_symbol(bridge, argv[1], "__vaDriverInit_1_22");
    void *shim = must_dlopen(argv[2]);
    must_symbol(shim, argv[2], "drmGetVersion");
    dlclose(shim);
    dlclose(bridge);
    dlclose(va);
    puts("PASS isolated loader probe");
    return 0;
}
