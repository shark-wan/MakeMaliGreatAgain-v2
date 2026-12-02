#define _POSIX_C_SOURCE 200809L
#define CL_TARGET_OPENCL_VERSION 120
#include <CL/cl.h>

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define ELEMENT_COUNT 65536u
#define WARMUP_SAMPLES 5u
#define WALL_BATCH_SIZE 8u

static const char kernel_source[] =
    "__kernel void vector_add(__global const uint *left, "
    "__global const uint *right, __global uint *output, uint count) {\n"
    "    size_t index = get_global_id(0);\n"
    "    if (index < count) output[index] = left[index] + right[index];\n"
    "}\n";

static void print_platform_string(cl_platform_id platform,
                                  cl_platform_info key,
                                  const char *label) {
    char value[256] = {0};
    cl_int status = clGetPlatformInfo(platform, key, sizeof(value), value, NULL);
    if (status == CL_SUCCESS) {
        printf("%s=%s\n", label, value);
    }
}

static void print_device_string(cl_device_id device,
                                cl_device_info key,
                                const char *label) {
    char value[256] = {0};
    cl_int status = clGetDeviceInfo(device, key, sizeof(value), value, NULL);
    if (status == CL_SUCCESS) {
        printf("%s=%s\n", label, value);
    }
}

static void print_build_log(cl_program program, cl_device_id device) {
    size_t size = 0;
    if (clGetProgramBuildInfo(program, device, CL_PROGRAM_BUILD_LOG,
                              0, NULL, &size) != CL_SUCCESS || size == 0) {
        return;
    }

    char *log = calloc(size + 1, sizeof(*log));
    if (log == NULL) {
        return;
    }
    if (clGetProgramBuildInfo(program, device, CL_PROGRAM_BUILD_LOG,
                              size, log, NULL) == CL_SUCCESS && log[0] != 0) {
        fprintf(stderr, "OPENCL_BUILD_LOG_BEGIN\n%s\nOPENCL_BUILD_LOG_END\n", log);
    }
    free(log);
}

static int check_status(cl_int status, const char *operation) {
    if (status == CL_SUCCESS) {
        return 1;
    }
    fprintf(stderr, "OPENCL_ERROR operation=%s code=%d\n", operation, status);
    return 0;
}

static uint64_t monotonic_ns(void) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) {
        perror("OPENCL_ERROR clock_gettime");
        exit(1);
    }
    return (uint64_t)now.tv_sec * UINT64_C(1000000000) + (uint64_t)now.tv_nsec;
}

static int profile_dispatches(cl_command_queue queue, cl_kernel kernel,
                              size_t global_size, size_t local_size, unsigned samples,
                              bool event_timing, unsigned batch_size) {
    const size_t *workgroup = local_size ? &local_size : NULL;
    printf("PROFILE_LOCAL_SIZE=%zu\n", local_size);
    if (batch_size > 1) {
        printf("PROFILE_BATCH_SIZE=%u\n", batch_size);
    }
    printf("PROFILE_COLUMNS=sample,enqueue_ns,flush_ns,wait_ns%s\n",
           event_timing ? ",event_start_to_end_ns" : "");
    for (unsigned i = 0; i < WARMUP_SAMPLES + samples; ++i) {
        cl_event event = NULL;
        uint64_t begin = monotonic_ns();
        for (unsigned dispatch = 0; dispatch < batch_size; ++dispatch) {
            // Completion of the last command covers the in-order batch.
            cl_event *completion = dispatch + 1 == batch_size ? &event : NULL;
            cl_int status = clEnqueueNDRangeKernel(queue, kernel, 1, NULL, &global_size,
                                                   workgroup, 0, NULL, completion);
            if (!check_status(status, "clEnqueueNDRangeKernel(profile)")) {
                return 0;
            }
        }
        uint64_t enqueued = monotonic_ns();
        cl_int status = clFlush(queue);
        uint64_t flushed = monotonic_ns();
        if (!check_status(status, "clFlush(profile)")) {
            clReleaseEvent(event);
            return 0;
        }
        status = clWaitForEvents(1, &event);
        uint64_t completed = monotonic_ns();
        if (!check_status(status, "clWaitForEvents(profile)")) {
            clReleaseEvent(event);
            return 0;
        }
        if (i >= WARMUP_SAMPLES) {
            cl_ulong elapsed = 0;
            if (event_timing) {
                cl_ulong start = 0, end = 0;
                int valid = check_status(clGetEventProfilingInfo(event, CL_PROFILING_COMMAND_START,
                                                                 sizeof(start), &start, NULL),
                                         "clGetEventProfilingInfo(start)") &&
                            check_status(clGetEventProfilingInfo(event, CL_PROFILING_COMMAND_END,
                                                                 sizeof(end), &end, NULL),
                                         "clGetEventProfilingInfo(end)");
                if (!valid || start == 0 || end <= start) {
                    fprintf(stderr, "OPENCL_ERROR missing or invalid event timestamps\n");
                    clReleaseEvent(event);
                    return 0;
                }
                elapsed = end - start;
            }
            printf("PROFILE_SAMPLE=%u,%" PRIu64 ",%" PRIu64 ",%" PRIu64,
                   i - WARMUP_SAMPLES, enqueued - begin, flushed - enqueued,
                   completed - flushed);
            if (event_timing) {
                printf(",%" PRIu64, (uint64_t)elapsed);
            }
            putchar('\n');
        }
        clReleaseEvent(event);
    }
    return 1;
}

static unsigned parse_positive(const char *value, unsigned max) {
    for (const char *digit = value; *digit; ++digit) {
        if (*digit < '0' || *digit > '9') {
            return 0;
        }
    }
    unsigned long number = strtoul(value, NULL, 10);
    return number >= 1 && number <= max ? (unsigned)number : 0;
}

int main(int argc, char **argv) {
    unsigned timed_samples = 0;
    unsigned batch_size = 1;
    bool event_timing = false;
    size_t local_size = 0;
    if (argc == 4 || argc == 6) {
        bool profile_batch = strcmp(argv[2], "--profile-batch") == 0;
        event_timing = profile_batch || strcmp(argv[2], "--profile") == 0;
        if (profile_batch || strcmp(argv[2], "--wall-batch") == 0) {
            batch_size = WALL_BATCH_SIZE;
        }
        if (event_timing || strcmp(argv[2], "--wall") == 0 || batch_size > 1) {
            timed_samples = parse_positive(argv[3], 1000);
        }
    }
    if (argc == 6 && strcmp(argv[4], "--local-size") == 0) {
        local_size = parse_positive(argv[5], ELEMENT_COUNT);
    }
    if ((argc != 2 && timed_samples == 0) ||
        (argc == 6 && (!local_size || ELEMENT_COUNT % local_size != 0))) {
        fprintf(stderr, "usage: %s OUTPUT.bin [{--profile|--profile-batch|--wall|--wall-batch} SAMPLES [--local-size ITEMS]]\n",
                argv[0]);
        return 2;
    }

    cl_int status = CL_SUCCESS;
    cl_uint platform_count = 0;
    cl_platform_id platform = NULL;
    cl_uint device_count = 0;
    cl_device_id device = NULL;
    cl_context context = NULL;
    cl_command_queue queue = NULL;
    cl_program program = NULL;
    cl_kernel kernel = NULL;
    cl_mem left_buffer = NULL;
    cl_mem right_buffer = NULL;
    cl_mem output_buffer = NULL;
    uint32_t *left = NULL;
    uint32_t *right = NULL;
    uint32_t *output = NULL;
    int result = 1;

    status = clGetPlatformIDs(0, NULL, &platform_count);
    if (!check_status(status, "clGetPlatformIDs(count)") || platform_count == 0) {
        if (platform_count == 0) {
            fprintf(stderr, "OPENCL_ERROR no OpenCL platforms\n");
        }
        goto cleanup;
    }
    if (platform_count != 1) {
        fprintf(stderr, "OPENCL_ERROR expected one isolated ICD platform, got %u\n",
                platform_count);
        goto cleanup;
    }

    status = clGetPlatformIDs(1, &platform, NULL);
    if (!check_status(status, "clGetPlatformIDs(platform)")) {
        goto cleanup;
    }
    print_platform_string(platform, CL_PLATFORM_NAME, "OPENCL_PLATFORM");
    print_platform_string(platform, CL_PLATFORM_VERSION, "OPENCL_PLATFORM_VERSION");

    status = clGetDeviceIDs(platform, CL_DEVICE_TYPE_GPU, 0, NULL, &device_count);
    if (!check_status(status, "clGetDeviceIDs(count)") || device_count == 0) {
        if (device_count == 0) {
            fprintf(stderr, "OPENCL_ERROR no GPU-class devices\n");
        }
        goto cleanup;
    }
    status = clGetDeviceIDs(platform, CL_DEVICE_TYPE_GPU, 1, &device, NULL);
    if (!check_status(status, "clGetDeviceIDs(device)")) {
        goto cleanup;
    }

    cl_device_type device_type = 0;
    status = clGetDeviceInfo(device, CL_DEVICE_TYPE, sizeof(device_type),
                             &device_type, NULL);
    if (!check_status(status, "clGetDeviceInfo(type)")) {
        goto cleanup;
    }
    if ((device_type & CL_DEVICE_TYPE_GPU) == 0) {
        fprintf(stderr, "OPENCL_ERROR selected device is not a GPU\n");
        goto cleanup;
    }
    print_device_string(device, CL_DEVICE_NAME, "OPENCL_DEVICE");
    print_device_string(device, CL_DEVICE_VERSION, "OPENCL_DEVICE_VERSION");
    print_device_string(device, CL_DRIVER_VERSION, "OPENCL_DRIVER_VERSION");
    printf("OPENCL_DEVICE_TYPE=GPU\n");

    const cl_context_properties properties[] = {
        CL_CONTEXT_PLATFORM, (cl_context_properties)platform, 0
    };
    context = clCreateContext(properties, 1, &device, NULL, NULL, &status);
    if (!check_status(status, "clCreateContext") || context == NULL) {
        goto cleanup;
    }
    cl_command_queue_properties queue_flags = event_timing ? CL_QUEUE_PROFILING_ENABLE : 0;
    queue = clCreateCommandQueue(context, device, queue_flags, &status);
    if (!check_status(status, "clCreateCommandQueue") || queue == NULL) {
        goto cleanup;
    }
    const char *source_text = kernel_source;
    program = clCreateProgramWithSource(context, 1, &source_text, NULL, &status);
    if (!check_status(status, "clCreateProgramWithSource") || program == NULL) {
        goto cleanup;
    }
    status = clBuildProgram(program, 1, &device, "-cl-std=CL1.2", NULL, NULL);
    if (status != CL_SUCCESS) {
        print_build_log(program, device);
        check_status(status, "clBuildProgram");
        goto cleanup;
    }
    kernel = clCreateKernel(program, "vector_add", &status);
    if (!check_status(status, "clCreateKernel") || kernel == NULL) {
        goto cleanup;
    }

    left = malloc(ELEMENT_COUNT * sizeof(*left));
    right = malloc(ELEMENT_COUNT * sizeof(*right));
    output = malloc(ELEMENT_COUNT * sizeof(*output));
    if (left == NULL || right == NULL || output == NULL) {
        fprintf(stderr, "OPENCL_ERROR host allocation failed\n");
        goto cleanup;
    }
    for (uint32_t i = 0; i < ELEMENT_COUNT; ++i) {
        left[i] = i * 13u + 7u;
        right[i] = i * 29u + 3u;
    }

    left_buffer = clCreateBuffer(context,
        CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR,
        ELEMENT_COUNT * sizeof(*left), left, &status);
    if (!check_status(status, "clCreateBuffer(left)") || left_buffer == NULL) {
        goto cleanup;
    }
    right_buffer = clCreateBuffer(context,
        CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR,
        ELEMENT_COUNT * sizeof(*right), right, &status);
    if (!check_status(status, "clCreateBuffer(right)") || right_buffer == NULL) {
        goto cleanup;
    }
    output_buffer = clCreateBuffer(context, CL_MEM_WRITE_ONLY,
        ELEMENT_COUNT * sizeof(*output), NULL, &status);
    if (!check_status(status, "clCreateBuffer(output)") || output_buffer == NULL) {
        goto cleanup;
    }

    cl_uint count = ELEMENT_COUNT;
    if (!check_status(clSetKernelArg(kernel, 0, sizeof(left_buffer), &left_buffer),
                      "clSetKernelArg(left)") ||
        !check_status(clSetKernelArg(kernel, 1, sizeof(right_buffer), &right_buffer),
                      "clSetKernelArg(right)") ||
        !check_status(clSetKernelArg(kernel, 2, sizeof(output_buffer), &output_buffer),
                      "clSetKernelArg(output)") ||
        !check_status(clSetKernelArg(kernel, 3, sizeof(count), &count),
                      "clSetKernelArg(count)")) {
        goto cleanup;
    }

    size_t global_size = ELEMENT_COUNT;
    if (timed_samples > 0) {
        if (local_size) {
            size_t max_size = 0;
            status = clGetKernelWorkGroupInfo(kernel, device, CL_KERNEL_WORK_GROUP_SIZE,
                                              sizeof(max_size), &max_size, NULL);
            if (!check_status(status, "clGetKernelWorkGroupInfo(size)")) {
                goto cleanup;
            }
            if (local_size > max_size) {
                fprintf(stderr, "OPENCL_ERROR requested local size %zu exceeds kernel limit %zu\n",
                        local_size, max_size);
                goto cleanup;
            }
        }
        if (!profile_dispatches(queue, kernel, global_size, local_size, timed_samples,
                                event_timing, batch_size)) {
            goto cleanup;
        }
    } else {
        status = clEnqueueNDRangeKernel(queue, kernel, 1, NULL, &global_size,
                                        NULL, 0, NULL, NULL);
        if (!check_status(status, "clEnqueueNDRangeKernel")) {
            goto cleanup;
        }
    }
    status = clEnqueueReadBuffer(queue, output_buffer, CL_TRUE, 0,
        ELEMENT_COUNT * sizeof(*output), output, 0, NULL, NULL);
    if (!check_status(status, "clEnqueueReadBuffer")) {
        goto cleanup;
    }

    for (uint32_t i = 0; i < ELEMENT_COUNT; ++i) {
        const uint32_t expected = left[i] + right[i];
        if (output[i] != expected) {
            fprintf(stderr,
                    "OPENCL_ERROR mismatch index=%u expected=%u actual=%u\n",
                    i, expected, output[i]);
            goto cleanup;
        }
    }

    FILE *file = fopen(argv[1], "wb");
    if (file == NULL) {
        perror("OPENCL_ERROR fopen output");
        goto cleanup;
    }
    const size_t written = fwrite(output, sizeof(*output), ELEMENT_COUNT, file);
    const int close_status = fclose(file);
    if (written != ELEMENT_COUNT || close_status != 0) {
        fprintf(stderr, "OPENCL_ERROR failed to write the complete output file\n");
        goto cleanup;
    }

    printf("VECTOR_ADD_ITEMS=%u\n", ELEMENT_COUNT);
    printf("VECTOR_ADD_RESULT=PASS\n");
    printf("VECTOR_ADD_OUTPUT=%s\n", argv[1]);
    result = 0;

cleanup:
    if (output_buffer != NULL) clReleaseMemObject(output_buffer);
    if (right_buffer != NULL) clReleaseMemObject(right_buffer);
    if (left_buffer != NULL) clReleaseMemObject(left_buffer);
    if (kernel != NULL) clReleaseKernel(kernel);
    if (program != NULL) clReleaseProgram(program);
    if (queue != NULL) clReleaseCommandQueue(queue);
    if (context != NULL) clReleaseContext(context);
    free(output);
    free(right);
    free(left);
    return result;
}
