/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _POSIX_C_SOURCE 200809L

#include <android/hardware_buffer_jni.h>
#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>

#include "block-model-yv12.h"

extern char **environ;

static int mapper_socket = -1;
static pid_t mapper_worker = -1;

static bool stop_mapper_worker(bool complete)
{
    close(mapper_socket);
    mapper_socket = -1;
    if (!complete)
        kill(mapper_worker, SIGKILL);

    int status;
    pid_t waited;
    do {
        waited = waitpid(mapper_worker, &status, 0);
    } while (waited == -1 && errno == EINTR);
    mapper_worker = -1;
    return waited > 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static bool receive_ack(const char *stage)
{
    char ack;
    ssize_t length = recv(mapper_socket, &ack, sizeof(ack), MSG_TRUNC);
    if (length == 1 && ack == 'k')
        return true;
    fprintf(stderr, "mapper worker %s: %s\n", stage,
            length < 0 ? strerror(errno) : "missing acknowledgement");
    return false;
}

static int spawn_mapper_worker(const char *path, char *frames, const char *reference,
                               const int sockets[2])
{
    posix_spawn_file_actions_t actions;
    int error = posix_spawn_file_actions_init(&actions);
    if (error != 0)
        return error;
    error = posix_spawn_file_actions_addclose(&actions, sockets[0]);
    if (error == 0)
        error = posix_spawn_file_actions_adddup2(&actions, sockets[1], STDIN_FILENO);
    if (error == 0) {
        char *const argv[] = {(char *)path, frames, (char *)reference, NULL};
        error = posix_spawn(&mapper_worker, path, &actions, NULL, argv, environ);
    }
    posix_spawn_file_actions_destroy(&actions);
    return error;
}

JNIEXPORT jboolean JNICALL Java_org_mmga_codec_BlockModelProbe_startMapperWorker(
    JNIEnv *env, jclass type, jstring executable, jint frames, jstring yuv_reference)
{
    (void)type;
    const char *path = (*env)->GetStringUTFChars(env, executable, NULL);
    if (!path)
        return JNI_FALSE;
    const char *reference = yuv_reference ?
            (*env)->GetStringUTFChars(env, yuv_reference, NULL) : NULL;
    if (yuv_reference && !reference) {
        (*env)->ReleaseStringUTFChars(env, executable, path);
        return JNI_FALSE;
    }
    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sockets) < 0) {
        perror("mapper socketpair");
        if (reference)
            (*env)->ReleaseStringUTFChars(env, yuv_reference, reference);
        (*env)->ReleaseStringUTFChars(env, executable, path);
        return JNI_FALSE;
    }

    const struct timeval timeout = {.tv_sec = 5};
    int error = 0;
    if (setsockopt(sockets[0], SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) < 0) {
        error = errno;
    } else {
        char count[16];
        snprintf(count, sizeof(count), "%d", (int)frames);
        error = spawn_mapper_worker(path, count, reference, sockets);
    }
    if (reference)
        (*env)->ReleaseStringUTFChars(env, yuv_reference, reference);
    (*env)->ReleaseStringUTFChars(env, executable, path);
    close(sockets[1]);
    if (error != 0) {
        fprintf(stderr, "mapper worker setup: %s\n", strerror(error));
        close(sockets[0]);
        return JNI_FALSE;
    }

    mapper_socket = sockets[0];
    if (receive_ack("startup"))
        return JNI_TRUE;
    stop_mapper_worker(false);
    return JNI_FALSE;
}

static jboolean send_buffer(JNIEnv *env, jobject hardware_buffer, bool full_crop)
{
    AHardwareBuffer *buffer = AHardwareBuffer_fromHardwareBuffer(env, hardware_buffer);
    uint64_t identity[] = {0, MMGA_YV12_FULL_CROP_MAGIC};
    if (!buffer || AHardwareBuffer_getId(buffer, &identity[0]) != 0)
        return JNI_FALSE;
    size_t size = full_crop ? sizeof(identity) : sizeof(identity[0]);
    if (send(mapper_socket, identity, size, MSG_NOSIGNAL) != (ssize_t)size ||
        AHardwareBuffer_sendHandleToUnixSocket(buffer, mapper_socket) != 0) {
        fprintf(stderr, "failed to send HardwareBuffer to mapper worker\n");
        return JNI_FALSE;
    }
    return receive_ack("inspection") ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jboolean JNICALL Java_org_mmga_codec_BlockModelProbe_inspectBuffer(
    JNIEnv *env, jclass type, jobject hardware_buffer)
{
    (void)type;
    return send_buffer(env, hardware_buffer, false);
}

JNIEXPORT jboolean JNICALL Java_org_mmga_codec_BlockModelProbe_inspectFullBuffer(
    JNIEnv *env, jclass type, jobject hardware_buffer)
{
    (void)type;
    return send_buffer(env, hardware_buffer, true);
}

JNIEXPORT jboolean JNICALL Java_org_mmga_codec_BlockModelProbe_stopMapperWorker(
    JNIEnv *env, jclass type, jboolean complete)
{
    (void)env;
    (void)type;
    return stop_mapper_worker(complete) ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jboolean JNICALL Java_org_mmga_codec_BlockModelProbe_checkRetainedBuffers(
    JNIEnv *env, jclass type, jboolean codec_released)
{
    (void)env;
    (void)type;
    const char checkpoint = codec_released ? MMGA_YV12_CHECK_CODEC_RELEASE : MMGA_YV12_CHECK_EOS;
    if (send(mapper_socket, &checkpoint, sizeof(checkpoint), MSG_NOSIGNAL) != (ssize_t)sizeof(checkpoint)) {
        perror("send retained YV12 checkpoint");
        return JNI_FALSE;
    }
    return receive_ack("retained YV12 checkpoint") ? JNI_TRUE : JNI_FALSE;
}
