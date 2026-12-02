/* SPDX-License-Identifier: MIT
 *
 * Fixed offscreen Vulkan compute timing probe.
 *
 * Derived from the pinned MIT-licensed panvk-kbase-android test
 * tests/compute/compute.c at cf70e02b918e1864cbcd746a7fefa57b96c673ce.
 * Each dispatch runs a deterministic integer recurrence on its own slice of
 * a storage buffer. GPU timestamps bracket the batch and the CPU reference
 * values are checked after fence completion.
 *
 * Build: scripts/build-compute-perf.sh
 * Usage: compute-timing [--expect arm|panvk|llvmpipe] [--warmup N]
 *                       [--frames N] [--dispatches N] [--list-memory]
 *                       [--timestamps broad|compute|per-dispatch|off]
 *                       [--barrier none|execution|memory] [--dump PATH]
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
#include "compute_recurrence.spv.h"

#ifdef MMGA_COMPUTE_VECTOR_ADD
#define DISPATCH_GROUPS 16384u
#define DISPATCH_ROWS 4u
#define LOCAL_SIZE 128u
#define INVOCATIONS (DISPATCH_GROUPS * DISPATCH_ROWS * LOCAL_SIZE)
#define LANES INVOCATIONS
#define BUFFER_BYTES (3u * LANES * sizeof(float))
#define RECURRENCE_STEPS 0u
#else
#ifndef MMGA_RECURRENCE_LOCAL_SIZE
#define MMGA_RECURRENCE_LOCAL_SIZE 4
#endif
#define INVOCATIONS 4096u
#define DISPATCH_GROUPS (INVOCATIONS / LOCAL_SIZE)
#define DISPATCH_ROWS 1u
#define LOCAL_SIZE ((uint32_t)MMGA_RECURRENCE_LOCAL_SIZE)
#define LANES (INVOCATIONS / 2u)
#define BUFFER_BYTES (INVOCATIONS * sizeof(uint32_t))
#define RECURRENCE_STEPS 256u
#endif
#define INPUT_SEED 0x12345678u
#define LANE_STRIDE 2654435761u
#define MAX_FRAMES 10000
#define MAX_WARMUP 10000
#define MAX_DISPATCHES 64u

enum expected_driver { EXPECT_ANY, EXPECT_ARM, EXPECT_PANVK, EXPECT_LLVMPIPE };
enum timestamp_mode {
    TIMESTAMP_BROAD, TIMESTAMP_COMPUTE, TIMESTAMP_PER_DISPATCH, TIMESTAMP_OFF
};
enum barrier_mode { BARRIER_NONE, BARRIER_EXECUTION, BARRIER_MEMORY };

struct options {
    enum expected_driver expect;
    enum timestamp_mode timestamps;
    enum barrier_mode barrier;
    int warmup;
    int frames;
    uint32_t dispatches;
    uint32_t memory_type;
    bool list_memory;
    const char *dump;
};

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

static uint64_t hash_bytes(const uint8_t *data, size_t size)
{
    uint64_t hash = UINT64_C(1469598103934665603);
    for (size_t i = 0; i < size; i++) {
        hash ^= data[i];
        hash *= UINT64_C(1099511628211);
    }
    return hash;
}

#ifdef MMGA_COMPUTE_VECTOR_ADD
static float vector_input(uint32_t lane, uint32_t seed)
{
    return (float)((lane * 17u + seed) & 1023u);
}

static void initialize_slice(void *slice, uint32_t dispatch)
{
    float *values = slice;
    for (uint32_t lane = 0; lane < LANES; lane++) {
        values[lane] = vector_input(lane, dispatch);
        values[LANES + lane] = vector_input(lane ^ (lane >> 10), dispatch + 3);
        values[2 * LANES + lane] = -1.0f;
    }
}

static void verify_slice(const void *slice, uint32_t dispatch, bool completed)
{
    const float *values = slice;
    for (uint32_t lane = 0; lane < LANES; lane++) {
        float a = vector_input(lane, dispatch);
        float b = vector_input(lane ^ (lane >> 10), dispatch + 3);
        float expected = completed ? a + b : -1.0f;
        if (values[lane] != a || values[LANES + lane] != b ||
            values[2 * LANES + lane] != expected) {
            fprintf(stderr, "FAIL vector-add lane %u output=%g expected=%g\n",
                    lane, (double)values[2 * LANES + lane], (double)expected);
            exit(1);
        }
    }
}
#else
static uint32_t lane_input(uint32_t lane)
{
    return INPUT_SEED + lane * UINT32_C(2654435761);
}

static uint32_t recurrence(uint32_t value)
{
    for (uint32_t i = 0; i < RECURRENCE_STEPS; i++) {
        value = value * UINT32_C(1664525) + UINT32_C(1013904223);
#ifdef MMGA_COMPUTE_NONLINEAR
        value ^= value >> 13u;
#endif
    }
    return value;
}

static void initialize_slice(void *slice, uint32_t dispatch)
{
    uint32_t *words = slice;
    for (uint32_t lane = 0; lane < LANES; lane++) {
        uint32_t input = lane_input(lane + dispatch * LANES);
        words[lane] = input;
        words[LANES + lane] = input;
    }
}

static void verify_slice(const void *slice, uint32_t dispatch, bool completed)
{
    const uint32_t *words = slice;
    for (uint32_t lane = 0; lane < LANES; lane++) {
        uint32_t input = lane_input(lane + dispatch * LANES);
        uint32_t expected = completed ? recurrence(input) : input;
        if (words[lane] != input || words[LANES + lane] != expected) {
            fprintf(stderr, "FAIL dispatch %u lane %u output=0x%08x expected=0x%08x\n",
                    dispatch, lane, words[LANES + lane], expected);
            exit(1);
        }
    }
}
#endif

static uint32_t find_memory_type(const VkPhysicalDeviceMemoryProperties *properties,
                                 uint32_t type_bits, VkMemoryPropertyFlags flags)
{
    for (uint32_t i = 0; i < properties->memoryTypeCount; i++)
        if ((type_bits & (1u << i)) &&
            (properties->memoryTypes[i].propertyFlags & flags) == flags)
            return i;
    return UINT32_MAX;
}

static void copy_storage(VkDevice device, VkQueue queue, VkCommandPool pool,
                         VkFence fence, VkBuffer storage, VkBuffer staging,
                         VkDeviceSize size, bool upload)
{
    VkCommandBufferAllocateInfo allocation = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    VkCommandBuffer cmd;
    vk_ok(vkAllocateCommandBuffers(device, &allocation, &cmd), "allocate copy command");
    VkCommandBufferBeginInfo begin = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    vk_ok(vkBeginCommandBuffer(cmd, &begin), "begin copy command");
    VkMemoryBarrier barrier = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
    };
    if (!upload)
        vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                             VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &barrier, 0, NULL, 0, NULL);
    VkBufferCopy region = {.size = size};
    vkCmdCopyBuffer(cmd, upload ? staging : storage, upload ? storage : staging, 1, &region);
    barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    barrier.dstAccessMask = upload ? VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT
                                   : VK_ACCESS_HOST_READ_BIT;
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT,
                         upload ? VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT : VK_PIPELINE_STAGE_HOST_BIT,
                         0, 1, &barrier, 0, NULL, 0, NULL);
    vk_ok(vkEndCommandBuffer(cmd), "end copy command");
    VkSubmitInfo submit = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .commandBufferCount = 1,
        .pCommandBuffers = &cmd,
    };
    vk_ok(vkQueueSubmit(queue, 1, &submit, fence), "submit storage copy");
    vk_ok(vkWaitForFences(device, 1, &fence, VK_TRUE, UINT64_C(30000000000)),
          "wait for storage copy");
    vk_ok(vkResetFences(device, 1, &fence), "reset copy fence");
    vkFreeCommandBuffers(device, pool, 1, &cmd);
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

static void usage(const char *program)
{
    fprintf(stderr,
            "usage: %s [--expect arm|panvk|llvmpipe|any] [--warmup N] "
            "[--frames N] [--dispatches N] [--list-memory] [--memory-type N] "
            "[--timestamps broad|compute|per-dispatch|off] "
            "[--barrier none|execution|memory] [--dump PATH]\n",
            program);
}

static int parse_args(int argc, char **argv, struct options *opt)
{
    opt->expect = EXPECT_ANY;
    opt->timestamps = TIMESTAMP_BROAD;
    opt->barrier = BARRIER_NONE;
    opt->warmup = 10;
    opt->frames = 60;
    opt->dispatches = 1;
    opt->memory_type = UINT32_MAX;
    opt->list_memory = false;
    opt->dump = NULL;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--expect") && i + 1 < argc) {
            const char *value = argv[++i];
            if (!strcmp(value, "arm"))
                opt->expect = EXPECT_ARM;
            else if (!strcmp(value, "panvk"))
                opt->expect = EXPECT_PANVK;
            else if (!strcmp(value, "llvmpipe"))
                opt->expect = EXPECT_LLVMPIPE;
            else if (!strcmp(value, "any"))
                opt->expect = EXPECT_ANY;
            else {
                usage(argv[0]);
                return -1;
            }
        } else if (!strcmp(argv[i], "--warmup") && i + 1 < argc) {
            opt->warmup = atoi(argv[++i]);
        } else if (!strcmp(argv[i], "--frames") && i + 1 < argc) {
            opt->frames = atoi(argv[++i]);
        } else if (!strcmp(argv[i], "--dispatches") && i + 1 < argc) {
            const char *value = argv[++i];
            char *end;
            unsigned long count = strtoul(value, &end, 10);
            if (end == value || *end || count == 0 || count > MAX_DISPATCHES) {
                usage(argv[0]);
                return -1;
            }
            opt->dispatches = (uint32_t)count;
        } else if (!strcmp(argv[i], "--list-memory")) {
            opt->list_memory = true;
        } else if (!strcmp(argv[i], "--memory-type") && i + 1 < argc) {
            const char *value = argv[++i];
            char *end;
            unsigned long index = strtoul(value, &end, 10);
            if (end == value || *end || index >= VK_MAX_MEMORY_TYPES) {
                usage(argv[0]);
                return -1;
            }
            opt->memory_type = (uint32_t)index;
        } else if (!strcmp(argv[i], "--timestamps") && i + 1 < argc) {
            const char *value = argv[++i];
            if (!strcmp(value, "broad"))
                opt->timestamps = TIMESTAMP_BROAD;
            else if (!strcmp(value, "compute"))
                opt->timestamps = TIMESTAMP_COMPUTE;
            else if (!strcmp(value, "per-dispatch"))
                opt->timestamps = TIMESTAMP_PER_DISPATCH;
            else if (!strcmp(value, "off"))
                opt->timestamps = TIMESTAMP_OFF;
            else {
                usage(argv[0]);
                return -1;
            }
        } else if (!strcmp(argv[i], "--barrier") && i + 1 < argc) {
            const char *value = argv[++i];
            if (!strcmp(value, "none"))
                opt->barrier = BARRIER_NONE;
            else if (!strcmp(value, "execution"))
                opt->barrier = BARRIER_EXECUTION;
            else if (!strcmp(value, "memory"))
                opt->barrier = BARRIER_MEMORY;
            else {
                usage(argv[0]);
                return -1;
            }
        } else if (!strcmp(argv[i], "--dump") && i + 1 < argc) {
            opt->dump = argv[++i];
        } else {
            usage(argv[0]);
            return -1;
        }
    }
    if (opt->warmup < 0 || opt->warmup > MAX_WARMUP || opt->frames < 1 ||
        opt->frames > MAX_FRAMES) {
        usage(argv[0]);
        return -1;
    }
#ifdef MMGA_COMPUTE_VECTOR_ADD
    if (opt->dispatches != 1)
        die("vector-add requires one dispatch per submit");
#endif
    return 0;
}

static VkInstance create_instance(uint32_t *instance_api)
{
    const uint32_t versions[] = {
        VK_API_VERSION_1_3, VK_API_VERSION_1_2, VK_API_VERSION_1_1};
    for (size_t i = 0; i < sizeof(versions) / sizeof(versions[0]); i++) {
        VkApplicationInfo app = {
            .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pApplicationName = "mmga-compute-perf",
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
                                      const struct options *opt,
                                      VkPhysicalDeviceProperties *props,
                                      VkPhysicalDeviceDriverProperties *driver)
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
    VkPhysicalDevice chosen = VK_NULL_HANDLE;
    for (uint32_t i = 0; i < count; i++) {
        VkPhysicalDeviceDriverProperties candidate_driver = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
        VkPhysicalDeviceProperties2 candidate_props = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
            .pNext = &candidate_driver,
        };
        vkGetPhysicalDeviceProperties2(devices[i], &candidate_props);
        int matches = 0;
        if (opt->expect == EXPECT_ARM)
            matches = candidate_driver.driverID == VK_DRIVER_ID_ARM_PROPRIETARY;
        else if (opt->expect == EXPECT_PANVK)
            matches = candidate_driver.driverID == VK_DRIVER_ID_MESA_PANVK;
        else if (opt->expect == EXPECT_LLVMPIPE)
            matches = candidate_driver.driverID == VK_DRIVER_ID_MESA_LLVMPIPE;
        else
            matches = strstr(candidate_props.properties.deviceName, "Mali") ||
                      strstr(candidate_props.properties.deviceName, "llvmpipe");
        if (matches && chosen == VK_NULL_HANDLE) {
            chosen = devices[i];
            *props = candidate_props.properties;
            *driver = candidate_driver;
        }
    }
    free(devices);
    if (chosen == VK_NULL_HANDLE)
        die("requested Vulkan driver not found");
    return chosen;
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    struct options opt;
    if (parse_args(argc, argv, &opt) != 0)
        return 2;
    printf("PERF-SHADER compute_recurrence.spv %s\n", compute_recurrence_spv_sha256);
    setvbuf(stdout, NULL, _IONBF, 0);
    const char *const timestamp_names[] = {
        [TIMESTAMP_BROAD] = "broad",
        [TIMESTAMP_COMPUTE] = "compute",
        [TIMESTAMP_PER_DISPATCH] = "per-dispatch",
        [TIMESTAMP_OFF] = "off",
    };
    const char *const barrier_names[] = {
        [BARRIER_NONE] = "none",
        [BARRIER_EXECUTION] = "execution",
        [BARRIER_MEMORY] = "memory",
    };
    bool timestamp_enabled = opt.timestamps != TIMESTAMP_OFF;
    bool per_dispatch_timestamps = opt.timestamps == TIMESTAMP_PER_DISPATCH;
    uint32_t queries_per_batch = per_dispatch_timestamps ? opt.dispatches + 1 : 2;

    double thermal_start = -1.0;
    double thermal_end = -1.0;
    char thermal_start_zone[64] = "none";
    char thermal_end_zone[64] = "none";
    read_max_thermal(&thermal_start, thermal_start_zone,
                     sizeof(thermal_start_zone));

    uint32_t instance_api = 0;
    VkInstance instance = create_instance(&instance_api);
    VkPhysicalDeviceProperties props;
    VkPhysicalDeviceDriverProperties driver = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
    VkPhysicalDevice physical =
        choose_device(instance, &opt, &props, &driver);

    if (opt.expect == EXPECT_ARM || opt.expect == EXPECT_PANVK) {
        if (props.vendorID != 0x13b5) {
            fprintf(stderr, "FAIL expected ARM vendor 0x13b5, got 0x%04x\n",
                    props.vendorID);
            return 1;
        }
    }
    printf("PERF-DEVICE name=\"%s\" vendor=0x%04x device=0x%08x "
           "api=%u.%u.%u driver_id=%d driver=\"%s\" driver_info=\"%s\"\n",
           props.deviceName, props.vendorID, props.deviceID,
           VK_API_VERSION_MAJOR(props.apiVersion),
           VK_API_VERSION_MINOR(props.apiVersion),
           VK_API_VERSION_PATCH(props.apiVersion), (int)driver.driverID,
           driver_name(driver.driverID), driver.driverInfo);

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
        if (!(families[i].queueFlags & VK_QUEUE_COMPUTE_BIT))
            continue;
        if (families[i].timestampValidBits > 0) {
            queue_family = i;
            break;
        }
        if (!timestamp_enabled && queue_family == UINT32_MAX)
            queue_family = i;
    }
    if (queue_family == UINT32_MAX)
        die(timestamp_enabled ? "no timestamp-capable compute queue" : "no compute queue");
    uint32_t timestamp_bits = families[queue_family].timestampValidBits;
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
    VkQueue queue;
    vkGetDeviceQueue(device, queue_family, 0, &queue);

    VkDeviceSize alignment = props.limits.minStorageBufferOffsetAlignment;
    VkDeviceSize stride = ((BUFFER_BYTES + alignment - 1) / alignment) * alignment;
    VkDeviceSize buffer_bytes = stride * (opt.dispatches - 1) + BUFFER_BYTES;
    if (BUFFER_BYTES > props.limits.maxStorageBufferRange)
        die("workload exceeds maxStorageBufferRange");
    VkBufferCreateInfo buffer_info = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = buffer_bytes,
        .usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT |
                 VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    VkBuffer buffer;
    vk_ok(vkCreateBuffer(device, &buffer_info, NULL, &buffer), "vkCreateBuffer");
    VkMemoryRequirements requirements;
    vkGetBufferMemoryRequirements(device, buffer, &requirements);
    VkPhysicalDeviceMemoryProperties memory_props;
    vkGetPhysicalDeviceMemoryProperties(physical, &memory_props);
    if (opt.list_memory) {
        for (uint32_t i = 0; i < memory_props.memoryHeapCount; i++)
            printf("PERF-HEAP index=%u flags=0x%x bytes=%" PRIu64 "\n", i,
                   memory_props.memoryHeaps[i].flags, memory_props.memoryHeaps[i].size);
        for (uint32_t i = 0; i < memory_props.memoryTypeCount; i++)
            printf("PERF-MEMORY index=%u heap=%u flags=0x%x storage_compatible=%u\n",
                   i, memory_props.memoryTypes[i].heapIndex,
                   memory_props.memoryTypes[i].propertyFlags,
                   (requirements.memoryTypeBits >> i) & 1u);
    }
    uint32_t memory_type = opt.memory_type;
    if (memory_type == UINT32_MAX)
        memory_type = find_memory_type(&memory_props, requirements.memoryTypeBits,
                                       VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT);
    if (memory_type >= memory_props.memoryTypeCount ||
        !(requirements.memoryTypeBits & (1u << memory_type)))
        die("requested storage memory type is unavailable");
    VkMemoryAllocateInfo allocate_info = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = requirements.size,
        .memoryTypeIndex = memory_type,
    };
    VkDeviceMemory memory;
    vk_ok(vkAllocateMemory(device, &allocate_info, NULL, &memory),
          "vkAllocateMemory");
    vk_ok(vkBindBufferMemory(device, buffer, memory, 0),
          "vkBindBufferMemory");
    VkBuffer staging = VK_NULL_HANDLE;
    VkDeviceMemory host_memory = memory;
    bool stage_io = !(memory_props.memoryTypes[memory_type].propertyFlags &
                      VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT);
#ifdef MMGA_COMPUTE_VECTOR_ADD
    /* Keep initialization and readback off CPU-uncached mappings for all
     * measured memory types. The copies happen outside the timed loop. */
    stage_io = true;
#endif
    if (stage_io) {
        buffer_info.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT;
        vk_ok(vkCreateBuffer(device, &buffer_info, NULL, &staging), "create staging buffer");
        vkGetBufferMemoryRequirements(device, staging, &requirements);
        uint32_t staging_type = find_memory_type(&memory_props, requirements.memoryTypeBits,
                                                 VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
                                                 VK_MEMORY_PROPERTY_HOST_CACHED_BIT);
        if (staging_type == UINT32_MAX)
            staging_type = find_memory_type(&memory_props, requirements.memoryTypeBits,
                                            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT);
        if (staging_type == UINT32_MAX)
            die("no host-visible memory for transfers");
        allocate_info.allocationSize = requirements.size;
        allocate_info.memoryTypeIndex = staging_type;
        vk_ok(vkAllocateMemory(device, &allocate_info, NULL, &host_memory),
              "allocate staging memory");
        vk_ok(vkBindBufferMemory(device, staging, host_memory, 0), "bind staging memory");
    }
    void *mapped = NULL;
    vk_ok(vkMapMemory(device, host_memory, 0, VK_WHOLE_SIZE, 0, &mapped),
          "vkMapMemory");

    VkDescriptorSetLayoutBinding binding = {
        .binding = 0,
        .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .descriptorCount = 1,
        .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT,
    };
    VkDescriptorSetLayoutCreateInfo layout_info = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = 1,
        .pBindings = &binding,
    };
    VkDescriptorSetLayout set_layout;
    vk_ok(vkCreateDescriptorSetLayout(device, &layout_info, NULL, &set_layout),
          "vkCreateDescriptorSetLayout");
    VkDescriptorPoolSize pool_size = {
        .type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .descriptorCount = opt.dispatches,
    };
    VkDescriptorPoolCreateInfo pool_info = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = opt.dispatches,
        .poolSizeCount = 1,
        .pPoolSizes = &pool_size,
    };
    VkDescriptorPool descriptor_pool;
    vk_ok(vkCreateDescriptorPool(device, &pool_info, NULL, &descriptor_pool),
          "vkCreateDescriptorPool");
    VkDescriptorSetLayout set_layouts[MAX_DISPATCHES];
    VkDescriptorSet descriptor_sets[MAX_DISPATCHES];
    for (uint32_t i = 0; i < opt.dispatches; i++)
        set_layouts[i] = set_layout;
    VkDescriptorSetAllocateInfo set_info = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
        .descriptorPool = descriptor_pool,
        .descriptorSetCount = opt.dispatches,
        .pSetLayouts = set_layouts,
    };
    vk_ok(vkAllocateDescriptorSets(device, &set_info, descriptor_sets),
          "vkAllocateDescriptorSets");
    VkDescriptorBufferInfo descriptor_buffer = {
        .buffer = buffer,
        .offset = 0,
        .range = BUFFER_BYTES,
    };
    VkWriteDescriptorSet write = {
        .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
        .dstBinding = 0,
        .descriptorCount = 1,
        .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .pBufferInfo = &descriptor_buffer,
    };
    for (uint32_t i = 0; i < opt.dispatches; i++) {
        descriptor_buffer.offset = i * stride;
        write.dstSet = descriptor_sets[i];
        vkUpdateDescriptorSets(device, 1, &write, 0, NULL);
    }

    VkShaderModuleCreateInfo shader_info = {
        .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = sizeof(compute_recurrence_spv),
        .pCode = compute_recurrence_spv,
    };
    VkShaderModule shader;
    vk_ok(vkCreateShaderModule(device, &shader_info, NULL, &shader),
          "vkCreateShaderModule");
    VkPipelineLayoutCreateInfo pipeline_layout_info = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = 1,
        .pSetLayouts = &set_layout,
    };
    VkPipelineLayout pipeline_layout;
    vk_ok(vkCreatePipelineLayout(device, &pipeline_layout_info, NULL,
                                 &pipeline_layout),
          "vkCreatePipelineLayout");
    VkComputePipelineCreateInfo pipeline_info = {
        .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
        .stage = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = VK_SHADER_STAGE_COMPUTE_BIT,
            .module = shader,
            .pName = "main",
        },
        .layout = pipeline_layout,
    };
    VkPipeline pipeline;
    vk_ok(vkCreateComputePipelines(device, VK_NULL_HANDLE, 1, &pipeline_info,
                                   NULL, &pipeline),
          "vkCreateComputePipelines");

    VkCommandPoolCreateInfo command_pool_info = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .queueFamilyIndex = queue_family,
    };
    VkCommandPool command_pool;
    vk_ok(vkCreateCommandPool(device, &command_pool_info, NULL, &command_pool),
          "vkCreateCommandPool");
    int command_count = opt.warmup + opt.frames;
    VkCommandBuffer *commands =
        malloc((size_t)command_count * sizeof(*commands));
    if (!commands)
        die("malloc command buffers");
    VkCommandBufferAllocateInfo command_alloc = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = command_pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = (uint32_t)command_count,
    };
    vk_ok(vkAllocateCommandBuffers(device, &command_alloc, commands),
          "vkAllocateCommandBuffers");

    VkQueryPoolCreateInfo query_info = {
        .sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
        .queryType = VK_QUERY_TYPE_TIMESTAMP,
        .queryCount = (uint32_t)opt.frames * queries_per_batch,
    };
    VkQueryPool query_pool = VK_NULL_HANDLE;
    if (timestamp_enabled)
        vk_ok(vkCreateQueryPool(device, &query_info, NULL, &query_pool),
              "vkCreateQueryPool");
    VkFenceCreateInfo fence_info = {
        .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    VkFence fence;
    vk_ok(vkCreateFence(device, &fence_info, NULL, &fence), "vkCreateFence");

    const VkMemoryBarrier shader_barrier = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_SHADER_READ_BIT,
    };
    uint32_t memory_barrier_count = opt.barrier == BARRIER_MEMORY ? 1 : 0;
    for (int i = 0; i < command_count; i++) {
        VkCommandBuffer command = commands[i];
        VkCommandBufferBeginInfo begin = {
            .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        };
        vk_ok(vkBeginCommandBuffer(command, &begin), "vkBeginCommandBuffer");
        bool measured = i >= opt.warmup;
        uint32_t query = measured ? (uint32_t)(i - opt.warmup) * queries_per_batch : 0;
        if (timestamp_enabled && i == opt.warmup)
            vkCmdResetQueryPool(command, query_pool, 0, query_info.queryCount);
        if (opt.timestamps == TIMESTAMP_BROAD && measured)
            vkCmdWriteTimestamp(command, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                                query_pool, query);
        vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
        vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_COMPUTE,
                                pipeline_layout, 0, 1, &descriptor_sets[0], 0, NULL);
        if ((opt.timestamps == TIMESTAMP_COMPUTE || per_dispatch_timestamps) && measured)
            vkCmdWriteTimestamp(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                                query_pool, query);
        vkCmdDispatch(command, DISPATCH_GROUPS, DISPATCH_ROWS, 1);
        for (uint32_t dispatch = 1; dispatch < opt.dispatches; dispatch++) {
            if (per_dispatch_timestamps && measured)
                vkCmdWriteTimestamp(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                                    query_pool, query + dispatch);
            if (opt.barrier != BARRIER_NONE)
                vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                                     VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0,
                                     memory_barrier_count, &shader_barrier, 0, NULL, 0, NULL);
            vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_COMPUTE,
                                    pipeline_layout, 0, 1,
                                    &descriptor_sets[dispatch], 0, NULL);
            vkCmdDispatch(command, DISPATCH_GROUPS, DISPATCH_ROWS, 1);
        }
        if (timestamp_enabled && measured) {
            VkPipelineStageFlagBits end_stage = opt.timestamps == TIMESTAMP_BROAD
                ? VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT : VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
            vkCmdWriteTimestamp(command, end_stage, query_pool, query + queries_per_batch - 1);
        }
        vk_ok(vkEndCommandBuffer(command), "vkEndCommandBuffer");
    }

    uint8_t *host_bytes = mapped;
    memset(host_bytes, 0, buffer_bytes);
    for (uint32_t dispatch = 0; dispatch < opt.dispatches; dispatch++)
        initialize_slice(host_bytes + dispatch * stride, dispatch);
    VkMappedMemoryRange flush_range = {
        .sType = VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,
        .memory = host_memory,
        .offset = 0,
        .size = VK_WHOLE_SIZE,
    };
    vk_ok(vkFlushMappedMemoryRanges(device, 1, &flush_range),
          "vkFlushMappedMemoryRanges input");
    for (uint32_t dispatch = 0; dispatch < opt.dispatches; dispatch++)
        verify_slice(host_bytes + dispatch * stride, dispatch, false);
    uint64_t input_hash = hash_bytes(host_bytes, buffer_bytes);
    printf("PERF-INPUT seed=0x%08x words=%u hash=0x%016" PRIx64 " verified=1\n",
           INPUT_SEED, INVOCATIONS * opt.dispatches, input_hash);
    if (staging)
        copy_storage(device, queue, command_pool, fence, buffer, staging, buffer_bytes, true);

    uint64_t *gpu_ns = timestamp_enabled ? calloc((size_t)opt.frames, sizeof(*gpu_ns)) : NULL;
    uint64_t *submit_ns = calloc((size_t)opt.frames, sizeof(*submit_ns));
    uint64_t *wait_ns = calloc((size_t)opt.frames, sizeof(*wait_ns));
    uint64_t *wall_ns = calloc((size_t)opt.frames, sizeof(*wall_ns));
    if ((timestamp_enabled && !gpu_ns) || !submit_ns || !wait_ns || !wall_ns)
        die("calloc timing samples");

    for (int i = 0; i < command_count; i++) {
        VkSubmitInfo submit = {
            .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .commandBufferCount = 1,
            .pCommandBuffers = &commands[i],
        };
        int64_t start = now_ns();
        vk_ok(vkQueueSubmit(queue, 1, &submit, fence), "vkQueueSubmit");
        int64_t submitted = now_ns();
        vk_ok(vkWaitForFences(device, 1, &fence, VK_TRUE,
                              UINT64_C(30) * 1000 * 1000 * 1000),
              "vkWaitForFences");
        int64_t finished = now_ns();
        vk_ok(vkResetFences(device, 1, &fence), "vkResetFences");
        if (i >= opt.warmup) {
            int frame = i - opt.warmup;
            submit_ns[frame] = (uint64_t)(submitted - start);
            wait_ns[frame] = (uint64_t)(finished - submitted);
            wall_ns[frame] = (uint64_t)(finished - start);
        }
    }

    double period = props.limits.timestampPeriod;
    if (timestamp_enabled) {
        if (!(period > 0.0))
            die("invalid timestamp period");
        uint64_t *ticks = calloc(query_info.queryCount, sizeof(*ticks));
        if (!ticks)
            die("calloc timestamp results");
        vk_ok(vkGetQueryPoolResults(device, query_pool, 0,
                                    query_info.queryCount,
                                    query_info.queryCount * sizeof(*ticks),
                                    ticks, sizeof(*ticks), VK_QUERY_RESULT_64_BIT),
              "vkGetQueryPoolResults");
        uint64_t mask = timestamp_bits >= 64
                            ? UINT64_MAX
                            : ((UINT64_C(1) << timestamp_bits) - 1);
        for (int frame = 0; frame < opt.frames; frame++) {
            uint32_t first_query = (uint32_t)frame * queries_per_batch;
            uint32_t last_query = first_query + queries_per_batch - 1;
            uint64_t delta = (ticks[last_query] - ticks[first_query]) & mask;
            gpu_ns[frame] = (uint64_t)((double)delta * period + 0.5);
        }
        free(ticks);
    }
    for (int frame = 0; frame < opt.frames; frame++) {
        printf("PERF-FRAME %d", frame);
        if (timestamp_enabled)
            printf(" gpu_ns=%" PRIu64, gpu_ns[frame]);
        printf(" submit_ns=%" PRIu64 " wall_ns=%" PRIu64 " wait_ns=%" PRIu64 "\n",
               submit_ns[frame], wall_ns[frame], wait_ns[frame]);
    }

    if (staging)
        copy_storage(device, queue, command_pool, fence, buffer, staging, buffer_bytes, false);
    vk_ok(vkInvalidateMappedMemoryRanges(device, 1, &flush_range),
          "vkInvalidateMappedMemoryRanges output");
    for (uint32_t dispatch = 0; dispatch < opt.dispatches; dispatch++)
        verify_slice(host_bytes + dispatch * stride, dispatch, true);
    uint64_t output_hash = hash_bytes(host_bytes, buffer_bytes);
    uint32_t last_word;
    memcpy(&last_word, host_bytes + buffer_bytes - sizeof(last_word), sizeof(last_word));
    printf("PERF-OUTPUT verified=1 outputs=%u hash=0x%016" PRIx64
           " last=0x%08x\n",
           LANES * opt.dispatches, output_hash, last_word);
    if (opt.dump) {
        FILE *dump = fopen(opt.dump, "wb");
        if (!dump)
            die("fopen dump");
        if (fwrite(host_bytes, 1, buffer_bytes, dump) != buffer_bytes)
            die("fwrite dump");
        fclose(dump);
    }

    if (timestamp_enabled)
        print_stats("gpu_ns", gpu_ns, opt.frames);
    print_stats("submit_ns", submit_ns, opt.frames);
    print_stats("wait_ns", wait_ns, opt.frames);
    print_stats("wall_ns", wall_ns, opt.frames);
    printf("PERF-CONFIG warmup=%d frames=%d dispatch=%ux%ux1 local=%u "
           "invocations=%u outputs=%u steps=%u buffer_bytes=%" PRIu64 " "
           "timestamp_bits=%u timestamp_period_ns=%.6f timestamps=%s queue_family=%u "
           "dispatches_per_submit=%u memory_type=%u staged=%u barrier=%s queries_per_batch=%u\n",
           opt.warmup, opt.frames, DISPATCH_GROUPS, DISPATCH_ROWS, LOCAL_SIZE, INVOCATIONS,
           LANES, RECURRENCE_STEPS, buffer_bytes, timestamp_bits, period,
           timestamp_names[opt.timestamps], queue_family, opt.dispatches, memory_type,
           staging != VK_NULL_HANDLE, barrier_names[opt.barrier],
           timestamp_enabled ? queries_per_batch : 0);
#ifdef MMGA_COMPUTE_VECTOR_ADD
    printf("PERF-WORKLOAD vector-add\n");
#endif
#ifdef MMGA_COMPUTE_NONLINEAR
    printf("PERF-RECURRENCE xor-shift13\n");
#endif
#ifdef MMGA_COMPUTE_UNROLL8
    printf("PERF-UNROLL 8\n");
#endif
    int affinity_cpu = sched_getcpu();
    printf("PERF-AFFINITY cpu=%d instance_api=%u.%u.%u\n", affinity_cpu,
           VK_API_VERSION_MAJOR(instance_api),
           VK_API_VERSION_MINOR(instance_api),
           VK_API_VERSION_PATCH(instance_api));
    read_max_thermal(&thermal_end, thermal_end_zone, sizeof(thermal_end_zone));
    printf("PERF-THERMAL start_c=%.1f start_zone=\"%s\" end_c=%.1f "
           "end_zone=\"%s\"\n",
           thermal_start, thermal_start_zone, thermal_end, thermal_end_zone);
    printf("PERF-PASS\n");

    free(gpu_ns);
    free(submit_ns);
    free(wait_ns);
    free(wall_ns);
    free(commands);
    vkUnmapMemory(device, host_memory);
    vkDestroyFence(device, fence, NULL);
    if (timestamp_enabled)
        vkDestroyQueryPool(device, query_pool, NULL);
    vkDestroyCommandPool(device, command_pool, NULL);
    vkDestroyPipeline(device, pipeline, NULL);
    vkDestroyPipelineLayout(device, pipeline_layout, NULL);
    vkDestroyShaderModule(device, shader, NULL);
    vkDestroyDescriptorPool(device, descriptor_pool, NULL);
    vkDestroyDescriptorSetLayout(device, set_layout, NULL);
    vkDestroyBuffer(device, buffer, NULL);
    vkFreeMemory(device, memory, NULL);
    if (staging) {
        vkDestroyBuffer(device, staging, NULL);
        vkFreeMemory(device, host_memory, NULL);
    }
    vkDestroyDevice(device, NULL);
    vkDestroyInstance(instance, NULL);
    return 0;
}
