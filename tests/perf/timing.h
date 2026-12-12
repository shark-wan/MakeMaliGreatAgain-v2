/* SPDX-License-Identifier: MIT
 * Shared host-side helpers for the Vulkan compute and graphics probes.
 *
 * Upstream panvk-kbase-android MIT notice:
 *
 * Copyright (c) 2026 panvk-kbase-android contributors
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files in this repository's
 * scaffolding (scripts, profiles, packaging, tests and docs, excluding upstream
 * Mesa sources and derivations noted in NOTICE.md), to deal in the Software
 * without restriction, including without limitation the rights to use, copy,
 * modify, merge, publish, distribute, sublicense, and/or sell copies of the
 * Software, and to permit persons to whom the Software is furnished to do so,
 * subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
#ifndef MMGA_TIMING_H
#define MMGA_TIMING_H

#include <errno.h>
#include <inttypes.h>
#include <sched.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <vulkan/vulkan.h>

#define MAX_FRAMES 10000
#define MAX_WARMUP 10000

enum expected_driver { EXPECT_ANY, EXPECT_ARM, EXPECT_PANVK, EXPECT_LLVMPIPE };

static void die(const char *what)
{
    fprintf(stderr, "FAIL %s\n", what);
    exit(1);
}

static void vk_ok(VkResult result, const char *what)
{
    if (result != VK_SUCCESS) {
        fprintf(stderr, "FAIL %s (VkResult %d)\n", what, (int)result);
        exit(1);
    }
}

static int64_t now_ns(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
        die("clock_gettime");
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static int cmp_u64(const void *a, const void *b)
{
    uint64_t av = *(const uint64_t *)a;
    uint64_t bv = *(const uint64_t *)b;
    return (av > bv) - (av < bv);
}

static uint64_t percentile(const uint64_t *sorted, int n, int p)
{
    int index = (n - 1) * p / 100;
    return sorted[index];
}

static void print_stats(const char *name, const uint64_t *values, int n)
{
    uint64_t *sorted = malloc((size_t)n * sizeof(*sorted));
    uint64_t sum = 0;
    if (!sorted)
        die("malloc stats");
    memcpy(sorted, values, (size_t)n * sizeof(*sorted));
    qsort(sorted, (size_t)n, sizeof(*sorted), cmp_u64);
    for (int i = 0; i < n; i++)
        sum += values[i];
    printf("PERF-STAT %s min=%" PRIu64 " p10=%" PRIu64
           " median=%" PRIu64 " p90=%" PRIu64 " max=%" PRIu64
           " mean=%.1f\n",
           name, sorted[0], percentile(sorted, n, 10),
           percentile(sorted, n, 50), percentile(sorted, n, 90),
           sorted[n - 1], (double)sum / (double)n);
    free(sorted);
}

static int read_max_thermal(double *temperature, char *zone, size_t zone_len)
{
    double max_c = -1.0;
    char max_name[64] = "none";
    for (int i = 0; i < 128; i++) {
        char path[128];
        char text[64];
        FILE *file;
        snprintf(path, sizeof(path), "/sys/class/thermal/thermal_zone%d/temp", i);
        file = fopen(path, "r");
        if (!file)
            continue;
        if (fgets(text, sizeof(text), file)) {
            long raw = strtol(text, NULL, 10);
            double celsius = raw > 1000 ? (double)raw / 1000.0 : (double)raw;
            if (celsius > max_c) {
                snprintf(path, sizeof(path),
                         "/sys/class/thermal/thermal_zone%d/type", i);
                FILE *type_file = fopen(path, "r");
                if (type_file) {
                    if (fgets(max_name, sizeof(max_name), type_file))
                        max_name[strcspn(max_name, "\r\n")] = '\0';
                    fclose(type_file);
                }
                max_c = celsius;
            }
        }
        fclose(file);
    }
    *temperature = max_c;
    snprintf(zone, zone_len, "%s", max_name);
    return max_c >= 0.0 ? 0 : -1;
}

static uint64_t hash_update(uint64_t hash, const uint8_t *data, size_t size)
{
    for (size_t i = 0; i < size; i++) {
        hash ^= data[i];
        hash *= UINT64_C(1099511628211);
    }
    return hash;
}

static uint64_t hash_bytes(const uint8_t *data, size_t size)
{
    return hash_update(UINT64_C(1469598103934665603), data, size);
}

static const char *driver_name(VkDriverId id)
{
    switch (id) {
    case VK_DRIVER_ID_ARM_PROPRIETARY:
        return "ARM_PROPRIETARY";
    case VK_DRIVER_ID_MESA_PANVK:
        return "MESA_PANVK";
    case VK_DRIVER_ID_MESA_LLVMPIPE:
        return "MESA_LLVMPIPE";
    default:
        return "OTHER";
    }
}

static VkInstance create_instance(const char *name, uint32_t *instance_api)
{
    const uint32_t versions[] = {
        VK_API_VERSION_1_3, VK_API_VERSION_1_2, VK_API_VERSION_1_1};
    for (size_t i = 0; i < sizeof(versions) / sizeof(versions[0]); i++) {
        VkApplicationInfo app = {
            .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pApplicationName = name,
            .apiVersion = versions[i],
        };
        VkInstanceCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
            .pApplicationInfo = &app,
        };
        VkInstance instance = VK_NULL_HANDLE;
        VkResult result = vkCreateInstance(&info, NULL, &instance);
        if (result == VK_SUCCESS) {
            *instance_api = versions[i];
            return instance;
        }
        if (result != VK_ERROR_INCOMPATIBLE_DRIVER)
            vk_ok(result, "vkCreateInstance");
    }
    die("no supported Vulkan instance API version");
    return VK_NULL_HANDLE;
}

static VkPhysicalDevice choose_device(VkInstance instance,
                                      enum expected_driver expect,
                                      VkPhysicalDeviceProperties *props,
                                      const char *label)
{
    uint32_t count = 0;
    vk_ok(vkEnumeratePhysicalDevices(instance, &count, NULL),
          "enumerate device count");
    if (count == 0)
        die("no Vulkan physical devices");
    VkPhysicalDevice *devices = malloc((size_t)count * sizeof(*devices));
    if (!devices)
        die("malloc devices");
    vk_ok(vkEnumeratePhysicalDevices(instance, &count, devices),
          "enumerate devices");
    for (uint32_t i = 0; i < count; i++) {
        VkPhysicalDeviceDriverProperties candidate_driver = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
        VkPhysicalDeviceProperties2 candidate_props = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
            .pNext = &candidate_driver,
        };
        vkGetPhysicalDeviceProperties2(devices[i], &candidate_props);
        int matches = 0;
        if (expect == EXPECT_ARM)
            matches = candidate_driver.driverID == VK_DRIVER_ID_ARM_PROPRIETARY;
        else if (expect == EXPECT_PANVK)
            matches = candidate_driver.driverID == VK_DRIVER_ID_MESA_PANVK;
        else if (expect == EXPECT_LLVMPIPE)
            matches = candidate_driver.driverID == VK_DRIVER_ID_MESA_LLVMPIPE;
        else
            matches = strstr(candidate_props.properties.deviceName, "Mali") ||
                      strstr(candidate_props.properties.deviceName, "llvmpipe");
        if (!matches)
            continue;
        VkPhysicalDevice chosen = devices[i];
        free(devices);
        *props = candidate_props.properties;
        if ((expect == EXPECT_ARM || expect == EXPECT_PANVK) && props->vendorID != 0x13b5) {
            fprintf(stderr, "FAIL expected ARM vendor 0x13b5, got 0x%04x\n",
                    props->vendorID);
            exit(1);
        }
        printf("%s name=\"%s\" vendor=0x%04x device=0x%08x "
               "api=%u.%u.%u driver_id=%d driver=\"%s\" driver_info=\"%s\"\n",
               label, props->deviceName, props->vendorID, props->deviceID,
               VK_API_VERSION_MAJOR(props->apiVersion),
               VK_API_VERSION_MINOR(props->apiVersion),
               VK_API_VERSION_PATCH(props->apiVersion), (int)candidate_driver.driverID,
               driver_name(candidate_driver.driverID), candidate_driver.driverInfo);
        return chosen;
    }
    free(devices);
    die("requested Vulkan driver not found");
    return VK_NULL_HANDLE;
}

static VkDevice create_device(VkPhysicalDevice physical, VkQueueFlags required,
                              bool need_timestamps, VkQueue *queue,
                              uint32_t *family, uint32_t *timestamp_bits)
{
    uint32_t family_count = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(physical, &family_count, NULL);
    if (family_count == 0)
        die("no queue families");
    VkQueueFamilyProperties *families =
        malloc((size_t)family_count * sizeof(*families));
    if (!families)
        die("malloc queue families");
    vkGetPhysicalDeviceQueueFamilyProperties(physical, &family_count, families);
    uint32_t queue_family = UINT32_MAX;
    for (uint32_t i = 0; i < family_count; i++) {
        if (!(families[i].queueFlags & required))
            continue;
        if (families[i].timestampValidBits > 0) {
            queue_family = i;
            break;
        }
        if (!need_timestamps && queue_family == UINT32_MAX)
            queue_family = i;
    }
    if (queue_family == UINT32_MAX && required == VK_QUEUE_GRAPHICS_BIT)
        die("no timestamp-capable graphics queue");
    if (queue_family == UINT32_MAX)
        die(need_timestamps ? "no timestamp-capable compute queue" : "no compute queue");
    *family = queue_family;
    *timestamp_bits = families[queue_family].timestampValidBits;
    free(families);

    float priority = 1.0f;
    VkDeviceQueueCreateInfo queue_info = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = queue_family,
        .queueCount = 1,
        .pQueuePriorities = &priority,
    };
    VkDeviceCreateInfo device_info = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queue_info,
    };
    VkDevice device;
    vk_ok(vkCreateDevice(physical, &device_info, NULL, &device),
          "vkCreateDevice");
    vkGetDeviceQueue(device, queue_family, 0, queue);
    return device;
}

#endif
