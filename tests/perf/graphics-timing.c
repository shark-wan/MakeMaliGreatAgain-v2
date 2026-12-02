/*
 * Fixed offscreen Vulkan graphics A/B probe.
 *
 * The vertex and fragment SPIR-V modules are compiled once and embedded in
 * both the glibc and Android binaries. The workload is one full-screen triangle
 * into a 320x180 R8G8B8A8_UINT color attachment, followed by an image copy and
 * byte-exact host validation. GPU timestamps are split into render and copy
 * intervals; queue submit and fence wall times are kept separate. GPU devfreq
 * values are sampled read-only before submit and after fence completion.
 *
 * Build: scripts/build-compute-perf.sh
 * Usage: graphics-timing [--expect arm|panvk|llvmpipe|any] [--warmup N]
 *                        [--frames N] [--dump PATH] [--no-timestamps]
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <sched.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <vulkan/vulkan.h>
#include "graphics_pattern.vert.spv.h"
#include "graphics_pattern.frag.spv.h"

#define IMAGE_WIDTH 320u
#define IMAGE_HEIGHT 180u
#define IMAGE_BYTES (IMAGE_WIDTH * IMAGE_HEIGHT * 4u)
#define MAX_FRAMES 10000
#define MAX_WARMUP 10000
#define FREQ_NODES_MAX 32
#define FREQ_STRING_MAX 128

enum expected_driver { EXPECT_ANY, EXPECT_ARM, EXPECT_PANVK, EXPECT_LLVMPIPE };

struct options {
    enum expected_driver expect;
    int warmup;
    int frames;
    const char *dump;
    bool timestamps;
};

struct freq_node {
    char name[FREQ_STRING_MAX];
    char path[PATH_MAX];
};

struct clock_sample {
    int64_t mono_ns;
    int64_t raw_ns;
    int64_t boot_ns;
    int64_t real_ns;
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

static int64_t clock_ns_or_neg(clockid_t id)
{
    struct timespec ts;
    if (clock_gettime(id, &ts) != 0)
        return -1;
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static struct clock_sample sample_clocks(void)
{
    struct clock_sample sample = {
        .mono_ns = clock_ns_or_neg(CLOCK_MONOTONIC),
        .raw_ns = clock_ns_or_neg(CLOCK_MONOTONIC_RAW),
        .boot_ns = clock_ns_or_neg(CLOCK_BOOTTIME),
        .real_ns = clock_ns_or_neg(CLOCK_REALTIME),
    };
    return sample;
}

static void print_clocks(const char *phase)
{
    struct clock_sample s = sample_clocks();
    printf("PERF-CLOCK phase=%s mono_ns=%" PRId64 " raw_ns=%" PRId64
           " boot_ns=%" PRId64 " real_ns=%" PRId64 "\n",
           phase, s.mono_ns, s.raw_ns, s.boot_ns, s.real_ns);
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

static int read_u64_file(const char *path, uint64_t *value)
{
    FILE *file = fopen(path, "r");
    unsigned long long parsed = 0;
    if (!file)
        return -1;
    if (fscanf(file, "%llu", &parsed) != 1) {
        fclose(file);
        return -1;
    }
    fclose(file);
    *value = (uint64_t)parsed;
    return 0;
}

static void read_text_file(const char *path, char *out, size_t out_len)
{
    FILE *file = fopen(path, "r");
    out[0] = '\0';
    if (!file)
        return;
    if (fgets(out, (int)out_len, file))
        out[strcspn(out, "\r\n")] = '\0';
    fclose(file);
}

static int cmp_freq_node(const void *a, const void *b)
{
    const struct freq_node *an = a;
    const struct freq_node *bn = b;
    return strcmp(an->name, bn->name);
}

static int discover_gpu_freq_nodes(struct freq_node *nodes, int max_nodes)
{
    DIR *dir = opendir("/sys/class/devfreq");
    int count = 0;
    struct dirent *entry;
    if (!dir)
        return 0;
    while ((entry = readdir(dir)) != NULL && count < max_nodes) {
        char name_path[PATH_MAX];
        char cur_path[PATH_MAX];
        uint64_t ignored;
        if (entry->d_name[0] == '.')
            continue;
        int path_len = snprintf(nodes[count].path, sizeof(nodes[count].path),
                                "/sys/class/devfreq/%s", entry->d_name);
        int name_path_len = snprintf(name_path, sizeof(name_path), "%s/name",
                                     nodes[count].path);
        int cur_path_len = snprintf(cur_path, sizeof(cur_path), "%s/cur_freq",
                                    nodes[count].path);
        int entry_name_len = snprintf(nodes[count].name,
                                      sizeof(nodes[count].name), "%s",
                                      entry->d_name);
        if (path_len < 0 || (size_t)path_len >= sizeof(nodes[count].path) ||
            name_path_len < 0 || (size_t)name_path_len >= sizeof(name_path) ||
            cur_path_len < 0 || (size_t)cur_path_len >= sizeof(cur_path) ||
            entry_name_len < 0 ||
            (size_t)entry_name_len >= sizeof(nodes[count].name))
            continue;
        read_text_file(name_path, nodes[count].name,
                       sizeof(nodes[count].name));
        /* Skip class entries with no readable current frequency probe. */
        if (read_u64_file(cur_path, &ignored) != 0)
            continue;
        count++;
    }
    closedir(dir);
    qsort(nodes, (size_t)count, sizeof(*nodes), cmp_freq_node);
    return count;
}

static void print_gpu_freq_nodes(const struct freq_node *nodes, int count,
                                 const char *phase, int frame)
{
    for (int i = 0; i < count; i++) {
        char min_path[PATH_MAX];
        char max_path[PATH_MAX];
        char gov_path[PATH_MAX];
        char governor[64];
        uint64_t cur = 0;
        uint64_t min_hz = 0;
        uint64_t max_hz = 0;
        char cur_path[PATH_MAX];
        snprintf(cur_path, sizeof(cur_path), "%s/cur_freq", nodes[i].path);
        snprintf(min_path, sizeof(min_path), "%s/min_freq", nodes[i].path);
        snprintf(max_path, sizeof(max_path), "%s/max_freq", nodes[i].path);
        snprintf(gov_path, sizeof(gov_path), "%s/governor", nodes[i].path);
        (void)read_u64_file(cur_path, &cur);
        (void)read_u64_file(min_path, &min_hz);
        (void)read_u64_file(max_path, &max_hz);
        read_text_file(gov_path, governor, sizeof(governor));
        printf("PERF-GPU-FREQ phase=%s frame=%d node=\"%s\" cur_hz=%" PRIu64
               " min_hz=%" PRIu64 " max_hz=%" PRIu64 " governor=\"%s\"\n",
               phase, frame, nodes[i].name, cur, min_hz, max_hz, governor);
    }
    if (count == 0)
        printf("PERF-GPU-FREQ phase=%s frame=%d node=\"none\" cur_hz=0 "
               "min_hz=0 max_hz=0 governor=\"\"\n",
               phase, frame);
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

static void expected_pixel(uint32_t frame, uint32_t x, uint32_t y,
                           uint8_t out[4])
{
    out[0] = (uint8_t)((x + y * IMAGE_WIDTH + frame * 17u) & 255u);
    out[1] = (uint8_t)((((x >> 3u) + (y >> 3u) + frame) & 1u) * 255u);
    out[2] = (uint8_t)((x ^ y ^ frame) & 255u);
    out[3] = 255u;
}

static uint64_t validate_frame(const uint8_t *data, uint32_t frame)
{
    for (uint32_t y = 0; y < IMAGE_HEIGHT; y++) {
        for (uint32_t x = 0; x < IMAGE_WIDTH; x++) {
            uint8_t expected[4];
            const size_t offset = ((size_t)y * IMAGE_WIDTH + x) * 4u;
            expected_pixel(frame, x, y, expected);
            if (memcmp(data + offset, expected, 4) != 0) {
                fprintf(stderr,
                        "FAIL frame=%u pixel=(%u,%u) got=%02x%02x%02x%02x "
                        "expected=%02x%02x%02x%02x\n",
                        frame, x, y,
                        data[offset], data[offset + 1], data[offset + 2],
                        data[offset + 3], expected[0], expected[1],
                        expected[2], expected[3]);
                exit(1);
            }
        }
    }
    return hash_bytes(data, IMAGE_BYTES);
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
            "[--frames N] [--dump PATH] [--no-timestamps]\n",
            program);
}

static int parse_args(int argc, char **argv, struct options *opt)
{
    opt->expect = EXPECT_ANY;
    opt->warmup = 10;
    opt->frames = 60;
    opt->dump = NULL;
    opt->timestamps = true;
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
        } else if (!strcmp(argv[i], "--dump") && i + 1 < argc) {
            opt->dump = argv[++i];
        } else if (!strcmp(argv[i], "--no-timestamps")) {
            opt->timestamps = false;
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
    return 0;
}

static VkInstance create_instance(uint32_t *instance_api)
{
    const uint32_t versions[] = {
        VK_API_VERSION_1_3, VK_API_VERSION_1_2, VK_API_VERSION_1_1};
    for (size_t i = 0; i < sizeof(versions) / sizeof(versions[0]); i++) {
        VkApplicationInfo app = {
            .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
            .pApplicationName = "mmga-graphics-perf",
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

static uint32_t find_memory_type(VkPhysicalDevice physical,
                                 uint32_t type_bits,
                                 VkMemoryPropertyFlags required)
{
    VkPhysicalDeviceMemoryProperties props;
    vkGetPhysicalDeviceMemoryProperties(physical, &props);
    for (uint32_t i = 0; i < props.memoryTypeCount; i++) {
        if ((type_bits & (UINT32_C(1) << i)) &&
            (props.memoryTypes[i].propertyFlags & required) == required)
            return i;
    }
    die("no suitable Vulkan memory type");
    return UINT32_MAX;
}

int main(int argc, char **argv)
{
    struct options opt;
    if (parse_args(argc, argv, &opt) != 0)
        return 2;
    printf("PERF-SHADER graphics_pattern.vert.spv %s\n", graphics_pattern_vert_spv_sha256);
    printf("PERF-SHADER graphics_pattern.frag.spv %s\n", graphics_pattern_frag_spv_sha256);
    setvbuf(stdout, NULL, _IONBF, 0);

    struct freq_node freq_nodes[FREQ_NODES_MAX];
    int freq_count = discover_gpu_freq_nodes(freq_nodes, FREQ_NODES_MAX);
    print_clocks("start");
    print_gpu_freq_nodes(freq_nodes, freq_count, "probe_start", -1);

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
    VkPhysicalDevice physical = choose_device(instance, &opt, &props, &driver);

    if (opt.expect == EXPECT_ARM || opt.expect == EXPECT_PANVK) {
        if (props.vendorID != 0x13b5) {
            fprintf(stderr, "FAIL expected ARM vendor 0x13b5, got 0x%04x\n",
                    props.vendorID);
            return 1;
        }
    }
    printf("PERF-GRAPHICS-DEVICE name=\"%s\" vendor=0x%04x device=0x%08x "
           "api=%u.%u.%u driver_id=%d driver=\"%s\" driver_info=\"%s\"\n",
           props.deviceName, props.vendorID, props.deviceID,
           VK_API_VERSION_MAJOR(props.apiVersion),
           VK_API_VERSION_MINOR(props.apiVersion),
           VK_API_VERSION_PATCH(props.apiVersion), (int)driver.driverID,
           driver_name(driver.driverID), driver.driverInfo);

    if (props.limits.maxImageDimension2D < IMAGE_WIDTH ||
        props.limits.maxImageDimension2D < IMAGE_HEIGHT)
        die("fixed image extent exceeds maxImageDimension2D");
    if (props.limits.maxPushConstantsSize < 8)
        die("push constant limit below 8 bytes");

    VkFormatProperties format_props;
    vkGetPhysicalDeviceFormatProperties(physical,
                                        VK_FORMAT_R8G8B8A8_UINT,
                                        &format_props);
    const VkFormatFeatureFlags required_format_features =
        VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT |
        VK_FORMAT_FEATURE_TRANSFER_SRC_BIT;
    if ((format_props.optimalTilingFeatures & required_format_features) !=
        required_format_features) {
        fprintf(stderr,
                "FAIL R8G8B8A8_UINT optimal features=0x%08x required=0x%08x\n",
                format_props.optimalTilingFeatures,
                required_format_features);
        return 1;
    }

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
        if ((families[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) &&
            families[i].timestampValidBits > 0 && queue_family == UINT32_MAX)
            queue_family = i;
    }
    if (queue_family == UINT32_MAX)
        die("no timestamp-capable graphics queue");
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

    VkImageCreateInfo image_info = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = VK_IMAGE_TYPE_2D,
        .format = VK_FORMAT_R8G8B8A8_UINT,
        .extent = {.width = IMAGE_WIDTH, .height = IMAGE_HEIGHT, .depth = 1},
        .mipLevels = 1,
        .arrayLayers = 1,
        .samples = VK_SAMPLE_COUNT_1_BIT,
        .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT |
                 VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    VkImage image;
    vk_ok(vkCreateImage(device, &image_info, NULL, &image), "vkCreateImage");
    VkMemoryRequirements image_requirements;
    vkGetImageMemoryRequirements(device, image, &image_requirements);
    VkMemoryAllocateInfo image_allocate = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = image_requirements.size,
        .memoryTypeIndex = find_memory_type(
            physical, image_requirements.memoryTypeBits,
            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT),
    };
    VkDeviceMemory image_memory;
    vk_ok(vkAllocateMemory(device, &image_allocate, NULL, &image_memory),
          "vkAllocateMemory image");
    vk_ok(vkBindImageMemory(device, image, image_memory, 0),
          "vkBindImageMemory");

    VkImageViewCreateInfo view_info = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image,
        .viewType = VK_IMAGE_VIEW_TYPE_2D,
        .format = VK_FORMAT_R8G8B8A8_UINT,
        .subresourceRange = {
            .aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
            .baseMipLevel = 0,
            .levelCount = 1,
            .baseArrayLayer = 0,
            .layerCount = 1,
        },
    };
    VkImageView image_view;
    vk_ok(vkCreateImageView(device, &view_info, NULL, &image_view),
          "vkCreateImageView");

    VkBufferCreateInfo readback_info = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = IMAGE_BYTES,
        .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    VkBuffer readback_buffer;
    vk_ok(vkCreateBuffer(device, &readback_info, NULL, &readback_buffer),
          "vkCreateBuffer readback");
    VkMemoryRequirements buffer_requirements;
    vkGetBufferMemoryRequirements(device, readback_buffer, &buffer_requirements);
    const uint32_t readback_memory_type = find_memory_type(
        physical, buffer_requirements.memoryTypeBits,
        VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT);
    VkPhysicalDeviceMemoryProperties memory_props;
    vkGetPhysicalDeviceMemoryProperties(physical, &memory_props);
    const bool readback_coherent =
        (memory_props.memoryTypes[readback_memory_type].propertyFlags &
         VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) != 0;
    VkMemoryAllocateInfo readback_allocate = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = buffer_requirements.size,
        .memoryTypeIndex = readback_memory_type,
    };
    VkDeviceMemory readback_memory;
    vk_ok(vkAllocateMemory(device, &readback_allocate, NULL, &readback_memory),
          "vkAllocateMemory readback");
    vk_ok(vkBindBufferMemory(device, readback_buffer, readback_memory, 0),
          "vkBindBufferMemory");

    VkRenderPass render_pass;
    {
        VkAttachmentDescription attachment = {
            .format = VK_FORMAT_R8G8B8A8_UINT,
            .samples = VK_SAMPLE_COUNT_1_BIT,
            .loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR,
            .storeOp = VK_ATTACHMENT_STORE_OP_STORE,
            .stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE,
            .stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
            .initialLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .finalLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        };
        VkAttachmentReference color_ref = {
            .attachment = 0,
            .layout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        };
        VkSubpassDescription subpass = {
            .pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS,
            .colorAttachmentCount = 1,
            .pColorAttachments = &color_ref,
        };
        VkSubpassDependency dependencies[2] = {
            {
                .srcSubpass = VK_SUBPASS_EXTERNAL,
                .dstSubpass = 0,
                .srcStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                .dstStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                .dstAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            },
            {
                .srcSubpass = 0,
                .dstSubpass = VK_SUBPASS_EXTERNAL,
                .srcStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                .dstStageMask = VK_PIPELINE_STAGE_TRANSFER_BIT,
                .srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
                .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
            },
        };
        VkRenderPassCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO,
            .attachmentCount = 1,
            .pAttachments = &attachment,
            .subpassCount = 1,
            .pSubpasses = &subpass,
            .dependencyCount = 2,
            .pDependencies = dependencies,
        };
        vk_ok(vkCreateRenderPass(device, &info, NULL, &render_pass),
              "vkCreateRenderPass");
    }

    VkShaderModule vertex_shader;
    {
        VkShaderModuleCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
            .codeSize = sizeof(graphics_pattern_vert_spv),
            .pCode = graphics_pattern_vert_spv,
        };
        vk_ok(vkCreateShaderModule(device, &info, NULL, &vertex_shader),
              "vkCreateShaderModule vertex");
    }
    VkShaderModule fragment_shader;
    {
        VkShaderModuleCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
            .codeSize = sizeof(graphics_pattern_frag_spv),
            .pCode = graphics_pattern_frag_spv,
        };
        vk_ok(vkCreateShaderModule(device, &info, NULL, &fragment_shader),
              "vkCreateShaderModule fragment");
    }

    VkPushConstantRange push_range = {
        .stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT,
        .offset = 0,
        .size = 8,
    };
    VkPipelineLayoutCreateInfo layout_info = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .pushConstantRangeCount = 1,
        .pPushConstantRanges = &push_range,
    };
    VkPipelineLayout pipeline_layout;
    vk_ok(vkCreatePipelineLayout(device, &layout_info, NULL, &pipeline_layout),
          "vkCreatePipelineLayout");

    VkPipeline pipeline;
    {
        VkPipelineShaderStageCreateInfo stages[2] = {
            {
                .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                .stage = VK_SHADER_STAGE_VERTEX_BIT,
                .module = vertex_shader,
                .pName = "main",
            },
            {
                .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                .stage = VK_SHADER_STAGE_FRAGMENT_BIT,
                .module = fragment_shader,
                .pName = "main",
            },
        };
        VkPipelineVertexInputStateCreateInfo vertex_input = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        };
        VkPipelineInputAssemblyStateCreateInfo input_assembly = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
            .topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
        };
        VkViewport viewport = {
            .x = 0.0f,
            .y = 0.0f,
            .width = (float)IMAGE_WIDTH,
            .height = (float)IMAGE_HEIGHT,
            .minDepth = 0.0f,
            .maxDepth = 1.0f,
        };
        VkRect2D scissor = {
            .extent = {.width = IMAGE_WIDTH, .height = IMAGE_HEIGHT},
        };
        VkPipelineViewportStateCreateInfo viewport_state = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO,
            .viewportCount = 1,
            .pViewports = &viewport,
            .scissorCount = 1,
            .pScissors = &scissor,
        };
        VkPipelineRasterizationStateCreateInfo rasterization = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
            .polygonMode = VK_POLYGON_MODE_FILL,
            .cullMode = VK_CULL_MODE_NONE,
            .frontFace = VK_FRONT_FACE_COUNTER_CLOCKWISE,
            .lineWidth = 1.0f,
        };
        VkPipelineMultisampleStateCreateInfo multisample = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
            .rasterizationSamples = VK_SAMPLE_COUNT_1_BIT,
        };
        VkPipelineColorBlendAttachmentState blend_attachment = {
            .blendEnable = VK_FALSE,
            .colorWriteMask = VK_COLOR_COMPONENT_R_BIT |
                              VK_COLOR_COMPONENT_G_BIT |
                              VK_COLOR_COMPONENT_B_BIT |
                              VK_COLOR_COMPONENT_A_BIT,
        };
        VkPipelineColorBlendStateCreateInfo color_blend = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
            .attachmentCount = 1,
            .pAttachments = &blend_attachment,
        };
        VkGraphicsPipelineCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .stageCount = 2,
            .pStages = stages,
            .pVertexInputState = &vertex_input,
            .pInputAssemblyState = &input_assembly,
            .pViewportState = &viewport_state,
            .pRasterizationState = &rasterization,
            .pMultisampleState = &multisample,
            .pColorBlendState = &color_blend,
            .layout = pipeline_layout,
            .renderPass = render_pass,
            .subpass = 0,
        };
        vk_ok(vkCreateGraphicsPipelines(device, VK_NULL_HANDLE, 1, &info, NULL,
                                       &pipeline),
              "vkCreateGraphicsPipelines");
    }

    VkFramebuffer framebuffer;
    {
        VkFramebufferCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
            .renderPass = render_pass,
            .attachmentCount = 1,
            .pAttachments = &image_view,
            .width = IMAGE_WIDTH,
            .height = IMAGE_HEIGHT,
            .layers = 1,
        };
        vk_ok(vkCreateFramebuffer(device, &info, NULL, &framebuffer),
              "vkCreateFramebuffer");
    }

    VkQueryPool query_pool = VK_NULL_HANDLE;
    if (opt.timestamps) {
        VkQueryPoolCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
            .queryType = VK_QUERY_TYPE_TIMESTAMP,
            .queryCount = (uint32_t)(opt.warmup + opt.frames) * 3u,
        };
        vk_ok(vkCreateQueryPool(device, &info, NULL, &query_pool),
              "vkCreateQueryPool");
    }

    VkCommandPool command_pool;
    {
        VkCommandPoolCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
            .queueFamilyIndex = queue_family,
        };
        vk_ok(vkCreateCommandPool(device, &info, NULL, &command_pool),
              "vkCreateCommandPool");
    }

    const int total_frames = opt.warmup + opt.frames;
    VkCommandBuffer *commands = calloc((size_t)total_frames,
                                       sizeof(*commands));
    if (!commands)
        die("calloc command buffers");
    VkCommandBufferAllocateInfo command_allocate = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = command_pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = (uint32_t)total_frames,
    };
    vk_ok(vkAllocateCommandBuffers(device, &command_allocate, commands),
          "vkAllocateCommandBuffers");

    VkFence fence;
    {
        VkFenceCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
        };
        vk_ok(vkCreateFence(device, &info, NULL, &fence), "vkCreateFence");
    }

    void *mapped = NULL;
    vk_ok(vkMapMemory(device, readback_memory, 0, IMAGE_BYTES, 0, &mapped),
          "vkMapMemory readback");
    uint8_t *pixels = mapped;

    FILE *dump = NULL;
    if (opt.dump) {
        dump = fopen(opt.dump, "wb");
        if (!dump)
            die("fopen dump");
    }

    uint64_t *render_ns = calloc((size_t)opt.frames, sizeof(*render_ns));
    uint64_t *copy_ns = calloc((size_t)opt.frames, sizeof(*copy_ns));
    uint64_t *gpu_ns = calloc((size_t)opt.frames, sizeof(*gpu_ns));
    uint64_t *submit_ns = calloc((size_t)opt.frames, sizeof(*submit_ns));
    uint64_t *wall_ns = calloc((size_t)opt.frames, sizeof(*wall_ns));
    if (!render_ns || !copy_ns || !gpu_ns || !submit_ns || !wall_ns)
        die("calloc timing results");
    const uint64_t mask = timestamp_bits >= 64
                              ? UINT64_MAX
                              : ((UINT64_C(1) << timestamp_bits) - 1);
    const double period = props.limits.timestampPeriod > 0.0f
                              ? (double)props.limits.timestampPeriod
                              : 1.0;
    uint64_t aggregate_hash = UINT64_C(1469598103934665603);

    for (int i = 0; i < total_frames; i++) {
        VkCommandBuffer command = commands[i];
        VkCommandBufferBeginInfo begin = {
            .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        };
        vk_ok(vkBeginCommandBuffer(command, &begin), "vkBeginCommandBuffer");
        if (query_pool)
            vkCmdResetQueryPool(command, query_pool, (uint32_t)i * 3u, 3);

        VkImageMemoryBarrier to_color = {
            .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .oldLayout = i == 0 ? VK_IMAGE_LAYOUT_UNDEFINED
                                : VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .newLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .srcAccessMask = i == 0 ? 0 : VK_ACCESS_TRANSFER_READ_BIT,
            .dstAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresourceRange = {
                .aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
                .baseMipLevel = 0,
                .levelCount = 1,
                .baseArrayLayer = 0,
                .layerCount = 1,
            },
        };
        vkCmdPipelineBarrier(
            command,
            i == 0 ? VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT
                   : VK_PIPELINE_STAGE_TRANSFER_BIT,
            VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, 0, 0, NULL, 0, NULL,
            1, &to_color);
        if (query_pool)
            vkCmdWriteTimestamp(command, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                                query_pool, (uint32_t)i * 3u);

        VkClearValue clear;
        memset(&clear, 0, sizeof(clear));
        clear.color.uint32[3] = 255;
        VkRenderPassBeginInfo render_begin = {
            .sType = VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO,
            .renderPass = render_pass,
            .framebuffer = framebuffer,
            .renderArea = {
                .offset = {.x = 0, .y = 0},
                .extent = {.width = IMAGE_WIDTH, .height = IMAGE_HEIGHT},
            },
            .clearValueCount = 1,
            .pClearValues = &clear,
        };
        vkCmdBeginRenderPass(command, &render_begin, VK_SUBPASS_CONTENTS_INLINE);
        vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
        struct {
            uint32_t frame;
            uint32_t width;
        } push = {.frame = (uint32_t)i, .width = IMAGE_WIDTH};
        vkCmdPushConstants(command, pipeline_layout,
                           VK_SHADER_STAGE_FRAGMENT_BIT, 0, sizeof(push), &push);
        vkCmdDraw(command, 3, 1, 0, 0);
        vkCmdEndRenderPass(command);

        VkImageMemoryBarrier to_transfer = {
            .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .oldLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresourceRange = {
                .aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
                .baseMipLevel = 0,
                .levelCount = 1,
                .baseArrayLayer = 0,
                .layerCount = 1,
            },
        };
        vkCmdPipelineBarrier(command,
                             VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                             VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0,
                             NULL, 1, &to_transfer);
        if (query_pool)
            vkCmdWriteTimestamp(command, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                                query_pool, (uint32_t)i * 3u + 1u);

        VkBufferImageCopy copy = {
            .bufferOffset = 0,
            .bufferRowLength = 0,
            .bufferImageHeight = 0,
            .imageSubresource = {
                .aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
                .mipLevel = 0,
                .baseArrayLayer = 0,
                .layerCount = 1,
            },
            .imageOffset = {.x = 0, .y = 0, .z = 0},
            .imageExtent = {.width = IMAGE_WIDTH, .height = IMAGE_HEIGHT,
                            .depth = 1},
        };
        vkCmdCopyImageToBuffer(command, image,
                               VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                               readback_buffer, 1, &copy);
        VkBufferMemoryBarrier host_barrier = {
            .sType = VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER,
            .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask = VK_ACCESS_HOST_READ_BIT,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .buffer = readback_buffer,
            .offset = 0,
            .size = IMAGE_BYTES,
        };
        vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_TRANSFER_BIT,
                             VK_PIPELINE_STAGE_HOST_BIT, 0, 0, NULL, 1,
                             &host_barrier, 0, NULL);
        if (query_pool)
            vkCmdWriteTimestamp(command, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                                query_pool, (uint32_t)i * 3u + 2u);
        vk_ok(vkEndCommandBuffer(command), "vkEndCommandBuffer");

        print_gpu_freq_nodes(freq_nodes, freq_count, "submit_before", i);
        const int64_t submitted_start = now_ns();
        VkSubmitInfo submit = {
            .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .commandBufferCount = 1,
            .pCommandBuffers = &command,
        };
        vk_ok(vkQueueSubmit(queue, 1, &submit, fence), "vkQueueSubmit");
        const int64_t submitted = now_ns();
        vk_ok(vkWaitForFences(device, 1, &fence, VK_TRUE,
                              UINT64_C(30) * 1000 * 1000 * 1000),
              "vkWaitForFences");
        const int64_t finished = now_ns();
        print_gpu_freq_nodes(freq_nodes, freq_count, "fence_after", i);
        vk_ok(vkResetFences(device, 1, &fence), "vkResetFences");

        uint64_t ticks[3] = {0};
        if (query_pool)
            vk_ok(vkGetQueryPoolResults(
                      device, query_pool, (uint32_t)i * 3u, 3, sizeof(ticks),
                      ticks, sizeof(ticks[0]),
                      VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT),
                  "vkGetQueryPoolResults");
        const uint64_t begin_tick = ticks[0] & mask;
        const uint64_t render_tick = ticks[1] & mask;
        const uint64_t end_tick = ticks[2] & mask;
        const uint64_t render_delta = (render_tick - begin_tick) & mask;
        const uint64_t copy_delta = (end_tick - render_tick) & mask;
        const uint64_t total_delta = (end_tick - begin_tick) & mask;

        if (i >= opt.warmup) {
            const int frame = i - opt.warmup;
            if (!readback_coherent) {
                VkMappedMemoryRange range = {
                    .sType = VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,
                    .memory = readback_memory,
                    .offset = 0,
                    .size = VK_WHOLE_SIZE,
                };
                vk_ok(vkInvalidateMappedMemoryRanges(device, 1, &range),
                      "vkInvalidateMappedMemoryRanges");
            }
            const uint64_t frame_hash = validate_frame(pixels, (uint32_t)i);
            aggregate_hash = hash_update(aggregate_hash, pixels, IMAGE_BYTES);
            if (dump && fwrite(pixels, 1, IMAGE_BYTES, dump) != IMAGE_BYTES)
                die("fwrite dump");
            render_ns[frame] = (uint64_t)((double)render_delta * period + 0.5);
            copy_ns[frame] = (uint64_t)((double)copy_delta * period + 0.5);
            gpu_ns[frame] = (uint64_t)((double)total_delta * period + 0.5);
            submit_ns[frame] = (uint64_t)(submitted - submitted_start);
            wall_ns[frame] = (uint64_t)(finished - submitted_start);
            printf("PERF-GRAPHICS-FRAME %d source_frame=%d "
                   "begin_tick=%" PRIu64 " render_tick=%" PRIu64
                   " end_tick=%" PRIu64 " render_delta_ticks=%" PRIu64
                   " copy_delta_ticks=%" PRIu64 " total_delta_ticks=%" PRIu64
                   " render_ns=%" PRIu64 " copy_ns=%" PRIu64
                   " gpu_ns=%" PRIu64 " submit_ns=%" PRIu64
                   " wall_ns=%" PRIu64 " submit_mono_ns=%" PRId64
                   " fence_mono_ns=%" PRId64 " hash=0x%016" PRIx64 " verified=1\n",
                   frame, i, begin_tick, render_tick, end_tick, render_delta,
                   copy_delta, total_delta, render_ns[frame], copy_ns[frame],
                   gpu_ns[frame], submit_ns[frame], wall_ns[frame],
                   submitted_start, finished, frame_hash);
        }
    }

    if (dump) {
        if (fclose(dump) != 0)
            die("fclose dump");
        dump = NULL;
        printf("PERF-GRAPHICS-DUMP path=\"%s\" frames=%d bytes=%" PRIu64
               " hash=0x%016" PRIx64 "\n",
               opt.dump, opt.frames,
               (uint64_t)opt.frames * IMAGE_BYTES, aggregate_hash);
    }

    if (query_pool) {
        print_stats("gpu_render_ns", render_ns, opt.frames);
        print_stats("gpu_copy_ns", copy_ns, opt.frames);
        print_stats("gpu_total_ns", gpu_ns, opt.frames);
    }
    print_stats("submit_ns", submit_ns, opt.frames);
    print_stats("wall_ns", wall_ns, opt.frames);
    printf("PERF-GRAPHICS-CONFIG warmup=%d frames=%d width=%u height=%u "
           "format=R8G8B8A8_UINT bytes=%u workload=fullscreen_triangle "
           "barrier=explicit_color_to_transfer readback=host "
           "timestamps=%s timestamp_bits=%u timestamp_period_ns=%.6f readback_coherent=%d\n",
           opt.warmup, opt.frames, IMAGE_WIDTH, IMAGE_HEIGHT, IMAGE_BYTES,
           opt.timestamps ? "graphics" : "off", timestamp_bits, period, readback_coherent ? 1 : 0);
    printf("PERF-AFFINITY cpu=%d instance_api=%u.%u.%u\n", sched_getcpu(),
           VK_API_VERSION_MAJOR(instance_api),
           VK_API_VERSION_MINOR(instance_api),
           VK_API_VERSION_PATCH(instance_api));
    read_max_thermal(&thermal_end, thermal_end_zone, sizeof(thermal_end_zone));
    printf("PERF-THERMAL start_c=%.1f start_zone=\"%s\" end_c=%.1f "
           "end_zone=\"%s\"\n",
           thermal_start, thermal_start_zone, thermal_end, thermal_end_zone);
    print_gpu_freq_nodes(freq_nodes, freq_count, "probe_end", -1);
    print_clocks("end");
    printf("PERF-GRAPHICS-PASS\n");

    vkUnmapMemory(device, readback_memory);
    free(render_ns);
    free(copy_ns);
    free(gpu_ns);
    free(submit_ns);
    free(wall_ns);
    vkDestroyFence(device, fence, NULL);
    vkDestroyFramebuffer(device, framebuffer, NULL);
    vkDestroyCommandPool(device, command_pool, NULL);
    if (query_pool)
        vkDestroyQueryPool(device, query_pool, NULL);
    vkDestroyPipeline(device, pipeline, NULL);
    vkDestroyPipelineLayout(device, pipeline_layout, NULL);
    vkDestroyShaderModule(device, fragment_shader, NULL);
    vkDestroyShaderModule(device, vertex_shader, NULL);
    vkDestroyRenderPass(device, render_pass, NULL);
    vkDestroyBuffer(device, readback_buffer, NULL);
    vkFreeMemory(device, readback_memory, NULL);
    vkDestroyImageView(device, image_view, NULL);
    vkDestroyImage(device, image, NULL);
    vkFreeMemory(device, image_memory, NULL);
    vkDestroyDevice(device, NULL);
    vkDestroyInstance(instance, NULL);
    free(commands);
    return 0;
}
