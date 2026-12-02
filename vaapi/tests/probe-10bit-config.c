/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _POSIX_C_SOURCE 200809L
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <va/va.h>
#include <va/va_drm.h>
#include <va/va_str.h>

static void require(bool condition, const char *message)
{
    if (!condition) {
        fprintf(stderr, "%s\n", message);
        exit(EXIT_FAILURE);
    }
}

static VAStatus create_config(VADisplay display, VAProfile profile, VAConfigAttrib *attr)
{
    VAConfigID config;
    VAStatus status = vaCreateConfig(display, profile, VAEntrypointVLD, attr, attr ? 1 : 0, &config);
    if (status == VA_STATUS_SUCCESS)
        require(vaDestroyConfig(display, config) == VA_STATUS_SUCCESS, "cannot destroy VA config");
    return status;
}

int main(int argc, char **argv)
{
    if (argc != 2 && (argc != 3 || strcmp(argv[2], "--hevc-p010"))) {
        fprintf(stderr, "usage: %s DRM_DEVICE [--hevc-p010]\n", argv[0]);
        return 64;
    }
    bool hevc_p010 = argc == 3;
    int fd = open(argv[1], O_RDWR | O_CLOEXEC);
    require(fd >= 0, "cannot open DRM device");
    VADisplay display = vaGetDisplayDRM(fd);
    int major, minor;
    require(display && vaInitialize(display, &major, &minor) == VA_STATUS_SUCCESS,
            "cannot initialize libva");
    const char *vendor = vaQueryVendorString(display);
    require(vendor && strstr(vendor, "(termux-va bridge)"), "expected Termux:VA driver");
    printf("libva=%d.%d vendor=%s\n", major, minor, vendor);

    int max_profiles = vaMaxNumProfiles(display);
    require(max_profiles > 0, "libva returned no profile capacity");
    VAProfile *list = calloc((size_t)max_profiles, sizeof(*list));
    int count;
    require(list && vaQueryConfigProfiles(display, list, &count) == VA_STATUS_SUCCESS,
            "cannot list VA profiles");
    int max_formats = vaMaxNumImageFormats(display);
    require(max_formats > 0, "libva returned no image format capacity");
    VAImageFormat *formats = calloc((size_t)max_formats, sizeof(*formats));
    int format_count = 0;
    require(formats && vaQueryImageFormats(display, formats, &format_count) == VA_STATUS_SUCCESS,
            "cannot list VA image formats");
    bool image_p010 = false;
    for (int i = 0; i < format_count; i++)
        image_p010 |= formats[i].fourcc == VA_FOURCC_P010;
    free(formats);
    printf("P010_image=%d\n", image_p010);
    const struct {
        VAProfile profile;
        bool known;
    } cases[] = {
        {VAProfileHEVCMain, true},
        {VAProfileHEVCMain10, hevc_p010},
        {VAProfileVP9Profile0, true},
        {VAProfileVP9Profile2, false},
        {VAProfileAV1Profile0, true},
    };
    VAConfigAttrib p010 = {.type = VAConfigAttribRTFormat, .value = VA_RT_FORMAT_YUV420_10};
    bool pass = image_p010 == hevc_p010;
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        VAProfile profile = cases[i].profile;
        bool listed = false;
        for (int j = 0; j < count; j++)
            listed |= list[j] == profile;
        VAConfigAttrib rt = {.type = VAConfigAttribRTFormat};
        VAStatus attr = vaGetConfigAttributes(display, profile, VAEntrypointVLD, &rt, 1);
        VAStatus base = create_config(display, profile, NULL);
        VAStatus ten = create_config(display, profile, &p010);
        printf("profile=%s listed=%d attributes=%d rt=0x%08x default_vld=%d p010_vld=%d (%s)\n",
               vaProfileStr(profile), listed, attr, rt.value, base, ten, vaErrorStr(ten));
        bool known = cases[i].known;
        bool p010_vld = profile == VAProfileHEVCMain10 && hevc_p010;
        unsigned expected_rt = !known ? VA_ATTRIB_NOT_SUPPORTED :
                               p010_vld ? VA_RT_FORMAT_YUV420_10 : VA_RT_FORMAT_YUV420;
        pass &= listed == known && attr == VA_STATUS_SUCCESS &&
                rt.value == expected_rt &&
                base == (known ? VA_STATUS_SUCCESS : VA_STATUS_ERROR_UNSUPPORTED_PROFILE) &&
                ten == (!known ? VA_STATUS_ERROR_UNSUPPORTED_PROFILE :
                        p010_vld ? VA_STATUS_SUCCESS : VA_STATUS_ERROR_UNSUPPORTED_RT_FORMAT);
    }
    free(list);
    require(vaTerminate(display) == VA_STATUS_SUCCESS, "cannot terminate libva");
    close(fd);
    printf("VA_10BIT_FILTER=%s\n", pass ? "PASS" : "FAIL");
    return pass ? 0 : 1;
}
